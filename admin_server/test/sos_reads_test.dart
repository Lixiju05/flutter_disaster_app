import 'dart:async';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/sos/sos_bootstrap.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/memory_sos_store.dart';
import 'sos_event_service_test.dart' show command, code;

void main() {
  late MemorySosStore store;
  late SosEventService service;
  late AdminSessionStore sessions;
  late String bearer;
  var exists = true;
  var now = DateTime.utc(2026, 11, 22);
  Map<String, dynamic> list({
    int limit = 25,
    String? token,
    String? status,
    String? state,
  }) => {
    'type': 'getSosEvents',
    'limit': limit,
    'pageToken': ?token,
    'handlingStatus': ?status,
    'residentState': ?state,
  };
  void add(
    String id, {
    String status = 'pending',
    String state = 'active',
    DateTime? time,
  }) {
    final data = syntheticSos()..['sosEventId'] = id;
    (data['handling'] as Map)['status'] = status;
    (data['resident'] as Map).addAll(<String, Object?>{
      'state': state,
      'reportedAt': time ?? DateTime.utc(2026, 11, 19),
    });
    store.documents['sos_events/$id'] = data;
  }

  setUp(() {
    exists = true;
    now = DateTime.utc(2026, 11, 22);
    sessions = AdminSessionStore(now: () => now);
    bearer = 'Bearer ${sessions.create(7)}';
    store = MemorySosStore();
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => exists, {7}),
      writesEnabled: true,
      readsEnabled: true,
    );
    add('event-a');
    add('event-b');
    add('event-c', status: 'completed', state: 'withdrawn');
  });
  test(
    'listing whitelist, ISO UTC and null location do not leak raw data',
    () async {
      store.documents['sos_events/event-a']!.addAll({
        'phone': 'PRIVATE',
        'medicalInfo': 'PRIVATE',
      });
      final result = await service.read(bearer, list());
      expect((result['events'] as List).map((e) => e['sosEventId']), [
        'event-c',
        'event-b',
        'event-a',
      ]);
      final a = (result['events'] as List).last as Map;
      expect(
        a.keys,
        containsAll(['resident', 'handling', 'name', 'reporterUid']),
      );
      expect(a.containsKey('phone'), false);
      expect(a.containsKey('unknownFutureField'), false);
      expect(a['resident']['location']['latitude'], isNull);
      expect(a['resident']['reportedAt'], '2026-11-19T00:00:00.000Z');
      expect(result['nextPageToken'], isNull);
    },
  );
  test('filters are independent and combined', () async {
    expect(
      ((await service.read(bearer, list(status: 'pending')))['events'] as List)
          .length,
      2,
    );
    expect(
      ((await service.read(bearer, list(state: 'withdrawn')))['events'] as List)
          .length,
      1,
    );
    expect(
      (await service.read(
        bearer,
        list(status: 'pending', state: 'withdrawn'),
      ))['events'],
      isEmpty,
    );
  });
  test(
    'snapshot pagination survives concurrent changes; no duplicates or shifting',
    () async {
      final first = await service.read(bearer, list(limit: 1));
      expect((first['events'] as List).single['sosEventId'], 'event-c');
      add('event-new', time: DateTime.utc(2026, 11, 22));
      (store.documents['sos_events/event-b']!['resident']
          as Map)['reportedAt'] = DateTime.utc(
        2027,
      );
      final second = await service.read(
        bearer,
        list(limit: 1, token: first['nextPageToken'] as String),
      );
      final third = await service.read(
        bearer,
        list(limit: 1, token: second['nextPageToken'] as String),
      );
      expect((second['events'] as List).single['sosEventId'], 'event-b');
      expect((third['events'] as List).single['sosEventId'], 'event-a');
      expect(third['nextPageToken'], isNull);
      expect(second['readTime'], first['readTime']);
    },
  );
  test('token rejects changes in filter/limit and tampering', () async {
    final token =
        (await service.read(bearer, list(limit: 1)))['nextPageToken'] as String;
    for (final request in [
      list(limit: 2, token: token),
      list(limit: 1, token: token, status: 'pending'),
      list(limit: 1, token: '${token}x'),
    ]) {
      await expectLater(
        service.read(bearer, request),
        throwsA(code('SOS_INVALID_PAGE_TOKEN')),
      );
    }
  });
  test('empty collection returns empty array, not an error', () async {
    store.documents.clear();
    final result = await service.read(bearer, list());
    expect(result['events'], isEmpty);
    expect(result['nextPageToken'], isNull);
  });
  test(
    'single case missing location/times stays nullable, invalid numeric pair rejected',
    () async {
      final raw = store.documents['sos_events/event-a']!;
      (raw['resident'] as Map).addAll(<String, Object?>{
        'reportedAt': '2026-11-19 12:00:00',
        'location': {'latitude': 23.5, 'longitude': 999, 'accuracyMeters': -1},
      });
      final result = await service.read(bearer, {
        'type': 'getSosEventById',
        'sosEventId': 'event-a',
      });
      final event = result['event'] as Map;
      expect(event['resident']['reportedAt'], isNull);
      expect(event['resident']['location']['latitude'], isNull);
      expect(event['resident']['location']['longitude'], isNull);
      expect(event['resident']['location']['accuracyMeters'], isNull);
    },
  );
  test('detail/actions missing parent returns 404, never fallback', () async {
    for (final type in ['getSosEventById', 'getSosEventActions']) {
      await expectLater(
        service.read(bearer, {'type': type, 'sosEventId': 'absent'}),
        throwsA(code('SOS_NOT_FOUND')),
      );
    }
  });
  test(
    'actions empty, then complete history sorted with stable pagination',
    () async {
      final input = {
        'type': 'getSosEventActions',
        'sosEventId': 'event-a',
        'limit': 1,
      };
      expect((await service.read(bearer, input))['actions'], isEmpty);
      await service.transition(bearer, {
        ...command(),
        'sosEventId': 'event-a',
        'clientRequestId': 'start',
      });
      await service.transition(bearer, {
        ...command(
          action: 'completeSosEventProcessing',
          version: 1,
          request: 'complete',
        ),
        'sosEventId': 'event-a',
      });
      final first = await service.read(bearer, input);
      expect(
        (first['actions'] as List).single['operationId'],
        'start',
      ); // Same server time: ID descending.
      final second = await service.read(bearer, {
        ...input,
        'pageToken': first['nextPageToken'],
      });
      expect((second['actions'] as List).single['operationId'], 'complete');
      expect(second['nextPageToken'], isNull);
      await expectLater(
        service.read(bearer, {
          ...input,
          'sosEventId': 'event-b',
          'pageToken': first['nextPageToken'],
        }),
        throwsA(code('SOS_INVALID_PAGE_TOKEN')),
      );
    },
  );
  test('reads require live Session, account and project allowlist', () async {
    await expectLater(
      service.read(null, list()),
      throwsA(code('ADMIN_SESSION_REQUIRED')),
    );
    await expectLater(
      service.read('Bearer ${sessions.create(8)}', list()),
      throwsA(code('SOS_ADMIN_FORBIDDEN')),
    );
    exists = false;
    await expectLater(
      service.read(bearer, list()),
      throwsA(code('ADMIN_DISABLED')),
    );
    exists = true;
    now = now.add(const Duration(days: 1));
    await expectLater(
      service.read(bearer, list()),
      throwsA(code('ADMIN_SESSION_REQUIRED')),
    );
    expect(store.readCalls, 0);
  });
  test('account revocation during delayed read prevents disclosure', () async {
    final gate = Completer<void>();
    store.waitBeforeRead = gate.future;
    final result = service.read(bearer, list());
    while (store.readCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    exists = false;
    gate.complete();
    await expectLater(result, throwsA(code('ADMIN_DISABLED')));
  });
  test('invalid input rejected before IO', () async {
    for (final input in [
      list(limit: 0),
      list(limit: 101),
      {...list(), 'limit': 1.5},
      {...list(), 'handlingStatus': 'resolved'},
      {...list(), 'residentState': null},
      {...list(), 'projectId': 'other-project'},
      {...list(), 'pageToken': null},
      {'type': 'getSosEventById', 'sosEventId': '../x'},
      {'type': 'getSosEventActions', 'sosEventId': 'x/y'},
      {'type': 'getSosEventById', 'sosEventId': 'event-a', 'limit': 5},
    ]) {
      await expectLater(
        service.read(bearer, input),
        throwsA(code('SOS_INVALID_ARGUMENT')),
      );
    }
    expect(store.readCalls, 0);
  });
  test('upstream errors are not converted to empty data', () async {
    store.readFailure = const SosException(503, 'SOS_STORE_UNAVAILABLE');
    await expectLater(
      service.read(bearer, list()),
      throwsA(code('SOS_STORE_UNAVAILABLE')),
    );
  });
  test('reads/writes can be independently disabled', () async {
    service = SosEventService(
      store,
      service.guard,
      readsEnabled: true,
      writesEnabled: false,
    );
    expect((await service.read(bearer, list()))['events'], isNotEmpty);
    await expectLater(
      service.transition(bearer, command()),
      throwsA(code('SOS_WRITES_DISABLED')),
    );
    service = SosEventService(
      store,
      service.guard,
      readsEnabled: false,
      writesEnabled: true,
    );
    await expectLater(
      service.read(bearer, list()),
      throwsA(code('SOS_READS_DISABLED')),
    );
  });
  test(
    'read-only bootstrap uses injected reader, never writer or write endpoint',
    () async {
      var readerCalls = 0, writerCalls = 0;
      final env = {
        'SOS_ENABLED': 'true',
        'SOS_READS_ENABLED': 'true',
        'SOS_WRITES_ENABLED': 'false',
        'SOS_FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        'SOS_FIREBASE_DATABASE_ID': '(default)',
        'SOS_SCOPE': 'project',
        'SOS_ADMIN_IDS': '7',
        'FIREBASE_READ_ONLY': 'true',
      };
      final boot = await createSosEventService(
        environment: env,
        sessions: sessions,
        adminExists: (_) async => true,
        approvedReaderClientFactory: () async {
          readerCalls++;
          return MockClient((_) async => http.Response('{}', 404));
        },
        approvedWriterClientFactory: () async {
          writerCalls++;
          throw StateError('must not be called');
        },
      );
      expect(readerCalls, 1);
      expect(writerCalls, 0);
      await expectLater(
        boot!.read(bearer, {
          'type': 'getSosEventById',
          'sosEventId': 'missing',
        }),
        throwsA(code('SOS_NOT_FOUND')),
      );
      await expectLater(
        boot.transition(bearer, command()),
        throwsA(code('SOS_WRITES_DISABLED')),
      );
      boot.close();
      await expectLater(
        createSosEventService(
          environment: {...env, 'SOS_ENABLED': 'false'},
          sessions: sessions,
          adminExists: (_) async => true,
        ),
        throwsA(code('SOS_CONFIGURATION_INVALID')),
      );
    },
  );
}
