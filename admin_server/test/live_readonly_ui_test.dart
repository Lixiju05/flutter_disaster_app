import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/live_readonly_ui.dart';
import 'support/firebase_admin_fixture.dart';

void main() {
  final settings = {
    'FIREBASE_LIVE_READONLY_UI': 'true',
    'FIREBASE_PROJECT_ID': liveReadonlyProject,
    'FIREBASE_DATABASE_ID': '(default)',
    'FIREBASE_READ_ONLY': 'true',
    'FIRESTORE_WRITER_ENABLED': 'false',
    'SOS_WRITES_ENABLED': 'false',
    'SUPPLY_WRITES_ENABLED': 'false',
    'NOTIFICATIONS_ENABLED': 'false',
    'FIREBASE_AUTH_API_KEY': 'synthetic',
  };
  test(
    'fixed live project, database, explicit flags; no emulator or enabled writes',
    () {
      validateLiveReadonlyEnvironment(settings);
      for (final e in {
        'FIREBASE_PROJECT_ID': 'hucares-staging',
        'FIREBASE_DATABASE_ID': 'puli-demo',
        'FIREBASE_READ_ONLY': 'false',
        'FIRESTORE_WRITER_ENABLED': 'true',
        'SOS_WRITES_ENABLED': 'true',
        'SUPPLY_WRITES_ENABLED': 'true',
        'NOTIFICATIONS_ENABLED': 'true',
        'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
      }.entries) {
        expect(
          () => validateLiveReadonlyEnvironment({...settings, e.key: e.value}),
          throwsA(isA<FirebaseAdminException>()),
        );
      }
    },
  );
  test(
    'read allowlist rejects every business write and unsupported notification route',
    () {
      expect(liveReadonlyTypes.contains('getMeshSupplyPackets'), true);
      for (final type in [
        'startSosEventProcessing',
        'completeSosEventProcessing',
        'startHealthReportProcessing',
        'completeHealthReportProcessing',
        'issueInventory',
        'updateStock',
        'addInventory',
        'confirmSupplyPledgeReceipt',
        'startSupplyRequestProcessing',
        'completeSupplyRequestProcessing',
        'sendNotification',
        'allocate',
        'dispatch',
        'getNotificationRecipients',
        'getSosEvents',
      ]) {
        expect(liveReadonlyTypes.contains(type), false);
      }
    },
  );
  test(
    'existing admins document grants read only; valid token/account and role rechecked, missing role denied',
    () async {
      final f = FirebaseAdminFixture();
      var exists = true;
      var calls = 0;
      final auth = FirebaseAdminAuth(
        project: FirebaseAdminFixture.project,
        database: '(default)',
        apiKey: 'synthetic',
        client: f.authClient(),
        clock: () => FirebaseAdminFixture.now,
        readOnly: true,
        roleCollection: 'admins',
        roles: FirestoreReadonlyReader(
          MockClient((r) async {
            calls++;
            expect(r.method, 'GET');
            expect(
              r.url.path.endsWith('/admins/${FirebaseAdminFixture.uid}'),
              true,
            );
            return exists
                ? http.Response(
                    jsonEncode({
                      'name':
                          'projects/${FirebaseAdminFixture.project}/databases/(default)/documents/admins/${FirebaseAdminFixture.uid}',
                    }),
                    200,
                  )
                : http.Response('{}', 404);
          }),
        ),
      );
      addTearDown(auth.close);
      final principal = await auth.authenticate(
        f.bearer,
        permission: 'health.read',
      );
      expect(principal.permissions, everyElement(endsWith('.read')));
      await expectLater(
        auth.authenticate(f.bearer, permission: 'inventory.write'),
        throwsA(
          isA<FirebaseAdminException>().having(
            (e) => e.statusCode,
            'status',
            403,
          ),
        ),
      );
      exists = false;
      await expectLater(
        auth.authenticate(f.bearer),
        throwsA(
          isA<FirebaseAdminException>().having(
            (e) => e.statusCode,
            'status',
            403,
          ),
        ),
      );
      expect(calls, 3);
    },
  );
  test(
    'health SOS projection explicitly remains latest snapshot, no invented case identity or GPS',
    () {
      final r = LiveReadonlyUi.snapshot({
        'uid': 'synthetic',
        'eventId': 'health-uuid',
        'sos': true,
        'status': '未宣告',
        'latitude': null,
        'longitude': null,
      });
      expect(r.containsKey('sosEventId'), false);
      expect(r['sourceCollection'], 'health_reports');
      expect(r['reportDocumentId'], 'synthetic');
      expect((r['handling'] as Map)['status'], 'untracked');
      expect(((r['resident'] as Map)['location'] as Map)['latitude'], null);
    },
  );
}
