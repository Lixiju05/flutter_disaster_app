import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../../core/models/firebase_user.dart';
import 'staging_acceptance.dart';

/// Local inspection only. Never instantiates an HTTP/ADC client or logs values.
class StagingReadinessFailure extends StagingFailure {
  final List<Map<String, String>> issues;
  const StagingReadinessFailure(this.issues)
    : super('STAGING_SETTINGS_INCOMPLETE');
}

String stagingReadToken(StagingConfig config, String key, String uid) =>
    stagingReadTokenFile(config.env[key], uid);

String stagingReadTokenFile(String? path, String uid) {
  try {
    if (path == null || !p.isAbsolute(path) || !FirebaseUser.validUid(uid)) {
      throw const FormatException();
    }
    final file = File(path);
    if (file.lengthSync() > 16384) throw const FormatException();
    final token = file.readAsStringSync().trim(), parts = token.split('.');
    if (parts.length != 3 || parts[2].isEmpty) throw const FormatException();
    final header = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
    );
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (header['alg'] != 'RS256' ||
        claims['aud'] != StagingConfig.project ||
        claims['iss'] !=
            'https://securetoken.google.com/${StagingConfig.project}' ||
        claims['sub'] != uid ||
        claims['exp'] is! int ||
        claims['exp'] <= now + 60 ||
        claims['iat'] is! int ||
        claims['iat'] > now + 60 ||
        claims['exp'] <= claims['iat']) {
      throw const FormatException();
    }
    return token; // Only an envelope check; server verifies signature/account.
  } catch (_) {
    throw const StagingFailure('STAGING_AUTH_TOKEN_REJECTED');
  }
}

