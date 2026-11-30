import 'dart:convert';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/deployment/production_write_policy.dart';
import 'production_write_policy_test.dart' as policy;
import 'support/firebase_admin_fixture.dart';

void main() {
  late FirebaseAdminFixture fixture;
  late FirebaseAdminAuth auth;
  var missing = false;
  var time = policy.now;
  String bearer({bool foreign = false}) =>
      'Bearer ${fixture.token(content: {...fixture.claims(), 'aud': foreign ? 'other-project' : ProductionWritePolicy.project, 'iss': 'https://securetoken.google.com/${ProductionWritePolicy.project}', 'iat': policy.now.millisecondsSinceEpoch ~/ 1000 - 10, 'auth_time': policy.now.millisecondsSinceEpoch ~/ 1000 - 10, 'exp': policy.now.millisecondsSinceEpoch ~/ 1000 + 3600})}';
  setUp(() {
    fixture = FirebaseAdminFixture();
    missing = false;
    time = policy.now;
    auth = FirebaseAdminAuth(
      project: ProductionWritePolicy.project,
      database: '(default)',
      apiKey: 'synthetic-mocked-only',
      client: fixture.authClient(),
      roles: FirestoreReadonlyReader(
        MockClient(
          (r) async => http.Response(
            jsonEncode(
              missing
                  ? {}
                  : {
                      'name':
                          '${ProductionWritePolicy.root}/admins/${FirebaseAdminFixture.uid}',
                      'fields': {},
                    },
            ),
            missing ? 404 : 200,
          ),
        ),
      ),
      roleCollection: 'admins',
      readOnly: false,
      clock: () => time,
      productionWritePolicy: ProductionWritePolicy.load(
        policy.config(),
        clock: () => time,
      ),
    );
  });
  tearDown(() => auth.close());
  test(
    'approved production admin may handle business but not publish notices',
    () async {
      final principal = await auth.authenticate(
        bearer(),
        permission: 'sos.write',
      );
      expect(principal.uid, FirebaseAdminFixture.uid);
      expect(principal.permissions, contains('inventory.write'));
      expect(principal.permissions, isNot(contains('notifications.send')));
      expect(principal.permissions, isNot(contains('notifications.broadcast')));
    },
  );
  test('resident without admins document is refused', () async {
    missing = true;
    await expectLater(
      auth.authenticate(bearer()),
      throwsA(isA<FirebaseAdminException>()),
    );
  });
  test('disabled account and foreign project remain refused', () async {
    fixture.disabled = true;
    await expectLater(
      auth.authenticate(bearer()),
      throwsA(isA<FirebaseAdminException>()),
    );
    fixture.disabled = false;
    await expectLater(
      auth.authenticate(bearer(foreign: true)),
      throwsA(isA<FirebaseAdminException>()),
    );
  });
  test(
    'expired business approval is rechecked after signed account validation',
    () async {
      time = policy.now.add(const Duration(minutes: 61));
      // Use a fresh valid signed token so the approval, rather than JWT expiry, rejects.
      final fresh = fixture.token(
        content: {
          ...fixture.claims(),
          'aud': ProductionWritePolicy.project,
          'iss':
              'https://securetoken.google.com/${ProductionWritePolicy.project}',
          'iat': time.millisecondsSinceEpoch ~/ 1000 - 10,
          'auth_time': time.millisecondsSinceEpoch ~/ 1000 - 10,
          'exp': time.millisecondsSinceEpoch ~/ 1000 + 3600,
        },
      );
      expect(
        (await auth.authenticate(
          'Bearer $fresh',
          permission: 'health.read',
        )).uid,
        FirebaseAdminFixture.uid,
      );
      await expectLater(
        auth.authenticate('Bearer $fresh', permission: 'sos.write'),
        throwsA(isA<ProductionWriteRejected>()),
      );
    },
  );
}
