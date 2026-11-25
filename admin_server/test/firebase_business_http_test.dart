import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import '../bin/admin_server.dart' as server;
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/memory_sos_store.dart';

void main() {
  late HttpServer listener;
  late Future<void> loop;
  late FirebaseAdminFixture fixture;
  late http.Client client;
  Completer<void>? delayedRead;
  Completer<void>? readStarted;
  Future<http.Response> post(
    Map<String, Object?> data, {
    bool authenticated = true,
  }) => client.post(
    Uri.parse('http://127.0.0.1:${listener.port}'),
    headers: {
      'Content-Type': 'application/json',
      if (authenticated) 'Authorization': fixture.bearer,
    },
    body: jsonEncode(data),
  );
  setUp(() async {
    fixture = FirebaseAdminFixture();
    client = http.Client();
    delayedRead = null;
    readStarted = null;
    server.configuredAdminAuthMode = 'firebase';
    server.firebaseAdminAuth = fixture.auth();
    server.firebaseUsersRequests = IsolatedRequestPool(maxConcurrent: 4);
    server.firebaseReportsRequests = IsolatedRequestPool(maxConcurrent: 4);
    server.sosRequests = IsolatedRequestPool(maxConcurrent: 4);
    final config = FirebaseConfig.fromEnvironment({
      'FIREBASE_ENABLED': 'true',
      'FIREBASE_PROJECT_ID': FirebaseAdminFixture.project,
    });
    http.Client reader() => MockClient((r) async {
      if (r.url.path.endsWith(':runQuery')) {
        expect(r.method, 'POST');
        return http.Response(
          jsonEncode([
            {
              'readTime': '2026-11-22T00:00:00.000Z',
              'document': {
                'name':
                    'projects/${FirebaseAdminFixture.project}/databases/(default)/documents/users/synthetic-user',
                'fields': encodeFirestoreFields({
                  'name': 'Synthetic',
                  'area': null,
                }),
              },
            },
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      expect(r.method, 'GET');
      if (r.url.path.endsWith('/users')) {
        if (readStarted != null && !readStarted!.isCompleted) {
          readStarted!.complete();
        }
        if (delayedRead != null) await delayedRead!.future;
        return http.Response(
          jsonEncode({
            'documents': [
              {
                'name':
                    'projects/${FirebaseAdminFixture.project}/databases/(default)/documents/users/synthetic-user',
                'fields': encodeFirestoreFields({
                  'name': 'Synthetic',
                  'area': null,
                }),
              },
            ],
          }),
          200,
        );
      }
      if (r.url.path.endsWith('/health_reports')) {
        return http.Response('{"documents":[]}', 200);
      }
      return http.Response('{}', 404);
    });
    server.firebaseUsersService = FirebaseUsersService(
      config,
      FirebaseUsersPolicy({}),
      FirestoreReadonlyReader(reader()),
    );
    server.firebaseReportsReader = FirestoreHealthReportReader(
      config,
      {},
      FirestoreReadonlyReader(reader()),
    );
    server.sosEventService = SosEventService(
      MemorySosStore()..documents['sos_events/event-1'] = syntheticSos(),
      SosAdminGuard.firebase(server.firebaseAdminAuth!),
      readsEnabled: true,
      writesEnabled: true,
    );
    listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    loop = server.serveRequests(
      listener,
      allowedTypes: {
        'login',
        'getFirebaseUsers',
        'searchUsers',
        'searchFirebaseUsers',
        'getAllUsers',
        'getFirebaseHealthReportById',
        'getAllReports',
        'searchReports',
        'getFirestoreDashboard',
        'startSosEventProcessing',
        'completeSosEventProcessing',
        'getSosEventById',
        'getSosEventActions',
        'getSosEvents',
        'getServiceStatus',
        'updateEmergencyStatus',
      },
    );
  });
  tearDown(() async {
    if (delayedRead != null && !delayedRead!.isCompleted) {
      delayedRead!.complete();
    }
    await listener.close(force: true);
    await loop;
    server.firebaseAdminAuth?.close();
    server.firebaseAdminAuth = null;
    server.firebaseUsersService?.close();
    server.firebaseUsersService = null;
    server.firebaseReportsReader?.close();
    server.firebaseReportsReader = null;
    server.sosEventService?.close();
    server.sosEventService = null;
    server.configuredAdminAuthMode = 'sqlite';
    client.close();
  });
  test(
    'HTTP permission matrix protects users, health, dashboard and SOS independently',
    () async {
      for (final entry in {
        'getFirebaseUsers': 'users.read',
        'getAllReports': 'health.read',
        'getFirestoreDashboard': 'dashboard.read',
        'getSosEvents': 'sos.read',
        'startSosEventProcessing': 'sos.write',
      }.entries) {
        expect(
          (await post({'type': entry.key}, authenticated: false)).statusCode,
          401,
        );
        final grants = {...fixture.grants};
        fixture.grants.remove(entry.value);
        final denied = await post({'type': entry.key});
        expect(denied.statusCode, 403, reason: entry.key);
        expect(jsonDecode(denied.body)['success'], false);
        fixture.grants = grants;
      }
      fixture.outage = true;
      final unavailable = await post({'type': 'getSosEvents'});
      expect(unavailable.statusCode, 503);
      expect(unavailable.body, isNot(contains('SYNTHETIC_PRIVATE_ERROR')));
    },
  );
  test(
    'HTTP SOS workflow preserves idempotency, history and conflicts',
    () async {
      final start = {
        'type': 'startSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'http-start',
      };
      expect((await post(start)).statusCode, 200);
      expect(jsonDecode((await post(start)).body)['data']['replayed'], true);
      final bad = await post({
        'type': 'completeSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'http-complete',
      });
      expect(bad.statusCode, 409);
      expect(jsonDecode(bad.body)['code'], 'SOS_VERSION_CONFLICT');
      final complete = {
        'type': 'completeSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 1,
        'clientRequestId': 'http-complete',
      };
      expect((await post(complete)).statusCode, 200);
      expect(jsonDecode((await post(complete)).body)['data']['replayed'], true);
      final detail = jsonDecode(
        (await post({'type': 'getSosEventById', 'sosEventId': 'event-1'})).body,
      )['data']['event'];
      expect(detail['handling']['status'], 'completed');
      expect(detail['resident']['state'], 'active');
      final history =
          jsonDecode(
                (await post({
                  'type': 'getSosEventActions',
                  'sosEventId': 'event-1',
                })).body,
              )['data']['actions']
              as List;
      expect(history, hasLength(2));
      expect(
        (await post({
          'type': 'getSosEventById',
          'sosEventId': 'missing-event',
        })).statusCode,
        404,
      );
    },
  );
  test(
    'malformed HTTP envelopes and expired Firebase tokens fail without leaks',
    () async {
      for (final raw in [
        '[]',
        'null',
        '{"type":123}',
        '{"type":""}',
        '{"secret":"SYNTHETIC_SECRET",',
      ]) {
        final r = await client.post(
          Uri.parse('http://127.0.0.1:${listener.port}'),
          body: raw,
        );
        expect(r.statusCode, 400);
        expect(jsonDecode(r.body)['code'], 'INVALID_REQUEST');
        expect(r.body, isNot(contains('SYNTHETIC_SECRET')));
      }
      final expired = fixture.token(
        content: fixture.claims({
          'exp': FirebaseAdminFixture.now.millisecondsSinceEpoch ~/ 1000 - 1,
        }),
      );
      final r = await client.post(
        Uri.parse('http://127.0.0.1:${listener.port}'),
        headers: {'Authorization': 'Bearer $expired'},
        body: jsonEncode({'type': 'getFirebaseUsers'}),
      );
      expect(r.statusCode, 401);
      expect(r.body, isNot(contains(expired)));
    },
  );
  test(
    'legacy search alias preserves global exact-search metadata and response array',
    () async {
      final response = await post({
        'type': 'searchUsers',
        'keyword': 'Synthetic',
      });
      expect(response.statusCode, 200);
      final body = jsonDecode(response.body);
      expect(body['data'], isA<List>());
      expect(body['data'], hasLength(1));
      expect(body['searchScope'], 'collection');
      expect(body['searchMode'], 'exact');
      expect(body['searchField'], 'name');
      expect(body['caseSensitive'], true);
      expect(body['readTime'], isA<String>());
      final next = await post({
        'type': 'searchFirebaseUsers',
        'keyword': 'Synthetic',
      });
      expect(next.statusCode, 200);
      expect(jsonDecode(next.body)['data']['searchMode'], 'exact');
    },
  );
  test(
    'login, legacy user alias, new list, health missing, SOS and dashboard use Firebase permissions',
    () async {
      final login = await post({
        'type': 'login',
        'idToken': fixture.token(),
      }, authenticated: false);
      expect(login.statusCode, 200);
      expect(jsonDecode(login.body)['authSource'], 'firebase');
      final list = await post({'type': 'getFirebaseUsers'});
      expect(list.statusCode, 200);
      expect(jsonDecode(list.body)['source'], 'firestore');
      final legacy = await post({'type': 'getAllUsers'});
      expect(legacy.statusCode, 200);
      expect(
        (jsonDecode(legacy.body)['data'] as List).single['id'],
        'synthetic-user',
      );
      final detail = await post({
        'type': 'getFirebaseHealthReportById',
        'uid': 'synthetic-user',
      });
      expect(detail.statusCode, 404);
      expect((await post({'type': 'getAllReports'})).statusCode, 200);
      expect(
        (await post({
          'type': 'searchReports',
          'keyword': 'synthetic',
        })).statusCode,
        200,
      );
      final dashboard = await post({'type': 'getFirestoreDashboard'});
      expect(dashboard.statusCode, 200);
      expect(jsonDecode(dashboard.body)['data']['activeSosCount'], 1);
      final sos = await post({
        'type': 'startSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'http-operation',
      });
      expect(sos.statusCode, 200);
      expect(jsonDecode(sos.body)['data']['handlingStatus'], 'processing');
    },
  );
  test(
    'unauthenticated and revoked roles are rejected; SQLite routes never become fallback',
    () async {
      expect(
        (await post({
          'type': 'getFirebaseUsers',
        }, authenticated: false)).statusCode,
        401,
      );
      fixture.missingRole = true;
      expect((await post({'type': 'getSosEvents'})).statusCode, 403);
      expect(
        (await post({
          'type': 'login',
          'idToken': 'invalid',
        }, authenticated: false)).statusCode,
        401,
      );
      expect(
        (await post({
          'type': 'updateEmergencyStatus',
          'emergencyId': 'event-1',
          'status': 'processing',
        })).statusCode,
        409,
      );
    },
  );
  test(
    'slow cloud user read does not block SOS or service status; shutdown drains work',
    () async {
      delayedRead = Completer<void>();
      readStarted = Completer<void>();
      final pending = post({'type': 'getFirebaseUsers'});
      await readStarted!.future.timeout(const Duration(seconds: 5));
      final sos = await post({
        'type': 'getSosEvents',
      }).timeout(const Duration(seconds: 3));
      expect(sos.statusCode, 200);
      final status = await post({
        'type': 'getServiceStatus',
      }).timeout(const Duration(seconds: 3));
      expect(status.statusCode, 200);
      delayedRead!.complete();
      expect((await pending).statusCode, 200);
    },
  );
}
