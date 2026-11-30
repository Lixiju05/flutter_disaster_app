import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_ui.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'support/firebase_admin_fixture.dart';

void main() {
  test(
    'bounded intake consumes oversized stream and preserves error response path',
    () async {
      var consumed = false;
      Stream<List<int>> chunks() async* {
        yield List.filled(65537, 120);
        consumed = true;
        yield [0];
      }

      await expectLater(readStagingInput(chunks()), throwsFormatException);
      expect(consumed, true);
      expect(
        (await readStagingInput(
          Stream.value(utf8.encode('{"type":"getServiceStatus"}')),
        ))['type'],
        'getServiceStatus',
      );
      await expectLater(
        readStagingInput(Stream.value(utf8.encode('[]'))),
        throwsFormatException,
      );
    },
  );

  Map<String, String> env() => {
    'STAGING_UI_ENABLED': 'true',
    'STAGING_APPROVED_PROJECT': 'hucares-staging',
    'STAGING_DATABASE_ID': '(default)',
    'STAGING_AUTH_API_KEY': 'public-synthetic-key',
  };
  test('writes default off; global read-only unchanged', () {
    expect(StagingUiConfig(env()).writes, false);
    expect(StagingUiConfig(env()).loadWriteManifest(), null);
  });
  for (final entry in <String, String>{
    'STAGING_APPROVED_PROJECT': 'bitchat-android-disaster-app',
    'STAGING_DATABASE_ID': 'other',
    'FIREBASE_PROJECT_ID': 'unknown-project',
    'FIRESTORE_DATABASE_ID': 'other',
    'FIREBASE_READ_ONLY': 'false',
    'SOS_WRITES_ENABLED': 'true',
    'SUPPLY_WRITES_ENABLED': 'true',
    'FIRESTORE_WRITER_ENABLED': 'true',
    'NOTIFICATIONS_ENABLED': 'true',
    'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
    'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
    'STAGING_UI_ALLOW_WRITES': 'yes',
  }.entries) {
    test('reject ${entry.key} before ADC/network', () {
      expect(
        () => StagingUiConfig({...env(), entry.key: entry.value}),
        throwsA(isA<StagingFailure>()),
      );
    });
  }
  test('cannot enable writes without exact manifest', () {
    expect(
      () => StagingUiConfig({...env(), 'STAGING_UI_ALLOW_WRITES': 'true'}),
      throwsA(isA<StagingFailure>()),
    );
  });
  test('missing key rejected', () {
    final e = env()..remove('STAGING_AUTH_API_KEY');
    expect(() => StagingUiConfig(e), throwsA(isA<StagingFailure>()));
  });
  test(
    'writer rejects out-of-manifest and admin-notice paths before send',
    () async {
      var calls = 0;
      final c = StagingTransport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
        StagingManifest.fresh(),
      );
      for (final path in [
        'admin_notices/synthetic',
        'supply_items/other',
        'admins/any',
      ]) {
        await expectLater(
          c.post(
            stagingUri('/documents:commit'),
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name': '${StagingConfig.db}/documents/$path',
                    'fields': {},
                  },
                },
              ],
            }),
          ),
          throwsA(isA<StagingFailure>()),
        );
      }
      expect(calls, 0);
      c.close();
    },
  );
  group('staging Auth proxy', () {
    late FirebaseAdminFixture f;
    late FirebaseAdminAuth auth;
    late String token;
    setUp(() {
      f = FirebaseAdminFixture();
      token = f.token(
        content: f.claims({
          'aud': 'hucares-staging',
          'iss': 'https://securetoken.google.com/hucares-staging',
        }),
      );
      auth = FirebaseAdminAuth(
        project: 'hucares-staging',
        database: '(default)',
        apiKey: 'public-synthetic-key',
        client: f.authClient(),
        clock: () => FirebaseAdminFixture.now,
        roles: FirestoreReadonlyReader(
          MockClient(
            (r) async => http.Response(
              jsonEncode({
                'name':
                    '${StagingConfig.db}/documents/admin_roles/${FirebaseAdminFixture.uid}',
                'fields': {
                  'schemaVersion': {'integerValue': '1'},
                  'role': {'stringValue': 'admin'},
                  'enabled': {'booleanValue': f.roleEnabled},
                },
              }),
              200,
            ),
          ),
        ),
      );
    });
    tearDown(() => auth.close());
    test(
      'password and refresh verify RS256/account/role; return only approved fields',
      () async {
        final c = MockClient((r) async {
          expect(r.url.scheme, 'https');
          expect(r.followRedirects, false);
          final refresh = r.url.host == 'securetoken.googleapis.com';
          return http.Response(
            jsonEncode(
              refresh
                  ? {
                      'id_token': token,
                      'refresh_token': 'synthetic-refresh',
                      'user_id': FirebaseAdminFixture.uid,
                      'expires_in': '3600',
                    }
                  : {
                      'idToken': token,
                      'refreshToken': 'synthetic-refresh',
                      'localId': FirebaseAdminFixture.uid,
                      'expiresIn': '3600',
                      'unapproved': 'drop',
                    },
            ),
            200,
          );
        });
        final g = StagingAuthGateway(auth, c);
        final data = await g.execute({
          'type': 'stagingAuth',
          'operation': 'signInWithPassword',
          'data': {
            'email': 'synthetic@example.invalid',
            'password': 'synthetic-unit-input',
            'returnSecureToken': true,
          },
        });
        expect(data['localId'], FirebaseAdminFixture.uid);
        expect(data.containsKey('unapproved'), false);
        expect(
          (await g.execute({
            'type': 'stagingAuth',
            'operation': 'refresh',
            'data': {
              'grant_type': 'refresh_token',
              'refresh_token': 'synthetic-refresh',
            },
          }))['user_id'],
          FirebaseAdminFixture.uid,
        );
        c.close();
      },
    );
    for (final scenario in [
      'resident',
      'disabled',
      'wrong-project',
      'expired',
    ]) {
      test('$scenario rejected, no SQLite fallback', () async {
        if (scenario == 'resident') f.roleEnabled = false;
        if (scenario == 'disabled') f.disabled = true;
        if (scenario == 'wrong-project') token = f.token();
        if (scenario == 'expired')
          token = f.token(
            content: f.claims({
              'aud': 'hucares-staging',
              'iss': 'https://securetoken.google.com/hucares-staging',
              'exp': 0,
            }),
          );
        final c = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'idToken': token,
              'refreshToken': 'synthetic-refresh',
              'localId': FirebaseAdminFixture.uid,
            }),
            200,
          ),
        );
        await expectLater(
          StagingAuthGateway(auth, c).execute({
            'type': 'stagingAuth',
            'operation': 'signInWithPassword',
            'data': {
              'email': 'synthetic@example.invalid',
              'password': 'unit-input',
              'returnSecureToken': true,
            },
          }),
          throwsA(isA<FirebaseAdminException>()),
        );
        c.close();
      });
    }
    test('reject extra auth fields without network', () async {
      var calls = 0;
      final c = MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      });
      await expectLater(
        StagingAuthGateway(auth, c).execute({
          'type': 'stagingAuth',
          'operation': 'signInWithPassword',
          'data': {'project': 'unknown'},
        }),
        throwsA(isA<FirebaseAdminException>()),
      );
      expect(calls, 0);
      c.close();
    });
  });
}
