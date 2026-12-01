import 'dart:async';
import 'dart:io';
import 'package:http/testing.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_admin_bootstrap.dart';
import 'support/firebase_admin_fixture.dart';

Matcher authError(int status, [String? code]) => isA<FirebaseAdminException>()
    .having((e) => e.statusCode, 'status', status)
    .having((e) => e.code, 'code', code ?? anything);
void main() {
  late FirebaseAdminFixture fixture;
  late FirebaseAdminAuth auth;
  setUp(() {
    fixture = FirebaseAdminFixture();
    auth = fixture.auth();
  });
  tearDown(() => auth.close());
  test(
    'production RS256 verified, account and server-owned role checked on each request',
    () async {
      final admin = await auth.authenticate(
        fixture.bearer,
        permission: 'sos.write',
      );
      expect(admin.uid, FirebaseAdminFixture.uid);
      fixture.roleEnabled = false;
      await expectLater(
        auth.authenticate(fixture.bearer),
        throwsA(authError(403)),
      );
    },
  );
  final now = FirebaseAdminFixture.now.millisecondsSinceEpoch ~/ 1000;
  for (final entry in <String, Map<String, Object?>>{
    'wrong audience': {'aud': 'other-project'},
    'wrong issuer': {'iss': 'other'},
    'expired': {'exp': now},
    'future issued': {'iat': now + 1},
    'future auth': {'auth_time': now + 1},
    'invalid UID': {'sub': 'bad/path'},
    'UID mismatch': {'user_id': 'other'},
    'wrong time type': {'exp': 'not-a-time'},
    'missing auth time': {'auth_time': null},
  }.entries) {
    test('reject ${entry.key} before account or role lookup', () async {
      await expectLater(
        auth.authenticate(
          'Bearer ${fixture.token(content: fixture.claims(entry.value))}',
        ),
        throwsA(authError(401)),
      );
      expect(fixture.requests, 1); // public signing keys only
    });
  }
  test(
    'bad signature and unsigned emulator JWT cannot enter live auth',
    () async {
      final token = fixture.token();
      final sections = token.split('.');
      sections[2] =
          '${sections[2][0] == 'A' ? 'B' : 'A'}${sections[2].substring(1)}';
      await expectLater(
        auth.authenticate('Bearer ${sections.join('.')}'),
        throwsA(authError(401)),
      );
      await expectLater(
        auth.authenticate('Bearer ${fixture.token(unsigned: true)}'),
        throwsA(authError(401)),
      );
    },
  );
  test(
    'emulator mode accepts unsigned JWT only and still requires account and admin role',
    () async {
      final emulator = fixture.auth(emulator: true);
      try {
        expect(
          (await emulator.authenticate(
            'Bearer ${fixture.token(unsigned: true)}',
          )).uid,
          FirebaseAdminFixture.uid,
        );
        await expectLater(
          emulator.authenticate(fixture.bearer),
          throwsA(authError(401)),
        );
        fixture.missingRole = true;
        await expectLater(
          emulator.authenticate('Bearer ${fixture.token(unsigned: true)}'),
          throwsA(authError(403)),
        );
      } finally {
        emulator.close();
      }
    },
  );
  test('missing bearer fails with no connections', () async {
    await expectLater(auth.authenticate(null), throwsA(authError(401)));
    expect(fixture.requests, 0);
  });
  test('disabled and revoked accounts fail closed', () async {
    fixture.disabled = true;
    await expectLater(
      auth.authenticate(fixture.bearer),
      throwsA(authError(401)),
    );
    fixture.disabled = false;
    fixture.validSince = now;
    await expectLater(
      auth.authenticate(fixture.bearer),
      throwsA(authError(401)),
    );
  });
  test(
    'ordinary resident role and missing permission cannot become administrator',
    () async {
      fixture.role = 'resident';
      await expectLater(
        auth.authenticate(fixture.bearer),
        throwsA(authError(403)),
      );
      fixture.role = 'admin';
      fixture.grants = {'health.read'};
      await expectLater(
        auth.authenticate(fixture.bearer, permission: 'sos.write'),
        throwsA(authError(403)),
      );
    },
  );
  test('role outage and unexpected grants are never permissive', () async {
    fixture.grants = {'superuser'};
    await expectLater(
      auth.authenticate(fixture.bearer),
      throwsA(authError(403)),
    );
    fixture.outage = true;
    await expectLater(
      auth.authenticate(fixture.bearer),
      throwsA(authError(503)),
    );
  });
  test(
    'login preserves outer contract but never returns upstream refresh token or password',
    () async {
      final result = await auth.login({
        'type': 'login',
        'username': 'synthetic@example.invalid',
        'password': 'synthetic-only',
      });
      expect(result['success'], true);
      expect(result['zoneId'], null);
      expect(result['authSource'], 'firebase');
      expect(result.containsKey('refreshToken'), false);
      expect(result.containsKey('password'), false);
    },
  );
  test('invalid firebase login never downgrades to SQLite', () async {
    await expectLater(
      auth.login({'type': 'login', 'idToken': 'invalid'}),
      throwsA(authError(401)),
    );
    expect(fixture.requests, 0);
  });
  test('SQLite mode performs no ADC or network setup', () async {
    var calls = 0;
    expect(
      await createFirebaseAdminAuth(
        {},
        readerFactory: () async {
          calls++;
          throw StateError('must not connect');
        },
      ),
      null,
    );
    expect(calls, 0);
  });
  test(
    'business reader rejects disabled Firebase before credential discovery',
    () async {
      await expectLater(
        createFirebaseBusinessReader({
          'ADMIN_AUTH_MODE': 'firebase',
          'FIREBASE_ADMIN_ENABLED': 'true',
          'FIREBASE_ENABLED': 'false',
        }),
        throwsA(isA<FirebaseAdminException>()),
      );
    },
  );
  test(
    'Auth timeout is explicit and does not reveal upstream errors',
    () async {
      final timed = FirebaseAdminAuth(
        project: FirebaseAdminFixture.project,
        database: '(default)',
        apiKey: 'synthetic',
        roles: FirestoreReadonlyReader(fixture.roleClient()),
        client: MockClient(
          (_) async => throw TimeoutException('SYNTHETIC_PRIVATE_ERROR'),
        ),
      );
      try {
        await expectLater(
          timed.authenticate(fixture.bearer),
          throwsA(authError(504, 'FIREBASE_AUTH_TIMEOUT')),
        );
      } finally {
        timed.close();
      }
    },
  );
  test(
    'new local launcher refuses default configuration without SQLite or network initialization',
    () async {
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          '--suppress-analytics',
          'run',
          'bin/firebase_business_emulator_server.dart',
        ],
        environment: {
          ...Platform.environment,
          'FIREBASE_BUSINESS_EMULATOR_SERVER': 'false',
        },
        workingDirectory: Directory.current.path,
      );
      expect(result.exitCode, 64);
      expect(
        result.stdout.toString(),
        isNot(contains('Initializing database')),
      );
      expect(
        result.stderr.toString(),
        contains('EMULATOR_CONFIGURATION_REQUIRED'),
      );
    },
  );
  test(
    'misconfigured environment and production/emulator mixing fail before ADC',
    () async {
      for (final env in [
        {'ADMIN_AUTH_MODE': 'firebase'},
        {'ADMIN_AUTH_MODE': 'invalid'},
        {'FIREBASE_ADMIN_ENABLED': 'true'},
        {
          'ADMIN_AUTH_MODE': 'firebase',
          'FIREBASE_ADMIN_ENABLED': 'true',
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'bitchat-android-disaster-app',
          'FIREBASE_ADMIN_PROJECT_ID': 'bitchat-android-disaster-app',
          'FIREBASE_ADMIN_ENV': 'emulator',
          'FIREBASE_AUTH_API_KEY': 'synthetic',
          'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
          'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
        },
      ]) {
        await expectLater(
          createFirebaseAdminAuth(env),
          throwsA(isA<FirebaseAdminException>()),
        );
      }
    },
  );
}
