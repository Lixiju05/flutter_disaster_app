import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'support/memory_sos_store.dart';
import 'sos_event_service_test.dart' show command, code;

void main() {
  for (final scenario in [
    'begin_abort',
    'four_aborts',
    'exhausted',
    'stream_abort',
  ]) {
    test('bounded transaction retry preserves priority: $scenario', () async {
      var begins = 0, commits = 0, reads = 0;
      final priorities = <Object?>[], delays = <Duration>[];
      final client = MockClient((r) async {
        if (r.url.path.endsWith(':beginTransaction')) {
          begins++;
          priorities.add(
            jsonDecode(r.body)['options']['readWrite']['retryTransaction'],
          );
          if (scenario == 'begin_abort' && begins == 2) {
            return http.Response(
              '{"error":{"status":"ABORTED","message":"synthetic-private"}}',
              409,
            );
          }
          return http.Response(jsonEncode({'transaction': 'tx-$begins'}), 200);
        }
        if (r.url.path.endsWith(':batchGet')) {
          reads++;
          if (scenario == 'stream_abort' && reads == 1) {
            return http.Response(
              '[{"error":{"status":"ABORTED","message":"synthetic-private"}}]',
              200,
            );
          }
          return http.Response(
            jsonEncode([
              {
                'found': {
                  'name':
                      'projects/demo-hucares-sos/databases/(default)/documents/sos_events/event-1',
                  'fields': encodeFirestoreFields(syntheticSos()),
                  'updateTime': '2026-11-19T00:00:00Z',
                },
              },
            ]),
            200,
          );
        }
        if (r.url.path.endsWith(':rollback')) {
          return http.Response('{}', 200);
        }
        if (r.url.path.endsWith(':commit')) {
          commits++;
          if (scenario == 'exhausted' ||
              (scenario == 'four_aborts' && commits <= 4) ||
              (scenario == 'begin_abort' && commits == 1)) {
            return http.Response('{"error":{"status":"ABORTED"}}', 409);
          }
          return http.Response(
            '{"commitTime":"2026-11-19T00:00:00Z","writeResults":[{}]}',
            200,
          );
        }
        throw StateError('Unexpected mock RPC');
      });
      final store = FirestoreSosEventStore(
        'demo-hucares-sos',
        client,
        waitForRetry: (delay) async {
          delays.add(delay);
        },
      );
      try {
        Future<void> action() => store.transaction((tx) async {
          final previous = await tx.getEvent('event-1');
          tx.updateHandling(
            'event-1',
            previous!,
            {'status': 'processing', 'version': 1},
            {'startedAt'},
          );
        });
        if (scenario == 'exhausted') {
          await expectLater(action(), throwsA(code('SOS_RETRY_REQUIRED')));
          expect(begins, 5);
          expect(commits, 5);
        } else {
          await action();
          expect(
            begins,
            scenario == 'four_aborts'
                ? 5
                : scenario == 'begin_abort'
                ? 3
                : 2,
          );
        }
        if (scenario == 'begin_abort') {
          expect(priorities, [null, 'tx-1', 'tx-1']);
        }
        for (var i = 0; i < delays.length; i++) {
          expect(
            delays[i].inMilliseconds,
            inInclusiveRange(100 * (1 << i), 100 * (1 << i) + 79),
          );
        }
      } finally {
        store.close();
      }
    });
  }
  const database = 'projects/demo-hucares-sos/databases/(default)';
  const timestamp = '2026-11-19T00:00:00.000000Z';
  late List<http.Request> requests;
  var commitMode = 'ok';
  var failures = 0;
  late FirestoreSosEventStore store;
  late SosEventService service;
  late String bearer;
  setUp(() {
    requests = [];
    commitMode = 'ok';
    failures = 0;
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path.endsWith(':beginTransaction')) {
        return http.Response(
          jsonEncode({'transaction': 'synthetic-transaction'}),
          200,
        );
      }
      if (request.url.path.endsWith(':batchGet')) {
        final body = jsonDecode(request.body) as Map;
        expect(body['transaction'], 'synthetic-transaction');
        final name = (body['documents'] as List).single as String;
        if (name.contains('/actions/')) {
          return http.Response(
            jsonEncode([
              {'missing': name, 'readTime': timestamp},
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'found': {
                'name': '$database/documents/sos_events/event-1',
                'fields': encodeFirestoreFields(syntheticSos()),
                'updateTime': timestamp,
              },
              'readTime': timestamp,
            },
          ]),
          200,
        );
      }
      if (request.url.path.endsWith(':rollback')) {
        return http.Response('{}', 200);
      }
      if (request.url.path.endsWith(':commit')) {
        if (commitMode == 'conflict' && failures++ == 0) {
          return http.Response('{"error":{"status":"ABORTED"}}', 409);
        }
        if (commitMode == 'failure') {
          return http.Response('{"private":"do-not-disclose"}', 500);
        }
        if (commitMode == 'forbidden') {
          return http.Response('{"private":"do-not-disclose"}', 403);
        }
        if (commitMode == 'timeout') {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        if (commitMode == 'incomplete') return http.Response('{}', 200);
        return http.Response(
          jsonEncode({
            'commitTime': timestamp,
            'writeResults': [{}, {}],
          }),
          200,
        );
      }
      throw StateError('Unexpected request');
    });
    store = FirestoreSosEventStore(
      'demo-hucares-sos',
      client,
      timeout: const Duration(milliseconds: 30),
    );
    final sessions = AdminSessionStore();
    bearer = 'Bearer ${sessions.create(7)}';
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => true, {7}),
      writesEnabled: true,
    );
  });
  tearDown(() => store.close());
  test(
    'Mock REST commits masked handling update and append-only action atomically',
    () async {
      await service.transition(bearer, command());
      final commit = requests.singleWhere(
        (r) => r.url.path.endsWith(':commit'),
      );
      final body = jsonDecode(commit.body) as Map;
      expect(body['transaction'], 'synthetic-transaction');
      final writes = body['writes'] as List;
      expect(writes.length, 2);
      expect(writes[0]['updateMask']['fieldPaths'], [
        'handling.status',
        'handling.version',
      ]);
      expect(writes[0]['currentDocument'], {'updateTime': timestamp});
      expect(writes[0]['update']['fields'].keys, ['handling']);
      expect(
        writes[0]['updateTransforms'],
        contains(
          equals({
            'fieldPath': 'handling.startedAt',
            'setToServerValue': 'REQUEST_TIME',
          }),
        ),
      );
      expect(writes[1]['currentDocument'], {'exists': false});
      expect(writes[1]['updateTransforms'], [
        {'fieldPath': 'actedAt', 'setToServerValue': 'REQUEST_TIME'},
      ]);
      expect(
        requests.every((r) => r.url.host == 'firestore.googleapis.com'),
        true,
      );
    },
  );
  test('ABORTED restarts transaction before successful commit', () async {
    commitMode = 'conflict';
    await service.transition(bearer, command());
    expect(
      requests.where((r) => r.url.path.endsWith(':beginTransaction')).length,
      2,
    );
    expect(requests.any((r) => r.url.path.endsWith(':rollback')), false);
    final restarts = requests
        .where((r) => r.url.path.endsWith(':beginTransaction'))
        .toList();
    expect(restarts, hasLength(2));
    expect(
      jsonDecode(
        restarts.last.body,
      )['options']['readWrite']['retryTransaction'],
      'synthetic-transaction',
    );
  });
  for (final mode in ['failure', 'incomplete', 'timeout', 'forbidden']) {
    test(
      'Mock REST $mode never returns success or upstream sensitive body',
      () async {
        commitMode = mode;
        try {
          await service.transition(bearer, command());
          fail('must reject');
        } on SosException catch (e) {
          expect(
            e.code,
            mode == 'forbidden'
                ? 'SOS_FIRESTORE_AUTHORIZATION_FAILED'
                : 'SOS_COMMIT_UNCONFIRMED',
          );
          expect(e.toString(), isNot(contains('do-not-disclose')));
        }
        expect(requests.where((r) => r.url.path.endsWith(':commit')).length, 1);
      },
    );
  }
  test('invalid event rolls back before commit', () async {
    await expectLater(
      store.transaction((tx) async {
        await tx.getEvent('event-1');
        throw const SosException(409, 'SYNTHETIC_REJECTION');
      }),
      throwsA(code('SYNTHETIC_REJECTION')),
    );
    expect(requests.any((r) => r.url.path.endsWith(':commit')), false);
    expect(requests.any((r) => r.url.path.endsWith(':rollback')), true);
  });
  test(
    'transaction reads use writer identity, never the independent reader',
    () async {
      store = FirestoreSosEventStore(
        'demo-hucares-sos',
        store.client,
        readClient: MockClient(
          (_) async =>
              throw StateError('Reader must not access writer transaction'),
        ),
      );
      service = SosEventService(store, service.guard, writesEnabled: true);
      await service.transition(bearer, command());
      expect(requests.where((r) => r.url.path.endsWith(':batchGet')).length, 2);
    },
  );
  test('reject unsafe emulator and path injection without network', () {
    expect(
      () => FirestoreSosEventStore(
        'real-project',
        MockClient((_) async => http.Response('{}', 200)),
        emulator: Uri.parse('http://127.0.0.1:8089'),
      ),
      throwsA(code('SOS_EMULATOR_UNSAFE')),
    );
    expect(
      () => FirestoreSosEventStore(
        'demo-hucares-sos',
        MockClient((_) async => http.Response('{}', 200)),
        emulator: Uri.parse('http://example.com:8089'),
      ),
      throwsA(code('SOS_EMULATOR_UNSAFE')),
    );
  });
}
