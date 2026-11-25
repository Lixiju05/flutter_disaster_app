import 'package:test/test.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/sos/sos_bootstrap.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/memory_sos_store.dart';

Matcher code(String value) =>
    isA<SosException>().having((e) => e.code, 'code', value);
Map<String, dynamic> command({
  String action = 'startSosEventProcessing',
  int version = 0,
  String request = 'op-1',
}) => {
  'type': action,
  'sosEventId': 'event-1',
  'expectedVersion': version,
  'clientRequestId': request,
};

void main() {
  late MemorySosStore store;
  late SosEventService service;
  late AdminSessionStore sessions;
  late String bearer;
  var exists = true;
  var now = DateTime.utc(2026, 11, 19);
  setUp(() {
    now = DateTime.utc(2026, 11, 19);
    exists = true;
    sessions = AdminSessionStore(now: () => now);
    bearer = 'Bearer ${sessions.create(7)}';
    store = MemorySosStore()..documents['sos_events/event-1'] = syntheticSos();
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => exists, {7, 8}),
      writesEnabled: true,
    );
  });
  test(
    'Mock full lifecycle preserves resident, future fields and both timestamps',
    () async {
      await service.transition(bearer, command());
      final started =
          (store.documents['sos_events/event-1']!['handling']
              as Map)['startedAt'];
      await service.transition(
        bearer,
        command(
          action: 'completeSosEventProcessing',
          version: 1,
          request: 'op-2',
        ),
      );
      final event = store.documents['sos_events/event-1']!;
      expect((event['resident'] as Map)['state'], 'active');
      expect(event['unknownFutureField'], {'keep': true});
      expect((event['handling'] as Map)['status'], 'completed');
      expect((event['handling'] as Map)['startedAt'], started);
      expect((event['handling'] as Map)['completedAt'], isA<DateTime>());
      expect(store.documents.length, 3);
      expect(store.commits, 2);
    },
  );
  test('same request is replayed even after later completion', () async {
    await service.transition(bearer, command());
    await service.transition(
      bearer,
      command(
        action: 'completeSosEventProcessing',
        version: 1,
        request: 'op-2',
      ),
    );
    final result = await service.transition(bearer, command());
    expect(result['replayed'], true);
    expect(result['version'], 1);
    expect(store.commits, 2);
  });
  test('same ID with changed action or administrator is rejected', () async {
    await service.transition(bearer, command());
    await expectLater(
      service.transition(bearer, command(action: 'completeSosEventProcessing')),
      throwsA(code('SOS_IDEMPOTENCY_CONFLICT')),
    );
    await expectLater(
      service.transition('Bearer ${sessions.create(8)}', command()),
      throwsA(code('SOS_IDEMPOTENCY_CONFLICT')),
    );
  });
  test('stale version and repeated operation under new ID rejected', () async {
    await service.transition(bearer, command());
    await expectLater(
      service.transition(bearer, command(request: 'op-2')),
      throwsA(code('SOS_VERSION_CONFLICT')),
    );
    await expectLater(
      service.transition(bearer, command(version: 1, request: 'op-2')),
      throwsA(code('SOS_STATE_CONFLICT')),
    );
  });
  test('cannot complete pending; cannot complete twice', () async {
    await expectLater(
      service.transition(bearer, command(action: 'completeSosEventProcessing')),
      throwsA(code('SOS_STATE_CONFLICT')),
    );
    await service.transition(bearer, command());
    final complete = command(
      action: 'completeSosEventProcessing',
      version: 1,
      request: 'op-2',
    );
    await service.transition(bearer, complete);
    expect((await service.transition(bearer, complete))['replayed'], true);
    await expectLater(
      service.transition(
        bearer,
        command(
          action: 'completeSosEventProcessing',
          version: 2,
          request: 'op-3',
        ),
      ),
      throwsA(code('SOS_STATE_CONFLICT')),
    );
  });
  test(
    'transaction failure publishes neither state nor action; retry works',
    () async {
      store.failCommit = true;
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('SOS_COMMIT_UNCONFIRMED')),
      );
      expect(store.documents.length, 1);
      expect(
        (store.documents['sos_events/event-1']!['handling'] as Map)['status'],
        'pending',
      );
      store.failCommit = false;
      await service.transition(bearer, command());
      expect(store.commits, 1);
    },
  );
  test('simultaneous administrators cannot both start', () async {
    final results = await Future.wait(
      [bearer, 'Bearer ${sessions.create(8)}'].map((token) async {
        try {
          await service.transition(
            token,
            command(request: token == bearer ? 'op-a' : 'op-b'),
          );
          return 'ok';
        } on SosException catch (e) {
          return e.code;
        }
      }),
    );
    expect(results, containsAll(['ok', 'SOS_VERSION_CONFLICT']));
    expect(store.commits, 1);
  });
  test('same simultaneous request makes one audit record', () async {
    final result = await Future.wait([
      service.transition(bearer, command()),
      service.transition(bearer, command()),
    ]);
    expect(result.where((r) => r['replayed'] == true).length, 1);
    expect(store.commits, 1);
  });
  test(
    'null/expired session, deleted account and missing permission rejected before store',
    () async {
      await expectLater(
        service.transition(null, command()),
        throwsA(code('ADMIN_SESSION_REQUIRED')),
      );
      await expectLater(
        service.transition('Bearer ${sessions.create(9)}', command()),
        throwsA(code('SOS_ADMIN_FORBIDDEN')),
      );
      exists = false;
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('ADMIN_DISABLED')),
      );
      exists = true;
      now = now.add(const Duration(days: 1));
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('ADMIN_SESSION_REQUIRED')),
      );
      expect(store.calls, 0);
    },
  );
  test('session expiry during delayed transaction prevents write', () async {
    store.delay = const Duration(milliseconds: 20);
    final result = service.transition(bearer, command());
    await Future<void>.delayed(const Duration(milliseconds: 5));
    now = now.add(const Duration(days: 1));
    await expectLater(result, throwsA(code('ADMIN_SESSION_REQUIRED')));
    expect(store.commits, 0);
  });
  test(
    'withdrawal blocks both new start and completion without modifying history',
    () async {
      (store.documents['sos_events/event-1']!['resident'] as Map)['state'] =
          'withdrawn';
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('SOS_WITHDRAWN')),
      );
      (store.documents['sos_events/event-1']!['handling'] as Map)['status'] =
          'processing';
      await expectLater(
        service.transition(
          bearer,
          command(action: 'completeSosEventProcessing'),
        ),
        throwsA(code('SOS_WITHDRAWN')),
      );
      expect(
        (store.documents['sos_events/event-1']!['resident'] as Map)['state'],
        'withdrawn',
      );
      expect(
        (store.documents['sos_events/event-1']!['handling'] as Map)['status'],
        'processing',
      );
      expect(store.commits, 0);
    },
  );
  test(
    'schema unknown/missing documents rejected, no automatic creation',
    () async {
      store.documents['sos_events/event-1']!['schemaVersion'] = 99;
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('SOS_EVENT_SCHEMA_INVALID')),
      );
      store.documents.clear();
      await expectLater(
        service.transition(bearer, command()),
        throwsA(code('SOS_NOT_FOUND')),
      );
    },
  );
  test(
    'reject invalid IDs, numeric versions, extra admin/project fields',
    () async {
      for (final input in [
        {...command(), 'sosEventId': '../escape'},
        {...command(), 'clientRequestId': 'x/y'},
        {...command(), 'expectedVersion': -1},
        {...command(), 'expectedVersion': 0.0},
        {...command(), 'expectedVersion': '0'},
        {...command(), 'adminId': 7},
        {...command(), 'projectId': 'other-project'},
      ]) {
        await expectLater(
          service.transition(bearer, input),
          throwsA(code('SOS_INVALID_ARGUMENT')),
        );
      }
      expect(store.calls, 0);
    },
  );
  test('writes disabled prevents transaction', () async {
    service = SosEventService(store, service.guard);
    await expectLater(
      service.transition(bearer, command()),
      throwsA(code('SOS_WRITES_DISABLED')),
    );
    expect(store.calls, 0);
  });
  test(
    'bootstrap disabled discovers no credentials, invalid/live config fails closed',
    () async {
      var called = false;
      Future<SosEventService?> boot(Map<String, String> env) =>
          createSosEventService(
            environment: env,
            sessions: sessions,
            adminExists: (_) async => true,
            approvedWriterClientFactory: () async {
              called = true;
              throw StateError('Must not connect');
            },
          );
      expect(await boot({}), isNull);
      expect(called, false);
      final env = <String, String>{
        'SOS_ENABLED': 'true',
        'SOS_WRITES_ENABLED': 'true',
        'SOS_FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        'SOS_FIREBASE_DATABASE_ID': '(default)',
        'SOS_SCOPE': 'project',
        'SOS_ADMIN_IDS': '7',
        'FIREBASE_READ_ONLY': 'true',
      };
      for (final bad in [
        {...env}..remove('SOS_FIREBASE_PROJECT_ID'),
        {...env, 'FIREBASE_PROJECT_ID': 'other-project'},
        {...env, 'SOS_WRITES_ENABLED': 'false'},
        {...env, 'SOS_ADMIN_IDS': '7,invalid'},
      ]) {
        await expectLater(
          boot(bad),
          throwsA(code('SOS_CONFIGURATION_INVALID')),
        );
      }
      expect(called, false);
      await expectLater(
        createSosEventService(
          environment: env,
          sessions: sessions,
          adminExists: (_) async => true,
        ),
        throwsA(code('SOS_APPROVED_WRITER_REQUIRED')),
      );
    },
  );
}
