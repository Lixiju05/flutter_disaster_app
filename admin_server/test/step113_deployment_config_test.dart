import 'package:test/test.dart';
import 'package:admin_server/deployment/deployment_config.dart';

Map<String, String> deployEnv() => {
  'DEPLOYMENT_MODE': 'local-emulator',
  'DEPLOYMENT_CREDENTIAL_MODE': 'emulator',
  'FIREBASE_PROJECT_ID': 'demo-hucares-deploy',
  'FIREBASE_DATABASE_ID': '(default)',
  'FIREBASE_ENABLED': 'true',
  'FIREBASE_READ_ONLY': 'true',
  'FIREBASE_AUTH_API_KEY': 'synthetic-local-only',
  'FIREBASE_ADMIN_ROLE_COLLECTION': 'admin_roles',
  'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
  'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
  'CORS_ALLOWED_ORIGINS': 'http://127.0.0.1:8094',
  'PORT': '8089',
};
Map<String, String> cloudEnv() => {
  ...deployEnv()
    ..remove('FIREBASE_AUTH_EMULATOR_HOST')
    ..remove('FIRESTORE_EMULATOR_HOST'),
  'DEPLOYMENT_MODE': 'production-readonly',
  'DEPLOYMENT_CREDENTIAL_MODE': 'metadata',
  'DEPLOYMENT_CONTAINER': 'true',
  'FIREBASE_PROJECT_ID': 'bitchat-android-disaster-app',
  'FIREBASE_ADMIN_ROLE_COLLECTION': 'admins',
  'CORS_ALLOWED_ORIGINS': 'https://admin.example.invalid',
  'PORT': '8080',
  'FIRESTORE_READER_SERVICE_ACCOUNT':
      'hucares-firestore-reader@bitchat-android-disaster-app.iam.gserviceaccount.com',
  'FIRESTORE_RUNTIME_SERVICE_ACCOUNT':
      'hucares-admin-runtime@bitchat-android-disaster-app.iam.gserviceaccount.com',
};
void main() {
  test('local loopback and explicit independent write capabilities', () {
    final c = DeploymentConfig.load(deployEnv());
    expect(c.address.isLoopback, true);
    expect(c.writes, false);
    expect(c.port, 8089);
    expect(
      DeploymentConfig.load({
        ...deployEnv(),
        'DEPLOYMENT_HEALTH_WRITES': 'true',
      }).healthWrites,
      true,
    );
  });
  test('container uses PORT on all IPv4 without SQLite or local ADC', () {
    final c = DeploymentConfig.load(cloudEnv());
    expect(c.address.address, '0.0.0.0');
    expect(c.database, '(default)');
    expect(c.writes, false);
    expect(c.roleCollection, 'admins');
  });
  test('missing every mandatory setting fails closed', () {
    for (final k in [
      'DEPLOYMENT_MODE',
      'FIREBASE_ENABLED',
      'DEPLOYMENT_CREDENTIAL_MODE',
      'FIREBASE_PROJECT_ID',
      'FIREBASE_DATABASE_ID',
      'FIREBASE_READ_ONLY',
      'FIREBASE_AUTH_API_KEY',
      'FIREBASE_ADMIN_ROLE_COLLECTION',
      'PORT',
      'CORS_ALLOWED_ORIGINS',
    ]) {
      final e = deployEnv()..remove(k);
      expect(
        () => DeploymentConfig.load(e),
        throwsA(isA<DeploymentFailure>()),
        reason: k,
      );
    }
  });
  test('cross-project and database aliases are not silently fixed', () {
    for (final e in [
      {...cloudEnv(), 'FIREBASE_PROJECT_ID': 'hucares-staging'},
      {...deployEnv(), 'FIREBASE_DATABASE_ID': 'puli-demo'},
      {...deployEnv(), 'FIRESTORE_PROJECT_ID': 'bitchat-android-disaster-app'},
    ]) {
      expect(() => DeploymentConfig.load(e), throwsA(isA<DeploymentFailure>()));
    }
  });
  test(
    'production cannot accept emulator, keys, metadata override or legacy auth',
    () {
      for (final change in [
        {'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098'},
        {'GOOGLE_APPLICATION_CREDENTIALS': '/private/adc.json'},
        {'GCE_METADATA_HOST': 'attacker.invalid'},
        {'ADMIN_AUTH_MODE': 'sqlite'},
        {'DEPLOYMENT_CREDENTIAL_MODE': 'impersonated-adc'},
      ]) {
        expect(
          () => DeploymentConfig.load({...cloudEnv(), ...change}),
          throwsA(isA<DeploymentFailure>()),
        );
      }
    },
  );
  test(
    'no environment flag can approve unresolved formal writes or Notice',
    () {
      for (final change in [
        {'DEPLOYMENT_MODE': 'production-readwrite'},
        {'DEPLOYMENT_SOS_WRITES': 'true'},
        {'DEPLOYMENT_HEALTH_WRITES': 'true'},
        {'DEPLOYMENT_SUPPLY_WRITES': 'true'},
        {'ADMIN_NOTICE_PUBLISHING_ENABLED': 'true'},
        {'FIREBASE_READ_ONLY': 'false'},
      ]) {
        expect(
          () => DeploymentConfig.load({...cloudEnv(), ...change}),
          throwsA(isA<DeploymentFailure>()),
        );
      }
    },
  );
  test('filming, acceptance tooling and protected service ports refused', () {
    for (final change in [
      {'DEPLOYMENT_MODE': 'filming-demo'},
      {'STAGING_UI_ACCEPTANCE_RUN': 'other'},
      {'PORT': '8085'},
      {'PORT': '8086'},
      {'PORT': '8093'},
      {'PORT': '0'},
    ]) {
      expect(
        () => DeploymentConfig.load({...deployEnv(), ...change}),
        throwsA(isA<DeploymentFailure>()),
      );
    }
  });
  test(
    'CORS canonical origins only, no wildcard, userinfo, path or untrusted HTTP',
    () {
      for (final s in [
        '*',
        'null',
        'https://user@site.invalid',
        'https://site.invalid/path',
        'https://site.invalid/',
        'https://127.0.0.1',
        'http://site.invalid',
        'http://localhost:8094',
      ]) {
        expect(
          () => DeploymentConfig.load({
            ...deployEnv(),
            'CORS_ALLOWED_ORIGINS': s,
          }),
          throwsA(isA<DeploymentFailure>()),
          reason: s,
        );
      }
    },
  );
}
