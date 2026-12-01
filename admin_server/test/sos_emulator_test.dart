import 'dart:math';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields, decodeFirestoreFields;
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/memory_sos_store.dart';
import 'support/sos_emulator_fixture.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'sos_event_service_test.dart' show code;

/// Opt-in REAL LOCAL EMULATOR test. Never ADC, never a cloud project.
void main() {
  final address = Platform.environment['SOS_TEST_EMULATOR_HOST'];
  test(
    'Emulator transaction persists case and audit; replay does not duplicate',
    () async {
      final uri = Uri.parse('http://$address');
      if (uri.host != '127.0.0.1' ||
          uri.port != 9099 ||
          uri.userInfo.isNotEmpty ||
          !const ['', '/'].contains(uri.path) ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw StateError('Only a local emulator is permitted');
      }
      final project = 'demo-sos-${DateTime.now().microsecondsSinceEpoch}';
      final db = 'projects/$project/databases/(default)';
      final id = 'emulator-${DateTime.now().microsecondsSinceEpoch}';
      final client = SosEmulatorClient(project: project);
      final store = FirestoreSosEventStore(project, client, emulator: uri);
      final sessions = AdminSessionStore();
      final service = SosEventService(
        store,
        SosAdminGuard(sessions, (_) async => true, {7}),
        writesEnabled: true,
        readsEnabled: true,
      );
      final bearer = 'Bearer ${sessions.create(7)}';
      Uri endpoint(String suffix) =>
          uri.replace(path: '/v1/$db/documents$suffix');
      try {
        final data = syntheticSos()..['sosEventId'] = id;
        final seed = await client
            .post(
              endpoint(':commit'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'writes': [
                  {
                    'update': {
                      'name': '$db/documents/sos_events/$id',
                      'fields': encodeFirestoreFields(data),
                    },
                    'currentDocument': {'exists': false},
                  },
                ],
              }),
            )
            .timeout(const Duration(seconds: 10));
        expect(seed.statusCode, 200);
        final command = <String, dynamic>{
          'type': 'startSosEventProcessing',
          'sosEventId': id,
          'expectedVersion': 0,
          'clientRequestId': 'start-1',
        };
        expect((await service.transition(bearer, command))['replayed'], false);
        expect((await service.transition(bearer, command))['replayed'], true);
        await service.transition(bearer, {
          'type': 'completeSosEventProcessing',
          'sosEventId': id,
          'expectedVersion': 1,
          'clientRequestId': 'complete-1',
        });
        final saved = await client.get(endpoint('/sos_events/$id'));
        final event = decodeFirestoreFields(
          jsonDecode(saved.body)['fields'] as Map,
        );
        expect((event['handling'] as Map)['status'], 'completed');
        expect((event['handling'] as Map)['startedAt'], isA<DateTime>());
        expect((event['handling'] as Map)['completedAt'], isA<DateTime>());
        expect((event['resident'] as Map)['state'], 'active');
        final actions = await client.get(endpoint('/sos_events/$id/actions'));
        expect((jsonDecode(actions.body)['documents'] as List).length, 2);
        final detail = await service.read(bearer, {
          'type': 'getSosEventById',
          'sosEventId': id,
        });
        expect((detail['event'] as Map)['handling']['status'], 'completed');
        final history = await service.read(bearer, {
          'type': 'getSosEventActions',
          'sosEventId': id,
          'limit': 1,
        });
        expect((history['actions'] as List).length, 1);
        final next = await service.read(bearer, {
          'type': 'getSosEventActions',
          'sosEventId': id,
          'limit': 1,
          'pageToken': history['nextPageToken'],
        });
        expect((next['actions'] as List).length, 1);
        expect(next['nextPageToken'], isNull);
        final page = await service.read(bearer, {
          'type': 'getSosEvents',
          'handlingStatus': 'completed',
          'residentState': 'active',
        });
        expect(
          (page['events'] as List).any((e) => e['sosEventId'] == id),
          true,
        );
      } finally {
        // Exact synthetic IDs in a demo-only loopback emulator, never live data.
        for (final path in [
          '/sos_events/$id/actions/start-1',
          '/sos_events/$id/actions/complete-1',
          '/sos_events/$id',
        ]) {
          await client
              .delete(endpoint(path))
              .timeout(const Duration(seconds: 5));
        }
        store.close();
      }
    },
    skip: address == null
        ? 'No local emulator configured; not a live Firebase test'
        : false,
  );
  group(
    'Real loopback Firestore acceptance',
    () {
      late SosEmulatorFixture f;
      setUp(() {
        if (address != '127.0.0.1:9099') {
          throw StateError('Use only 127.0.0.1:9099');
        }
        f = SosEmulatorFixture(
          project:
              'demo-sos-${Random.secure().nextInt(0x7fffffff).toRadixString(16)}',
        );
      });
      tearDown(() async => f.close());
      test('list filters, pagination and detail with unknown GPS', () async {
        final a = await f.seed('a'), b = await f.seed('b');
        await f.seed('c', status: 'completed', state: 'withdrawn');
        final input = {
          'type': 'getSosEvents',
          'handlingStatus': 'pending',
          'residentState': 'active',
          'limit': 1,
        };
        final first = await f.service.read(f.bearer, input);
        expect((first['events'] as List).single['sosEventId'], b);
        final second = await f.service.read(f.bearer, {
          ...input,
          'pageToken': first['nextPageToken'],
        });
        expect((second['events'] as List).single['sosEventId'], a);
        expect(second['nextPageToken'], isNull);
        expect(second['readTime'], first['readTime']);
        final detail = await f.service.read(f.bearer, {
          'type': 'getSosEventById',
          'sosEventId': a,
        });
        expect(
          (detail['event'] as Map)['resident']['location']['latitude'],
          isNull,
        );
        expect(
          (detail['event'] as Map)['resident']['location']['longitude'],
          isNull,
        );
      });
      test(
        'two administrators competing create one transition and one action',
        () async {
          final id = await f.seed('race');
          Future<String> start(int admin) async {
            try {
              await f.service.transition(
                'Bearer ${f.sessions.create(admin)}',
                f.command(id, request: 'admin-$admin'),
              );
              return 'ok';
            } on SosException catch (e) {
              return e.code;
            }
          }

          final result = await Future.wait([start(7), start(8)]);
          expect(result.where((r) => r == 'ok').length, 1);
          expect(
            result.where((r) => r != 'ok').single,
            anyOf(
              'SOS_VERSION_CONFLICT',
              'SOS_STATE_CONFLICT',
              'SOS_RETRY_REQUIRED',
            ),
          );
          expect((await f.actions(id)).length, 1);
          expect((await f.saved(id))['handling'], containsPair('version', 1));
        },
      );
      test(
        'simultaneous identical request is persisted exactly once',
        () async {
          final id = await f.seed('replay');
          final results = await Future.wait([
            f.service.transition(f.bearer, f.command(id)),
            f.service.transition(f.bearer, f.command(id)),
          ]);
          expect(results.where((r) => r['replayed'] == true).length, 1);
          expect((await f.actions(id)).length, 1);
        },
      );
      test(
        'server commit failure on second write does not partially update event',
        () async {
          final id = await f.seed('atomic');
          final existing = <String, Object?>{
            'schemaVersion': 1,
            'sosEventId': id,
            'operationId': 'occupied',
            'action': 'startSosEventProcessing',
            'actorAdminId': 8,
            'fromStatus': 'pending',
            'toStatus': 'processing',
            'fromVersion': 0,
            'toVersion': 1,
            'actedAt': DateTime.utc(2026, 11, 22),
          };
          final seed = await f.client.post(
            f.endpoint(':commit'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name':
                        '${f.database}/documents/sos_events/$id/actions/occupied',
                    'fields': encodeFirestoreFields(existing),
                  },
                  'currentDocument': {'exists': false},
                },
              ],
            }),
          );
          expect(seed.statusCode, 200);
          await expectLater(
            f.store.transaction((tx) async {
              final doc = await tx.getEvent(id);
              tx.updateHandling(
                id,
                doc!,
                {'status': 'processing', 'version': 1},
                {'startedAt', 'updatedAt'},
              );
              tx.createAction(id, 'occupied', {...existing, 'actorAdminId': 7});
            }),
            throwsA(code('SOS_RETRY_REQUIRED')),
          );
          final event = await f.saved(id);
          expect((event['handling'] as Map)['status'], 'pending');
          expect((event['handling'] as Map)['version'], 0);
          expect((await f.actions(id)).single['actorAdminId'], 8);
        },
      );
      test(
        'timestamps are real server transforms and resident/unknown fields survive',
        () async {
          final sourceTime = DateTime.utc(2026, 11, 18, 9, 20, 58, 779, 457);
          final id = await f.seed('timestamp', time: sourceTime);
          final before = await f.saved(id);
          await f.service.transition(f.bearer, f.command(id));
          final started = await f.saved(id), actions = await f.actions(id);
          expect((started['handling'] as Map)['startedAt'], isA<DateTime>());
          expect(
            (started['handling'] as Map)['startedAt'],
            actions.single['actedAt'],
          );
          expect(started['resident'], before['resident']);
          expect(started['unknownFutureField'], before['unknownFutureField']);
          await f.service.transition(
            f.bearer,
            f.command(id, request: 'finish', version: 1, complete: true),
          );
          final after = await f.saved(id);
          expect((after['handling'] as Map)['completedAt'], isA<DateTime>());
          expect(after['resident'], before['resident']);
          final dto = await f.service.read(f.bearer, {
            'type': 'getSosEventById',
            'sosEventId': id,
          });
          expect(
            (dto['event'] as Map)['resident']['reportedAt'],
            sourceTime.toIso8601String(),
          );
        },
      );
      test(
        'unauthorized operations make zero cloud calls; invalid transitions add no audit',
        () async {
          final id = await f.seed('authorization');
          final count = f.client.requests;
          await expectLater(
            f.service.transition(null, f.command(id)),
            throwsA(code('ADMIN_SESSION_REQUIRED')),
          );
          await expectLater(
            f.service.transition(
              'Bearer ${f.sessions.create(9)}',
              f.command(id),
            ),
            throwsA(code('SOS_ADMIN_FORBIDDEN')),
          );
          expect(f.client.requests, count);
          await expectLater(
            f.service.transition(f.bearer, f.command(id, complete: true)),
            throwsA(code('SOS_STATE_CONFLICT')),
          );
          await expectLater(
            f.service.transition(f.bearer, f.command(id, version: 9)),
            throwsA(code('SOS_VERSION_CONFLICT')),
          );
          expect(await f.actions(id), isEmpty);
        },
      );
      test(
        'snapshot cursor keeps its original ordering after event update',
        () async {
          final a = await f.seed('snap-a'), b = await f.seed('snap-b');
          final input = {
            'type': 'getSosEvents',
            'limit': 1,
            'handlingStatus': 'pending',
            'residentState': 'active',
          };
          final first = await f.service.read(f.bearer, input);
          expect((first['events'] as List).single['sosEventId'], b);
          final update = await f.client.post(
            f.endpoint(':commit'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name': '${f.database}/documents/sos_events/$a',
                    'fields': encodeFirestoreFields({
                      'resident': {'reportedAt': DateTime.utc(2027)},
                    }),
                  },
                  'updateMask': {
                    'fieldPaths': ['resident.reportedAt'],
                  },
                  'currentDocument': {'exists': true},
                },
              ],
            }),
          );
          expect(update.statusCode, 200);
          final next = await f.service.read(f.bearer, {
            ...input,
            'pageToken': first['nextPageToken'],
          });
          expect((next['events'] as List).single['sosEventId'], a);
          expect(
            (next['events'] as List).single['resident']['reportedAt'],
            '2026-11-22T00:00:00.000Z',
          );
          final fresh = await f.service.read(f.bearer, input);
          expect((fresh['events'] as List).single['sosEventId'], a);
        },
      );
    },
    skip: address == null
        ? 'No local emulator configured; not a live Firebase test'
        : false,
  );
}
