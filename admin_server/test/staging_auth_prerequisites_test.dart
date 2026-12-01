import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_business_check.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'support/firebase_admin_fixture.dart';

void main() {
  for (final scenario in [
    'missing',
    'no_name',
    'blank',
    'long',
    'control',
    'permission_missing',
    'admin_disabled',
  ]) {
    test(
      'Writer refuses $scenario before any staging write (Mock Auth)',
      () async {
        final fixture = FirebaseAdminFixture();
        if (scenario == 'permission_missing') {
          fixture.grants.remove('inventory.write');
        }
        if (scenario == 'admin_disabled') fixture.disabled = true;
        final auth = fixture.auth();
        var writes = 0;
        final reader = MockClient((r) async {
          expect(r.method, 'GET');
          expect(r.url.queryParametersAll['mask.fieldPaths'], ['name']);
          if (scenario == 'missing') return http.Response('{}', 404);
          return http.Response(
            jsonEncode({
              'name': '${StagingConfig.db}/documents/users/synthetic-resident',
              'fields': {
                if (scenario != 'no_name')
                  'name': {
                    'stringValue': switch (scenario) {
                      'blank' => '  ',
                      'long' => 'x' * 121,
                      'control' => 'bad\nname',
                      _ => 'Synthetic resident',
                    },
                  },
              },
              'updateTime': '2026-01-01T00:00:00Z',
            }),
            200,
          );
        });
        final writer = MockClient((_) async {
          writes++;
          throw StateError('No writes allowed');
        });
        final manifest = StagingManifest.fresh();
        try {
          await expectLater(
            StagingBusinessCheck(
              manifest,
              reader,
              writer,
              auth,
              'Bearer ${fixture.token()}',
              'synthetic-resident',
            ).run(),
            throwsA(
              scenario == 'permission_missing' || scenario == 'admin_disabled'
                  ? isA<FirebaseAdminException>().having(
                      (e) => e.code,
                      'code',
                      scenario == 'permission_missing'
                          ? 'ADMIN_PERMISSION_DENIED'
                          : 'FIREBASE_ACCOUNT_DISABLED_OR_REVOKED',
                    )
                  : isA<StagingFailure>().having(
                      (e) => e.code,
                      'code',
                      scenario == 'missing'
                          ? 'STAGING_SYNTHETIC_PROFILE_REQUIRED'
                          : 'STAGING_SYNTHETIC_PROFILE_NAME_REQUIRED',
                    ),
            ),
          );
          expect(writes, 0);
          expect(manifest.state, 'planned');
          expect(manifest.created, isEmpty);
        } finally {
          reader.close();
          writer.close();
          auth.close();
        }
      },
    );
  }
}
