import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_readiness.dart';
import 'staging_acceptance_test.dart' show stagingAdc, stagingEnvironment;

void main() {
  late Directory dir;
  late Map<String, String> env;
  late String manifest, preflight;
  late StagingManifest run;
  late Map<String, Object?> report;
  String jwt(
    String uid, {
    int seconds = 3600,
    String project = 'hucares-staging',
  }) {
    String part(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return '${part({'alg': 'RS256', 'kid': 'synthetic'})}.${part({'aud': project, 'iss': 'https://securetoken.google.com/$project', 'sub': uid, 'iat': now - 1, 'exp': now + seconds})}.synthetic-signature';
  }

  List<Map<String, String>> inspect([String command = 'all']) =>
      StagingReadiness.inspect(
        env,
        command: command,
        manifestPath: manifest,
        preflightPath: preflight,
      );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hucares_readiness_');
    env = {
      ...stagingEnvironment(),
      'STAGING_READER_ADC': '${dir.path}/reader.json',
      'STAGING_WRITER_ADC': '${dir.path}/writer.json',
      'STAGING_AUTH_API_KEY': 'synthetic-key',
      'STAGING_ADMIN_UID': 'synthetic-admin',
      'STAGING_RESIDENT_UID': 'synthetic-resident',
      'STAGING_ADMIN_TOKEN_FILE': '${dir.path}/admin.token',
      'STAGING_RESIDENT_TOKEN_FILE': '${dir.path}/resident.token',
    };
    File(
      env['STAGING_READER_ADC']!,
    ).writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.reader)));
    File(
      env['STAGING_WRITER_ADC']!,
    ).writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.writer)));
    File(
      env['STAGING_ADMIN_TOKEN_FILE']!,
    ).writeAsStringSync(jwt(env['STAGING_ADMIN_UID']!));
    File(
      env['STAGING_RESIDENT_TOKEN_FILE']!,
    ).writeAsStringSync(jwt(env['STAGING_RESIDENT_UID']!));
    manifest = '${dir.path}/manifest.json';
    preflight = '${dir.path}/preflight.json';
    run = StagingManifest.fresh()..save(manifest);
    report = {
      'project': StagingConfig.project,
      'database': StagingConfig.database,
      'reader': StagingConfig.reader,
      'writer': StagingConfig.writer,
      'checkedAt': DateTime.now().toUtc().toIso8601String(),
      'iamChecked': true,
      'apisChecked': true,
      'indexesChecked': true,
      'authEmailPasswordEnabled': true,
      'authApiKeyProjectVerified': true,
      'authApiKeySha256': sha256
          .convert(utf8.encode('synthetic-key'))
          .toString(),
      'cleanupDeleteAllowed': false,
    };
    File(preflight).writeAsStringSync(jsonEncode(report));
  });
  tearDown(() async => dir.delete(recursive: true));
  test(
    'all local requirements pass without HTTP clients or a cloud success claim',
    () {
      expect(inspect(), isEmpty);
      expect(inspect('writer-test'), isEmpty);
      expect(inspect('probe'), isEmpty);
      expect(inspect('reader-denial'), isEmpty);
    },
  );
  test('all missing Auth settings are listed together and no values leak', () {
    env.removeWhere(
      (key, _) =>
          key.startsWith('STAGING_AUTH_') ||
          key.contains('_UID') ||
          key.contains('_TOKEN_'),
    );
    final result = inspect();
    expect(
      result.map((e) => e['setting']),
      containsAll([
        'STAGING_AUTH_API_KEY',
        'STAGING_ADMIN_UID',
        'STAGING_RESIDENT_UID',
        'STAGING_ADMIN_TOKEN_FILE',
        'STAGING_RESIDENT_TOKEN_FILE',
      ]),
    );
    expect(jsonEncode(result), isNot(contains('synthetic-signature')));
  });
  test('Writer needs only admin Token; Rules needs only resident Token', () {
    env.remove('STAGING_RESIDENT_TOKEN_FILE');
    expect(inspect('writer-test'), isEmpty);
    expect(
      inspect().map((e) => e['setting']),
      contains('STAGING_RESIDENT_TOKEN_FILE'),
    );
    run.state = 'passed';
    run.save(manifest);
    expect(
      inspect('rules-test').map((e) => e['setting']),
      contains('STAGING_RESIDENT_TOKEN_FILE'),
    );
    env['STAGING_RESIDENT_TOKEN_FILE'] = '${dir.path}/resident.token';
    env.remove('STAGING_ADMIN_TOKEN_FILE');
    expect(inspect('rules-test'), isEmpty);
    expect(
      inspect().map((e) => e['setting']),
      contains('STAGING_ADMIN_TOKEN_FILE'),
    );
  });
  for (final key in ['FIREBASE_PROJECT_ID', 'STAGING_APPROVED_PROJECT']) {
    test('production project in $key rejected before network', () {
      env[key] = 'bitchat-android-disaster-app';
      expect(inspect().any((e) => e['setting'] == key), true);
    });
  }
  test('wrong database and both ADC roles are reported independently', () {
    env['STAGING_DATABASE_ID'] = 'other';
    File(
      env['STAGING_READER_ADC']!,
    ).writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.writer)));
    File(
      env['STAGING_WRITER_ADC']!,
    ).writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.reader)));
    expect(
      inspect().map((e) => e['setting']),
      containsAll([
        'STAGING_DATABASE_ID',
        'STAGING_READER_ADC',
        'STAGING_WRITER_ADC',
      ]),
    );
  });
  test(
    'expired and wrong-project tokens rejected locally without signature claims',
    () {
      File(
        env['STAGING_ADMIN_TOKEN_FILE']!,
      ).writeAsStringSync(jwt('synthetic-admin', seconds: -2));
      File(env['STAGING_RESIDENT_TOKEN_FILE']!).writeAsStringSync(
        jwt('synthetic-resident', project: 'bitchat-android-disaster-app'),
      );
      expect(
        inspect().map((e) => e['setting']),
        containsAll([
          'STAGING_ADMIN_TOKEN_FILE',
          'STAGING_RESIDENT_TOKEN_FILE',
        ]),
      );
    },
  );
  test('stale report and changed API key require fresh preflight', () {
    report['checkedAt'] = '2000-01-01T00:00:00Z';
    File(preflight).writeAsStringSync(jsonEncode(report));
    expect(
      inspect().map((e) => e['code']),
      contains('STAGING_PREFLIGHT_REQUIRED'),
    );
    report['checkedAt'] = DateTime.now().toUtc().toIso8601String();
    File(preflight).writeAsStringSync(jsonEncode(report));
    env['STAGING_AUTH_API_KEY'] = 'another-synthetic-key';
    expect(
      inspect().map((e) => e['code']),
      contains('STAGING_PREFLIGHT_REQUIRED'),
    );
  });
  test('readonly needs neither Auth credentials nor an existing preflight', () {
    File(preflight).deleteSync();
    env.removeWhere(
      (key, _) =>
          key.startsWith('STAGING_AUTH_') ||
          key.contains('_UID') ||
          key.contains('_TOKEN_'),
    );
    expect(inspect('readonly'), isEmpty);
    expect(
      inspect('probe').map((e) => e['code']),
      contains('STAGING_PREFLIGHT_REQUIRED'),
    );
  });
  test(
    'rules requires completed writer run; cleanup requires independent delete approval',
    () {
      expect(
        inspect('rules-test').map((e) => e['code']),
        contains('STAGING_WRITER_RUN_REQUIRED'),
      );
      run.state = 'passed';
      run.save(manifest);
      expect(inspect('rules-test'), isEmpty);
      expect(
        inspect('writer-test').map((e) => e['code']),
        contains('STAGING_RUN_ALREADY_STARTED'),
      );
      expect(
        inspect('cleanup').map((e) => e['code']),
        contains('STAGING_CLEANUP_DELETE_PERMISSION_REQUIRED'),
      );
      report['cleanupDeleteAllowed'] = true;
      File(preflight).writeAsStringSync(jsonEncode(report));
      expect(inspect('cleanup'), isEmpty);
    },
  );
  test(
    'global production write flags must remain off even for staging writer',
    () {
      for (final key in [
        'SOS_WRITES_ENABLED',
        'SUPPLY_WRITES_ENABLED',
        'FIRESTORE_WRITER_ENABLED',
        'NOTIFICATIONS_ENABLED',
      ]) {
        env[key] = 'true';
      }
      expect(
        inspect().map((e) => e['setting']),
        containsAll([
          'SOS_WRITES_ENABLED',
          'SUPPLY_WRITES_ENABLED',
          'FIRESTORE_WRITER_ENABLED',
          'NOTIFICATIONS_ENABLED',
        ]),
      );
    },
  );
  test(
    'check CLI lists all omissions with zero network and without touching manifest',
    () async {
      final before = File(manifest).readAsStringSync();
      final r = await Process.run(
        Platform.resolvedExecutable,
        [
          '--suppress-analytics',
          'run',
          'bin/firebase_staging_acceptance.dart',
          'check',
          '--manifest',
          manifest,
          '--preflight',
          preflight,
        ],
        includeParentEnvironment: false,
        environment: {
          for (final key in [
            'SystemRoot',
            'TEMP',
            'TMP',
            'PATH',
            'USERPROFILE',
            'APPDATA',
            'LOCALAPPDATA',
          ])
            if (Platform.environment[key] != null)
              key: Platform.environment[key]!,
          ...env
            ..remove('STAGING_AUTH_API_KEY')
            ..remove('STAGING_ADMIN_UID'),
        },
      );
      expect(r.exitCode, 1);
      final result = jsonDecode(r.stderr.toString()) as Map;
      expect(result['cloudSuccessClaimed'], false);
      expect((result['issues'] as List).length, greaterThanOrEqualTo(2));
      expect(File(manifest).readAsStringSync(), before);
      expect(r.stderr.toString(), isNot(contains('synthetic-refresh')));
    },
  );
}
