import 'production_notice_policy.dart';
import 'production_write_policy.dart';
import 'controlled_staging.dart';
import 'dart:io';

class DeploymentFailure implements Exception {
  final String code;
  const DeploymentFailure(this.code);
  @override
  String toString() => code;
}

enum DeploymentMode {
  filming,
  emulator,
  staging,
  productionReadonly,
  productionReadwrite,
}

/// No implicit project, credentials, database, interface or authentication mode.
class DeploymentConfig {
  final Map<String, String> environment;
  final DeploymentMode mode;
  final String project, database, credentialMode, roleCollection, apiKey;
  final int port;
  final bool container, sosWrites, healthWrites, supplyWrites;
  final Set<String> origins;
  late final ControlledStaging? controlled =
      environment['DEPLOYMENT_CONTROLLED_STAGING'] == 'true'
      ? ControlledStaging.load(environment)
      : null;
  late final ProductionWritePolicy? productionPolicy =
      environment['DEPLOYMENT_PRODUCTION_WRITER'] == 'true'
      ? ProductionWritePolicy.load(environment)
      : null;
  late final ProductionNoticePolicy? noticePolicy =
      environment['DEPLOYMENT_PRODUCTION_NOTICE_ENABLED'] == 'true'
      ? ProductionNoticePolicy.load(environment)
      : null;
  bool get local => mode == DeploymentMode.emulator;
  bool get production =>
      mode == DeploymentMode.productionReadonly ||
      mode == DeploymentMode.productionReadwrite;
  bool get writes => sosWrites || healthWrites || supplyWrites;
  InternetAddress get address =>
      container ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4;
  String get db => 'projects/$project/databases/$database';
  DeploymentConfig._(
    this.environment,
    this.mode,
    this.project,
    this.database,
    this.credentialMode,
    this.roleCollection,
    this.apiKey,
    this.port,
    this.container,
    this.sosWrites,
    this.healthWrites,
    this.supplyWrites,
    this.origins,
  );
  factory DeploymentConfig.load(Map<String, String> e) {
    Never reject(String code) => throw DeploymentFailure(code);
    String required(String k) {
      final s = e[k];
      if (s == null || s.isEmpty || s.trim() != s) {
        reject('DEPLOYMENT_REQUIRED_SETTING_$k');
      }
      return s;
    }

    bool flag(String k) {
      final s = e[k] ?? 'false';
      if (!{'true', 'false'}.contains(s)) reject('DEPLOYMENT_INVALID_FLAG');
      return s == 'true';
    }

    final mode = switch (required('DEPLOYMENT_MODE')) {
      'filming-demo' => DeploymentMode.filming,
      'local-emulator' => DeploymentMode.emulator,
      'staging' => DeploymentMode.staging,
      'production-readonly' => DeploymentMode.productionReadonly,
      'production-readwrite' => DeploymentMode.productionReadwrite,
      _ => reject('DEPLOYMENT_MODE_REJECTED'),
    };
    if (mode == DeploymentMode.filming) {
      reject('FILMING_USE_EXISTING_ISOLATED_ENTRYPOINT');
    }
    final local = mode == DeploymentMode.emulator;
    final production =
        mode == DeploymentMode.productionReadonly ||
        mode == DeploymentMode.productionReadwrite;
    final project = required('FIREBASE_PROJECT_ID'),
        database = required('FIREBASE_DATABASE_ID');
    if ((local &&
            !{'demo-hucares-sos', 'demo-hucares-deploy'}.contains(project)) ||
        (!local &&
            project !=
                (production
                    ? 'bitchat-android-disaster-app'
                    : 'hucares-staging')) ||
        database != '(default)') {
      reject('DEPLOYMENT_RESOURCE_SCOPE_REJECTED');
    }
    for (final k in [
      'FIRESTORE_PROJECT_ID',
      'FIREBASE_ADMIN_PROJECT_ID',
      'SOS_FIREBASE_PROJECT_ID',
    ]) {
      if (e.containsKey(k) && e[k] != project) {
        reject('DEPLOYMENT_RESOURCE_SCOPE_REJECTED');
      }
    }
    for (final k in ['FIRESTORE_DATABASE_ID', 'SOS_FIREBASE_DATABASE_ID']) {
      if (e.containsKey(k) && e[k] != database) {
        reject('DEPLOYMENT_RESOURCE_SCOPE_REJECTED');
      }
    }
    if (required('FIREBASE_ENABLED') != 'true' ||
        required('FIREBASE_READ_ONLY') != 'true' ||
        (e['ADMIN_AUTH_MODE'] ?? 'firebase') != 'firebase') {
      reject('DEPLOYMENT_AUTH_MODE_REJECTED');
    }
    for (final k in [
      'NOTIFICATIONS_ENABLED',
      'FIRESTORE_WRITER_ENABLED',
      'SOS_WRITES_ENABLED',
      'SUPPLY_WRITES_ENABLED',
      'ADMIN_NOTICE_PUBLISHING_ENABLED',
    ]) {
      if (flag(k)) reject('DEPLOYMENT_LEGACY_OR_NOTICE_WRITES_REJECTED');
    }
    if (e.containsKey('STAGING_UI_ACCEPTANCE_RUN') ||
        e.containsKey('STAGING_UI_WRITE_MANIFEST')) {
      reject('DEPLOYMENT_ACCEPTANCE_SCOPE_NOT_ALLOWED');
    }
    if (local) {
      if (required('FIREBASE_AUTH_EMULATOR_HOST') != '127.0.0.1:9098' ||
          required('FIRESTORE_EMULATOR_HOST') != '127.0.0.1:9099') {
        reject('DEPLOYMENT_EMULATOR_SCOPE_REJECTED');
      }
    } else if (e.containsKey('FIREBASE_AUTH_EMULATOR_HOST') ||
        e.containsKey('FIRESTORE_EMULATOR_HOST')) {
      reject('DEPLOYMENT_EMULATOR_FORBIDDEN');
    }
    final credential = required('DEPLOYMENT_CREDENTIAL_MODE');
    final container = flag('DEPLOYMENT_CONTAINER');
    if (container &&
        (local ||
            credential != 'metadata' ||
            e.containsKey('GOOGLE_APPLICATION_CREDENTIALS'))) {
      reject('DEPLOYMENT_CONTAINER_IDENTITY_REJECTED');
    }
    if (local
        ? credential != 'emulator'
        : !{'metadata', 'impersonated-adc'}.contains(credential)) {
      reject('DEPLOYMENT_CREDENTIAL_MODE_REJECTED');
    }
    if (credential == 'metadata' &&
        (!container ||
            e.containsKey('GCE_METADATA_HOST') ||
            e.containsKey('GOOGLE_APPLICATION_CREDENTIALS'))) {
      reject('DEPLOYMENT_METADATA_OVERRIDE_REJECTED');
    }
    if (credential == 'impersonated-adc' &&
        !(e['FIRESTORE_READER_ADC_FILE'] ?? '').startsWith('/') &&
        !RegExp(
          r'^[A-Za-z]:[\\/]',
        ).hasMatch(e['FIRESTORE_READER_ADC_FILE'] ?? '')) {
      reject('DEPLOYMENT_EXPLICIT_READER_ADC_REQUIRED');
    }
    if (!local) {
      final expectedReader = production
          ? 'hucares-firestore-reader@bitchat-android-disaster-app.iam.gserviceaccount.com'
          : 'hucares-test-reader@hucares-staging.iam.gserviceaccount.com';
      if (required('FIRESTORE_READER_SERVICE_ACCOUNT') != expectedReader) {
        reject('DEPLOYMENT_READER_IDENTITY_REJECTED');
      }
    }
    final role = required('FIREBASE_ADMIN_ROLE_COLLECTION');
    if (role != (production ? 'admins' : 'admin_roles')) {
      reject('DEPLOYMENT_ROLE_CONTRACT_REJECTED');
    }
    final port = int.tryParse(required('PORT'));
    if (port == null ||
        port < 1024 ||
        port > 65535 ||
        {8085, 8086, 8087, 8088, 8091, 8092, 8093, 9098, 9099}.contains(port)) {
      reject('DEPLOYMENT_PORT_REJECTED');
    }
    final origins = required('CORS_ALLOWED_ORIGINS').split(',').toSet();
    if (origins.length > 8 ||
        origins.any((s) => !validOrigin(s, local: !container))) {
      reject('DEPLOYMENT_CORS_ORIGIN_REJECTED');
    }
    final sos = flag('DEPLOYMENT_SOS_WRITES'),
        health = flag('DEPLOYMENT_HEALTH_WRITES'),
        supply = flag('DEPLOYMENT_SUPPLY_WRITES');
    // Preserve the unresolved production admins write-role and cancellation contracts.
    // No environment acknowledgment can silently approve those cross-team decisions.
    final controlled = flag('DEPLOYMENT_CONTROLLED_STAGING');
    if (controlled) {
      ControlledStaging.load(e);
      if (production ||
          !container ||
          credential != 'metadata' ||
          !flag('DEPLOYMENT_WRITER_ENABLED') ||
          required('FIRESTORE_WRITER_SERVICE_ACCOUNT') !=
              'hucares-test-writer@hucares-staging.iam.gserviceaccount.com') {
        reject('DEPLOYMENT_CONTROLLED_IDENTITY_REJECTED');
      }
    }
    if (flag('DEPLOYMENT_PRODUCTION_NOTICE_ENABLED')) {
      try {
        ProductionNoticePolicy.load(e);
      } on FormatException {
        reject('DEPLOYMENT_NOTICE_POLICY_REJECTED');
      }
    }
    final approvedProduction = flag('DEPLOYMENT_PRODUCTION_WRITER');
    if (approvedProduction) {
      if (!production || !container || credential != 'metadata' || controlled) {
        reject('DEPLOYMENT_PRODUCTION_POLICY_REJECTED');
      }
      try {
        ProductionWritePolicy.load(e);
      } on ProductionWriteRejected {
        reject('DEPLOYMENT_PRODUCTION_POLICY_REJECTED');
      }
    }
    if (!local &&
        !controlled &&
        !approvedProduction &&
        (flag('DEPLOYMENT_WRITER_ENABLED') ||
            sos ||
            health ||
            supply ||
            mode == DeploymentMode.productionReadwrite)) {
      reject('DEPLOYMENT_CLOUD_WRITES_REQUIRE_REVIEW');
    }
    return DeploymentConfig._(
      Map.unmodifiable(e),
      mode,
      project,
      database,
      credential,
      role,
      required('FIREBASE_AUTH_API_KEY'),
      port,
      container,
      sos,
      health,
      supply,
      Set.unmodifiable(origins),
    );
  }
  static bool validOrigin(String s, {required bool local}) {
    final u = Uri.tryParse(s);
    if (u == null ||
        u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        u.path.isNotEmpty ||
        s != u.origin) {
      return false;
    }
    if (u.scheme == 'https') {
      return u.host.contains('.') &&
          !{'localhost', '127.0.0.1', '0.0.0.0', '[::1]'}.contains(u.host) &&
          !RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(u.host);
    }
    return local && u.scheme == 'http' && u.host == '127.0.0.1' && u.hasPort;
  }

  Map<String, String> get readerEnvironment => {
    ...environment,
    'ADMIN_AUTH_MODE': 'firebase',
    'FIREBASE_ENABLED': 'true',
    'FIREBASE_USERS_ENABLED': 'true',
    'FIREBASE_USERS_SCOPE': 'project',
    'FIREBASE_REPORTS_ENABLED': 'true',
    'FIREBASE_REPORTS_SCOPE': 'project',
    'NOTIFICATIONS_ENABLED': 'false',
    'MESH_REPORTS_ENABLED': 'true',
  };
}
