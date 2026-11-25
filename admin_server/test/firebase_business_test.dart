import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firestore_dashboard.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_sos_store.dart';

void main() {
  late FirebaseAdminFixture fixture;
  late FirebaseAdminAuth auth;
  late FirebaseUsersService users;
  late FirestoreHealthReportReader reports;
  late MemorySosStore store;
  late SosEventService sos;
  late List<http.Request> requests;
  var missing = false;
  final db = 'projects/${FirebaseAdminFixture.project}/databases/(default)';
  Map<String, Object?> document(String path, Map<String, Object?> fields) => {
    'name': '$db/documents/$path',
    'fields': encodeFirestoreFields(fields),
  };
  setUp(() {
    fixture = FirebaseAdminFixture();
    auth = fixture.auth();
    requests = [];
    missing = false;
    final config = FirebaseConfig.fromEnvironment({
      'FIREBASE_ENABLED': 'true',
      'FIREBASE_PROJECT_ID': FirebaseAdminFixture.project,
    });
    http.Client transport() => MockClient((r) async {
      requests.add(r);
      if (r.url.path.endsWith(':runQuery')) {
        expect(r.method, 'POST');
        return http.Response(
          jsonEncode([
            {'readTime': '2026-11-22T00:00:00Z'},
          ]),
          200,
        );
      }
      expect(r.method, 'GET');
      expect(r.url.path, isNot(contains('health_report_sensitive')));
      if (missing) return http.Response('{}', 404);
      final list =
          r.url.path.endsWith('/users') ||
          r.url.path.endsWith('/health_reports');
      final isUser = r.url.path.contains('/users');
      final raw = isUser
          ? document('users/user-1', {
              'id': 'do-not-trust',
              'name': 'Synthetic Resident',
              'area': 'Synthetic area',
              'email': 'synthetic@example.invalid',
              'phone': 'synthetic',
              'medicalInfo': 'NEVER_EXPOSE',
            })
          : document('health_reports/user-1', {
              'id': 'synthetic-event',
              'name': 'Synthetic Resident',
              'reporterId': 'user-1',
              'status': '輕傷',
              'sos': true,
              'lat': 0.0,
              'lng': 0.0,
              'reportTime': 'not-a-time',
              'taskStatus': 'accepted',
              'medicalInfo': 'NEVER_EXPOSE',
            });
      return http.Response(
        jsonEncode(
          list
              ? {
                  'documents': [raw],
                  'nextPageToken': 'synthetic-next',
                }
              : raw,
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    users = FirebaseUsersService(
      config,
      FirebaseUsersPolicy({7}),
      FirestoreReadonlyReader(transport()),
    );
    reports = FirestoreHealthReportReader(config, {
      7,
    }, FirestoreReadonlyReader(transport()));
    store = MemorySosStore()..documents['sos_events/event-1'] = syntheticSos();
    sos = SosEventService(
      store,
      SosAdminGuard.firebase(auth),
      readsEnabled: true,
      writesEnabled: true,
    );
  });
  tearDown(() => auth.close());
  test(
    'Firebase user list and global exact search preserve UID and masks',
    () async {
      final principal = await auth.authenticate(fixture.bearer);
      final data = await users.list(principal, {
        'type': 'getFirebaseUsers',
        'limit': 1,
      });
      expect((data['users'] as List).single, {
        'uid': 'user-1',
        'name': 'Synthetic Resident',
        'area': 'Synthetic area',
        'registeredAt': null,
      });
      expect(requests.single.url.queryParametersAll['mask.fieldPaths'], [
        'name',
        'area',
        'registeredAt',
      ]);
      final search = await users.search(principal, {
        'type': 'searchFirebaseUsers',
        'keyword': 'absent',
        'limit': 1,
      });
      expect(search['users'], isEmpty);
      expect(search['nextPageToken'], null);
      expect(search['searchScope'], 'collection');
      expect(search['searchMode'], 'exact');
    },
  );
  test(
    'contact data requires separate grant and remains absent from list',
    () async {
      var principal = await auth.authenticate(fixture.bearer);
      final contact = await users.get(principal, {
        'type': 'getFirebaseUserById',
        'uid': 'user-1',
      });
      expect(contact['email'], 'synthetic@example.invalid');
      expect(contact.containsKey('medicalInfo'), false);
      fixture.grants.remove('users.contact.read');
      principal = await auth.authenticate(fixture.bearer);
      expect(
        (await users.get(principal, {'uid': 'user-1'})).containsKey('email'),
        false,
      );
    },
  );
  test('readers enforce independent user versus health permission', () async {
    fixture.grants = {'health.read'};
    final principal = await auth.authenticate(fixture.bearer);
    await expectLater(
      users.list(principal, {}),
      throwsA(isA<FirebaseAdminException>()),
    );
    expect(requests, isEmpty);
    expect(
      (await reports.list(principal, {}, sosOnly: false))['reports'],
      hasLength(1),
    );
  });
  test(
    'health status search filters source page without losing next cursor',
    () async {
      final principal = await auth.authenticate(fixture.bearer);
      final data = await reports.list(principal, {
        'status': '安全',
      }, sosOnly: false);
      expect(data['reports'], isEmpty);
      expect(data['nextPageToken'], 'synthetic-next');
      expect(data['filterScope'], 'source_page');
      await expectLater(
        reports.list(principal, {'status': 'green'}, sosOnly: false),
        throwsA(isA<FirebaseReportsException>()),
      );
    },
  );
  test(
    'health detail preserves unknown location/time and never reads sensitive or task fields',
    () async {
      final principal = await auth.authenticate(fixture.bearer);
      final data = await reports.get(principal, {
        'type': 'getFirebaseHealthReportById',
        'uid': 'user-1',
      });
      expect(data['latitude'], null);
      expect(data['longitude'], null);
      expect(data['reportTime'], null);
      expect(data['sos'], true);
      expect(data.containsKey('taskStatus'), false);
      expect(data.containsKey('medicalInfo'), false);
      expect(data['status'], '輕傷');
      missing = true;
      await expectLater(
        reports.get(principal, {'uid': 'user-1'}),
        throwsA(
          isA<FirebaseReportsException>().having(
            (e) => e.statusCode,
            'status',
            404,
          ),
        ),
      );
    },
  );
  test(
    'health UID rejects paths and no implicit SQLite lookup occurs',
    () async {
      final principal = await auth.authenticate(fixture.bearer);
      await expectLater(
        reports.get(principal, {'uid': 'bad/path'}),
        throwsA(isA<FirebaseReportsException>()),
      );
      expect(requests, isEmpty);
    },
  );
  test(
    'Firebase SOS actions use explicit UID actor without inventing integer mapping',
    () async {
      final result = await sos.transition(fixture.bearer, {
        'type': 'startSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'operation-1',
      });
      expect(result['handlingStatus'], 'processing');
      final actions = await sos.read(fixture.bearer, {
        'type': 'getSosEventActions',
        'sosEventId': 'event-1',
      });
      final action = (actions['actions'] as List).single as Map;
      expect(action['actorAdminId'], null);
      expect(action['actorFirebaseUid'], FirebaseAdminFixture.uid);
      expect(action['actorSource'], 'firebase');
      final replay = await sos.transition(fixture.bearer, {
        'type': 'startSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'operation-1',
      });
      expect(replay['replayed'], true);
      expect(store.commits, 1);
    },
  );
  test('SOS write permission is rechecked before commit', () async {
    fixture.grants = {'sos.read'};
    await expectLater(
      sos.transition(fixture.bearer, {
        'type': 'startSosEventProcessing',
        'sosEventId': 'event-1',
        'expectedVersion': 0,
        'clientRequestId': 'operation-1',
      }),
      throwsA(isA<FirebaseAdminException>()),
    );
    expect(store.commits, 0);
  });
  test(
    'dashboard counts unknown-GPS events but only marks valid active events',
    () async {
      final second = syntheticSos()..['sosEventId'] = 'event-2';
      (second['resident'] as Map)['location'] = {
        'latitude': 23.5,
        'longitude': 120.5,
        'accuracyMeters': null,
      };
      store.documents['sos_events/event-2'] = second;
      final data = await firestoreDashboardPage(auth, sos, fixture.bearer, {
        'type': 'getFirestoreDashboard',
      });
      expect(data['activeSosCount'], 2);
      expect(data['markers'], hasLength(1));
      expect(data['complete'], true);
      expect(data['countsScope'], 'page');
      expect(data['total'], null);
      expect(data['mergedHealthOrMesh'], false);
    },
  );
  test(
    'dashboard pagination never advertises a complete global total',
    () async {
      final second = syntheticSos()..['sosEventId'] = 'event-2';
      store.documents['sos_events/event-2'] = second;
      final data = await firestoreDashboardPage(auth, sos, fixture.bearer, {
        'type': 'getFirestoreDashboard',
        'limit': 1,
      });
      expect(data['complete'], false);
      expect(data['nextPageToken'], isNotNull);
      expect(data['activeSosCount'], 1);
    },
  );
  test(
    'dashboard requires dashboard and SOS grants; errors are not replaced with zero',
    () async {
      fixture.grants = {'sos.read'};
      await expectLater(
        firestoreDashboardPage(auth, sos, fixture.bearer, {}),
        throwsA(isA<FirebaseAdminException>()),
      );
      expect(store.readCalls, 0);
    },
  );
}
