import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_bootstrap.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'firestore_supply_service_test.dart' show supplyError;

void main() {
  test(
    'mesh listing uses stable default name order and scoped raw-free mask across pages',
    () async {
      final requests = <http.Request>[];
      final store = FirestoreSupplyStore(
        project: 'demo-hucares-sos',
        emulator: Uri.parse('http://127.0.0.1:9099'),
        reader: MockClient((r) async {
          requests.add(r);
          expect(r.method, 'GET');
          expect(r.url.path, endsWith('/documents/mesh_supply_packets'));
          expect(r.url.queryParameters.containsKey('orderBy'), false);
          expect(
            r.url.queryParametersAll['mask.fieldPaths'],
            contains('exchangeId'),
          );
          expect(
            r.url.queryParametersAll['mask.fieldPaths'],
            isNot(contains('rawPacket')),
          );
          return http.Response(jsonEncode({'documents': []}), 200);
        }),
      );
      await store.list(
        'mesh_supply_packets',
        limit: 1,
        pageToken: 'synthetic+token',
      );
      expect(
        requests.single.url.queryParameters['pageToken'],
        'synthetic+token',
      );
      store.close();
    },
  );
  const project = 'demo-hucares-sos';
  const database = 'projects/$project/databases/(default)';
  http.Response json(Object data, [int code = 200]) => http.Response(
    jsonEncode(data),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  test('disabled module has zero credential/client creation', () async {
    var clients = 0;
    expect(
      await createFirestoreSupplyService(
        {},
        null,
        readerFactory: () async {
          clients++;
          throw StateError('must not connect');
        },
      ),
      null,
    );
    expect(clients, 0);
  });
  test('live writes rejected before any reader/writer or ADC setup', () async {
    final fixture = FirebaseAdminFixture(),
        auth = FirebaseAdminFixture().auth();
    var clients = 0;
    try {
      await expectLater(
        createFirestoreSupplyService(
          {
            'ADMIN_AUTH_MODE': 'firebase',
            'FIREBASE_ADMIN_ENABLED': 'true',
            'FIREBASE_ENABLED': 'true',
            'FIREBASE_PROJECT_ID': project,
            'FIREBASE_ADMIN_ENV': 'live',
            'SUPPLY_ENABLED': 'true',
            'SUPPLY_WRITES_ENABLED': 'true',
            'SUPPLY_SCOPE': 'project',
          },
          auth,
          readerFactory: () async {
            clients++;
            return fixture.roleClient();
          },
        ),
        throwsA(supplyError('SUPPLY_LIVE_WRITES_NOT_APPROVED')),
      );
      expect(clients, 0);
    } finally {
      auth.close();
    }
  });
  test(
    'configuration, wrong project, SQLite mode and unsafe emulator are rejected',
    () async {
      final auth = FirebaseAdminFixture().auth();
      final base = {
        'ADMIN_AUTH_MODE': 'firebase',
        'FIREBASE_ADMIN_ENABLED': 'true',
        'FIREBASE_ENABLED': 'true',
        'FIREBASE_PROJECT_ID': project,
        'FIREBASE_ADMIN_ENV': 'emulator',
        'SUPPLY_ENABLED': 'true',
        'SUPPLY_READS_ENABLED': 'true',
        'SUPPLY_SCOPE': 'project',
        'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
        'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
      };
      try {
        for (final env in [
          {...base, 'FIREBASE_PROJECT_ID': 'other-project'},
          {
            ...base,
            'ADMIN_AUTH_MODE': 'sqlite',
            'FIREBASE_ADMIN_ENABLED': 'false',
          },
          {...base, 'FIRESTORE_EMULATOR_HOST': 'example.invalid:9099'},
          {...base, 'SUPPLY_SCOPE': 'unknown'},
        ]) {
          await expectLater(
            createFirestoreSupplyService(env, auth),
            throwsA(isA<SupplyException>()),
          );
        }
      } finally {
        auth.close();
      }
    },
  );
  test(
    'resident cancellation between transaction read and commit aborts and rejects retried handling',
    () async {
      final fixture = FirebaseAdminFixture(),
          auth = FirebaseAdminFixture().auth();
      var cancelled = false, commits = 0, metadataWrites = 0;
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((_) async => json({}, 404)),
        writer: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          if (request.url.path.endsWith(':beginTransaction')) {
            return json({'transaction': 'synthetic-tx'});
          }
          if (request.url.path.endsWith(':batchGet')) {
            final path = (body['documents'] as List).single as String;
            if (path.endsWith('/supply_requests/request-1')) {
              return json([
                {
                  'found': {
                    'name': path,
                    'fields': encodeFirestoreFields({
                      'status': cancelled ? 'cancelled' : 'pending',
                    }),
                  },
                },
              ]);
            }
            return json([
              {'missing': path},
            ]);
          }
          if (request.url.path.endsWith(':commit')) {
            commits++;
            final writes = body['writes'] as List;
            expect(writes, hasLength(2));
            expect(
              writes[0]['update']['name'],
              endsWith('/supply_request_handling/request-1'),
            );
            expect(
              writes[1]['update']['name'],
              endsWith('/supply_operations/race-start'),
            );
            cancelled =
                true; // Simulates the resident winning Firestore's conflict.
            return json({
              'error': {'status': 'ABORTED'},
            }, 409);
          }
          if (request.url.path.endsWith(':rollback')) return json({});
          metadataWrites++;
          throw StateError('Unexpected transport operation');
        }),
      );
      final service = FirestoreSupplyService(
        store,
        auth,
        readsEnabled: true,
        writesEnabled: true,
      );
      try {
        await expectLater(
          service.execute(fixture.bearer, {
            'type': 'startSupplyRequestProcessing',
            'requestId': 'request-1',
            'expectedVersion': 0,
            'clientRequestId': 'race-start',
          }),
          throwsA(supplyError('SUPPLY_RESIDENT_STATE_CONFLICT')),
        );
        expect(commits, 1);
        expect(cancelled, true);
        expect(metadataWrites, 0);
      } finally {
        service.close();
        auth.close();
      }
    },
  );
  test(
    'GET pagination and masks fixed to active collections, raw unknown fields never projected',
    () async {
      final requests = <http.Request>[];
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((r) async {
          requests.add(r);
          expect(r.method, 'GET');
          expect(r.url.host, 'firestore.googleapis.com');
          return json({
            'documents': [
              {
                'name': '$database/documents/supply_items/water',
                'fields': encodeFirestoreFields(syntheticSupplyItem()),
              },
            ],
            'nextPageToken': 'synthetic-next',
          });
        }),
      );
      try {
        final page = await store.list(
          'supply_items',
          limit: 1,
          pageToken: 'synthetic+prior',
        );
        expect(page.nextPageToken, 'synthetic-next');
        expect(requests.single.url.query, contains('orderBy=__name__%20asc'));
        expect(
          requests.single.url.query,
          contains('pageToken=synthetic%2Bprior'),
        );
        expect(
          requests.single.url.queryParameters['pageToken'],
          'synthetic+prior',
        );
        expect(
          requests.single.url.queryParametersAll['mask.fieldPaths'],
          supplyFields['supply_items'],
        );
        await expectLater(
          store.get('pledges', 'old'),
          throwsA(supplyError('SUPPLY_INVALID_ID')),
        );
        await expectLater(
          store.get('supply_items', '../bad'),
          throwsA(supplyError('SUPPLY_INVALID_ID')),
        );
        expect(requests, hasLength(1));
      } finally {
        store.close();
      }
    },
  );
  test(
    'transaction uses writer for reads and atomic commit, preserving priority across aborted begin',
    () async {
      final writes = <http.Request>[], reads = <http.Request>[];
      var commits = 0, begins = 0;
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((r) async {
          reads.add(r);
          return json({});
        }),
        writer: MockClient((r) async {
          writes.add(r);
          expect(r.followRedirects, false);
          if (r.url.path.endsWith(':beginTransaction')) {
            begins++;
            if (commits > 0) {
              expect(
                jsonDecode(r.body)['options']['readWrite']['retryTransaction'],
                'synthetic-tx',
              );
            }
            if (begins == 2) {
              return json({
                'error': {'status': 'ABORTED'},
              }, 409);
            }
            return json({'transaction': 'synthetic-tx'});
          }
          if (r.url.path.endsWith(':batchGet')) {
            return json([
              {
                'found': {
                  'name': '$database/documents/supply_items/water',
                  'fields': encodeFirestoreFields(syntheticSupplyItem()),
                  'updateTime': '2026-11-22T00:00:00Z',
                },
              },
            ]);
          }
          if (r.url.path.endsWith(':commit')) {
            commits++;
            final body = jsonDecode(r.body);
            expect(body['writes'], hasLength(2));
            expect(body['writes'][0]['updateMask']['fieldPaths'], [
              'inventoryQty',
            ]);
            expect(body['writes'][1]['currentDocument'], {'exists': false});
            expect(
              body['writes'][1]['updateTransforms'][0]['fieldPath'],
              'createdAt',
            );
            if (commits == 1) {
              return json({
                'error': {'status': 'ABORTED'},
              }, 409);
            }
            return json({
              'commitTime': '2026-11-22T00:00:01Z',
              'writeResults': [{}, {}],
            });
          }
          return json({});
        }),
      );
      try {
        final result = await store.transaction((tx) async {
          final doc = (await tx.get('supply_items', 'water'))!;
          tx.update('supply_items', doc, {'inventoryQty': 5});
          tx.create(
            'supply_operations',
            'operation-1',
            {'type': 'updateStock'},
            serverTimes: {'createdAt'},
          );
          return 'committed';
        });
        expect(result, 'committed');
        expect(commits, 2);
        expect(begins, 3);
        expect(reads, isEmpty);
        expect(writes.where((r) => r.url.path.endsWith(':rollback')), isEmpty);
      } finally {
        store.close();
      }
    },
  );
  test('uncertain commit is not retried or reported successful', () async {
    var commits = 0;
    final store = FirestoreSupplyStore(
      project: project,
      reader: MockClient((_) async => json({})),
      writer: MockClient((r) async {
        if (r.url.path.endsWith(':beginTransaction')) {
          return json({'transaction': 'synthetic-tx'});
        }
        if (r.url.path.endsWith(':commit')) {
          commits++;
          return json({
            'error': {
              'status': 'UNAVAILABLE',
              'message': 'SYNTHETIC_PRIVATE_RESPONSE',
            },
          }, 503);
        }
        return json({});
      }),
    );
    try {
      await expectLater(
        store.transaction((tx) async {
          tx.create('supply_operations', 'op', {'type': 'updateStock'});
          return true;
        }),
        throwsA(supplyError('SUPPLY_COMMIT_UNCONFIRMED')),
      );
      expect(commits, 1);
    } finally {
      store.close();
    }
  });
  test(
    'permission errors and timeouts are safe; invalid local scope never opens transport',
    () async {
      for (final timeout in [false, true]) {
        final store = FirestoreSupplyStore(
          project: project,
          reader: MockClient((_) async {
            if (timeout) throw TimeoutException('SYNTHETIC_PRIVATE_RESPONSE');
            return json({
              'error': {'message': 'SYNTHETIC_PRIVATE_RESPONSE'},
            }, 403);
          }),
        );
        try {
          await expectLater(
            store.get('supply_items', 'water'),
            throwsA(
              supplyError(
                timeout
                    ? 'SUPPLY_TIMEOUT'
                    : 'SUPPLY_FIRESTORE_PERMISSION_DENIED',
              ),
            ),
          );
        } finally {
          store.close();
        }
      }
      final client = MockClient(
        (_) async => throw StateError('must not connect'),
      );
      expect(
        () => FirestoreSupplyStore(
          project: 'bitchat-android-disaster-app',
          reader: client,
          emulator: Uri.parse('http://127.0.0.1:9099'),
        ),
        throwsA(supplyError('SUPPLY_STORE_CONFIGURATION')),
      );
      client.close();
    },
  );
  test(
    'handling metadata is batch-read with a field mask; missing rows map to null, not invented actors',
    () async {
      var requests = 0;
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((r) async {
          requests++;
          expect(r.method, 'POST');
          expect(r.url.path.endsWith(':batchGet'), true);
          final body = jsonDecode(r.body);
          expect(body['documents'], hasLength(2));
          expect(
            body['mask']['fieldPaths'],
            supplyFields['supply_request_handling'],
          );
          return json([
            {
              'missing':
                  '$database/documents/supply_request_handling/request-b',
            },
            {
              'found': {
                'name': '$database/documents/supply_request_handling/request-a',
                'fields': encodeFirestoreFields({
                  'requestId': 'request-a',
                  'status': 'processing',
                }),
              },
            },
          ]);
        }),
      );
      try {
        final result = await store.getMany('supply_request_handling', [
          'request-a',
          'request-b',
        ]);
        expect(result['request-a']!.data['status'], 'processing');
        expect(result['request-b'], null);
        expect(requests, 1);
        expect(await store.getMany('supply_request_handling', []), isEmpty);
        expect(requests, 1);
      } finally {
        store.close();
      }
    },
  );
  test(
    'pledge and user writes forbidden even on approved transaction client',
    () async {
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((_) async => json({})),
        writer: MockClient(
          (r) async => json(
            r.url.path.endsWith(':beginTransaction')
                ? {'transaction': 'synthetic-tx'}
                : {},
          ),
        ),
      );
      try {
        await expectLater(
          store.transaction((tx) async {
            tx.create('supply_pledges', 'pledge', {'status': 'delivered'});
          }),
          throwsA(supplyError('SUPPLY_DOCUMENT_READ_ONLY')),
        );
      } finally {
        store.close();
      }
    },
  );
  test(
    'persistent contention is bounded to five attempts and preserves retry priority',
    () async {
      var begins = 0, commits = 0;
      final store = FirestoreSupplyStore(
        project: project,
        reader: MockClient((_) async => json({})),
        writer: MockClient((r) async {
          if (r.url.path.endsWith(':beginTransaction')) {
            if (begins > 0) {
              expect(
                jsonDecode(r.body)['options']['readWrite']['retryTransaction'],
                'retry-$begins',
              );
            }
            begins++;
            return json({'transaction': 'retry-$begins'});
          }
          if (r.url.path.endsWith(':commit')) {
            commits++;
            return json({
              'error': {'status': 'ABORTED'},
            }, 409);
          }
          fail('Unexpected request during contention');
        }),
      );
      try {
        await expectLater(
          store.transaction((tx) async {
            tx.create('supply_items', 'bounded', {'inventoryQty': 1});
          }),
          throwsA(supplyError('SUPPLY_RETRY_REQUIRED')),
        );
        expect(begins, 5);
        expect(commits, 5);
      } finally {
        store.close();
      }
    },
  );
}