class StagingReadiness {
  static const commands = {
    'all',
    'readonly',
    'plan',
    'probe',
    'reader-denial',
    'writer-test',
    'rules-test',
    'cleanup',
  };
  static List<Map<String, String>> inspect(
    Map<String, String> env, {
    required String command,
    String? manifestPath,
    String? preflightPath,
  }) {
    final issues = <Map<String, String>>[];
    void add(String setting, String code) {
      final entry = {'setting': setting, 'code': code};
      if (!issues.any((e) => e['setting'] == setting && e['code'] == code)) {
        issues.add(entry);
      }
    }

    if (!commands.contains(command)) {
      add('command', 'STAGING_COMMAND_REQUIRED');
      return issues;
    }
    void exact(String key, String expected, {bool required = true}) {
      if ((required || env.containsKey(key)) && env[key] != expected) {
        add(key, 'STAGING_CONFIGURATION_REJECTED');
      }
    }

    exact('STAGING_APPROVED_PROJECT', StagingConfig.project);
    exact('STAGING_DATABASE_ID', StagingConfig.database);
    exact('STAGING_READER_SERVICE_ACCOUNT', StagingConfig.reader);
    exact('STAGING_WRITER_SERVICE_ACCOUNT', StagingConfig.writer);
    for (final key in [
      'FIREBASE_PROJECT_ID',
      'FIRESTORE_PROJECT_ID',
      'FIREBASE_ADMIN_PROJECT_ID',
      'SOS_FIREBASE_PROJECT_ID',
    ]) {
      exact(key, StagingConfig.project, required: false);
    }
    for (final key in [
      'FIREBASE_DATABASE_ID',
      'FIRESTORE_DATABASE_ID',
      'SOS_FIREBASE_DATABASE_ID',
    ]) {
      exact(key, StagingConfig.database, required: false);
    }
    exact(
      'FIRESTORE_READER_SERVICE_ACCOUNT',
      StagingConfig.reader,
      required: false,
    );
    exact(
      'FIRESTORE_WRITER_SERVICE_ACCOUNT',
      StagingConfig.writer,
      required: false,
    );
    for (final key in [
      'FIRESTORE_WRITER_ENABLED',
      'SOS_WRITES_ENABLED',
      'SUPPLY_WRITES_ENABLED',
      'NOTIFICATIONS_ENABLED',
    ]) {
      exact(key, 'false', required: false);
    }
    exact('FIREBASE_READ_ONLY', 'true', required: false);
    for (final key in [
      'FIRESTORE_EMULATOR_HOST',
      'FIREBASE_AUTH_EMULATOR_HOST',
    ]) {
      if (env.containsKey(key)) add(key, 'STAGING_CONFIGURATION_REJECTED');
    }
    for (final entry in {
      'STAGING_READER_ADC': StagingConfig.reader,
      'STAGING_WRITER_ADC': StagingConfig.writer,
    }.entries) {
      try {
        // Validate each independently to report both failures in one invocation.
        final path = env[entry.key];
        if (path == null || !p.isAbsolute(path) || !File(path).existsSync()) {
          throw const StagingFailure('STAGING_ADC_PATH_REQUIRED');
        }
        final raw =
            jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
        StagingConfig.validateCredential(raw, entry.value);
      } on StagingFailure catch (e) {
        add(entry.key, e.code);
      } catch (_) {
        add(entry.key, 'STAGING_ADC_UNREADABLE');
      }
    }
    StagingConfig? config;
    try {
      config = StagingConfig.load(env);
    } on StagingFailure catch (e) {
      add('ADC_AND_SCOPE', e.code);
    }
    StagingManifest? manifest;
    if (manifestPath == null ||
        !p.isAbsolute(manifestPath) ||
        !manifestPath.endsWith('.json')) {
      add('--manifest', 'STAGING_MANIFEST_PATH_REQUIRED');
    } else if (command == 'plan') {
      if (File(manifestPath).existsSync()) {
        add('--manifest', 'STAGING_MANIFEST_ALREADY_EXISTS');
      }
      if (!Directory(p.dirname(manifestPath)).existsSync()) {
        add('--manifest', 'STAGING_MANIFEST_PARENT_REQUIRED');
      }
    } else {
      try {
        manifest = StagingManifest.fromJson(
          jsonDecode(File(manifestPath).readAsStringSync()) as Map,
        );
      } catch (_) {
        add('--manifest', 'STAGING_MANIFEST_REJECTED');
      }
    }
    if (command != 'plan' && command != 'readonly') {
      try {
        if (preflightPath == null || !p.isAbsolute(preflightPath)) {
          throw const FormatException();
        }
        if (config == null) throw const FormatException();
        config.preflight(preflightPath);
      } catch (_) {
        add('--preflight', 'STAGING_PREFLIGHT_REQUIRED');
      }
    }
    final authNeeded = {'all', 'writer-test', 'rules-test'}.contains(command);
    if (authNeeded) {
      if ((env['STAGING_AUTH_API_KEY'] ?? '').trim().isEmpty) {
        add('STAGING_AUTH_API_KEY', 'STAGING_REQUIRED_SETTING_MISSING');
      }
      for (final role in ['ADMIN', 'RESIDENT']) {
        final key = 'STAGING_${role}_UID', uid = env['STAGING_${role}_UID'];
        if (uid == null || !FirebaseUser.validUid(uid)) {
          add(key, 'STAGING_AUTH_IDENTITIES_REJECTED');
        }
      }
      if (env['STAGING_ADMIN_UID'] != null &&
          env['STAGING_ADMIN_UID'] == env['STAGING_RESIDENT_UID']) {
        add('STAGING_RESIDENT_UID', 'STAGING_AUTH_IDENTITIES_REJECTED');
      }
      for (final role
          in command == 'writer-test'
              ? ['ADMIN']
              : command == 'rules-test'
              ? ['RESIDENT']
              : ['ADMIN', 'RESIDENT']) {
        final key = 'STAGING_${role}_TOKEN_FILE';
        try {
          stagingReadTokenFile(env[key], env['STAGING_${role}_UID'] ?? '');
        } catch (_) {
          add(key, 'STAGING_AUTH_TOKEN_REJECTED');
        }
      }
    }
    if (command == 'writer-test' &&
        manifest != null &&
        (manifest.state != 'planned' || manifest.created.isNotEmpty)) {
      add('--manifest', 'STAGING_RUN_ALREADY_STARTED');
    }
    if (command == 'rules-test' && manifest?.state != 'passed') {
      add('--manifest', 'STAGING_WRITER_RUN_REQUIRED');
    }
    if (command == 'cleanup') {
      try {
        final report =
            jsonDecode(File(preflightPath!).readAsStringSync()) as Map;
        if (report['cleanupDeleteAllowed'] != true) {
          throw const FormatException();
        }
      } catch (_) {
        add('--preflight', 'STAGING_CLEANUP_DELETE_PERMISSION_REQUIRED');
      }
    }
    return issues;
  }
}
