import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'staging_acceptance_test.dart' show stagingAdc;
import 'package:admin_server/services/firebase/staging_acceptance.dart';

// Actual Windows PowerShell 5.1 script, fake native executables only.
// No real gcloud, credentials or network are accessed.
const mock = r'''
$ErrorActionPreference='Stop'
if([Environment]::CurrentDirectory -cne $env:INDEX_EXPECTED_CWD){[Console]::Error.WriteLine('Could not find file SYNTHETIC_SECRET');exit 255}
if($env:INDEX_TOOL -eq 'dart') {
  if($args -contains '--validate-only') {
    if($env:INDEX_MODE -eq 'bad_adc'){[Console]::Error.WriteLine('{"code":"STAGING_QUERY_ADC_UNREADABLE","secret":"SYNTHETIC_SECRET"}');exit 1}
    if($env:INDEX_MODE -eq 'script_missing'){[Console]::Error.WriteLine('Could not find file SYNTHETIC_SECRET');exit 255}
    if($env:INDEX_MODE -eq 'compile_failed'){[Console]::Error.WriteLine('Compilation failed: Error: SYNTHETIC_SECRET');exit 255}
    '{"status":"reader_configuration_validated","project":"hucares-staging","database":"(default)","networkRequests":0}'
    exit 0
  }
  $results=@(for($i=0;$i -lt 11;$i++){@{query=('sos.handling.synthetic'+$i);status='success_no_data'}})
  @{project='hucares-staging';database='(default)';source='live_firestore';firestoreWrites=0;results=$results;summary=@{success_no_data=11}}|ConvertTo-Json -Depth 8 -Compress
  if($env:INDEX_MODE -eq 'query_error'){exit 2}
  exit 0
}
Add-Content -LiteralPath $env:INDEX_TRACE -Value ($args -join ' ')
if($args[0] -eq 'auth') {
  if($env:INDEX_MODE -ne 'no_login'){'synthetic@example.invalid'}
  exit 0
}
if($args[0] -eq 'config') {
  if($env:INDEX_MODE -eq 'impersonated'){'unexpected@example.invalid';exit 0}
  [Console]::Error.WriteLine('Your active configuration is: [hucares-staging]')
  [Console]::Error.WriteLine('(unset)')
  exit 0
}
if(($args -join ' ') -notmatch '--project=hucares-staging --database=\(default\)'){throw 'Scope missing'}
if($args[3] -eq 'create') {
  if($env:INDEX_MODE -eq 'create_fail'){[Console]::Error.WriteLine('SYNTHETIC_SECRET');exit 9}
  if($args -notcontains '--field-config=field-path=__name__,order=descending'){throw 'Name order missing'}
  if($args -notcontains '--async'){throw 'Async missing'}
  $id=if($args -contains '--field-config=field-path=handling.status,order=ascending') {
    if($args -contains '--field-config=field-path=resident.state,order=ascending'){3}else{1}
  }else{2}
  New-Item -Path (Join-Path $env:INDEX_STATE "$id") -ItemType File -Force|Out-Null
  if($env:INDEX_MODE -eq 'already_exists'){[Console]::Error.WriteLine('ALREADY_EXISTS');exit 1}
  '{}'
  exit 0
}
if($args[3] -ne 'list'){throw 'Unapproved command'}
if($env:INDEX_MODE -eq 'permission'){[Console]::Error.WriteLine('PERMISSION_DENIED');exit 1}
$firstCreatingList=$false
if($env:INDEX_MODE -eq 'creating') {
  $marker=Join-Path $env:INDEX_STATE 'listed'
  $firstCreatingList=-not (Test-Path $marker)
  New-Item -Path $marker -ItemType File -Force|Out-Null
}
$indexes=@(for($i=1;$i -le 3;$i++) {
  if($env:INDEX_MODE -in @('missing','already_exists','create_fail') -and -not (Test-Path (Join-Path $env:INDEX_STATE "$i"))){continue}
  $fields=@()
  if($i -in @(1,3)){$fields+=@{fieldPath='handling.status';order='ASCENDING'}}
  if($i -in @(2,3)){$fields+=@{fieldPath='resident.state';order='ASCENDING'}}
  $fields+=@{fieldPath='resident.reportedAt';order='DESCENDING'}
  $fields+=@{fieldPath='__name__';order='DESCENDING'}
  $project=if($env:INDEX_MODE -eq 'wrong_project'){'bitchat-android-disaster-app'}else{'hucares-staging'}
  $state=if($env:INDEX_MODE -eq 'repair'){'NEEDS_REPAIR'}elseif($firstCreatingList){'CREATING'}else{'READY'}
  @{name="projects/$project/databases/(default)/collectionGroups/sos_events/indexes/$i";queryScope='COLLECTION';fields=$fields;state=$state}
})
ConvertTo-Json -InputObject $indexes -Depth 8 -Compress
''';

void main() {
  final shell = r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe';
  test('Reader CLI validate-only uses synthetic ADC without network', () async {
    final dir = Directory.systemTemp.createTempSync('hucares-query-local-');
    try {
      final adc = File(p.join(dir.path, 'reader.json'))
        ..writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.reader)));
      for (final project in [
        'hucares-staging',
        'bitchat-android-disaster-app',
      ]) {
        final result = await Process.run(Platform.resolvedExecutable, [
          '--suppress-analytics',
          'run',
          'bin/firebase_staging_queries.dart',
          '--project',
          project,
          '--database',
          '(default)',
          '--reader-adc',
          adc.path,
          '--validate-only',
          'true',
        ]);
        expect(result.exitCode, project == 'hucares-staging' ? 0 : 1);
        if (result.exitCode == 0) {
          expect(jsonDecode(result.stdout as String)['networkRequests'], 0);
        }
      }
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
  test(
    'real Dart classifies missing, malformed and wrong-identity ADC locally',
    () async {
      final dir = Directory.systemTemp.createTempSync('hucares-adc-errors-');
      try {
        for (final kind in ['missing', 'malformed', 'non_object', 'writer']) {
          final adc = File(p.join(dir.path, '$kind.json'));
          if (kind != 'missing') {
            adc.writeAsStringSync(
              kind == 'malformed'
                  ? 'SYNTHETIC_SECRET_NOT_JSON'
                  : kind == 'non_object'
                  ? '[]'
                  : jsonEncode(stagingAdc(StagingConfig.writer)),
            );
          }
          final result = await Process.run(Platform.resolvedExecutable, [
            '--suppress-analytics',
            'run',
            'bin/firebase_staging_queries.dart',
            '--project',
            'hucares-staging',
            '--database',
            '(default)',
            '--reader-adc',
            adc.path,
            '--validate-only',
            'true',
          ]);
          expect(result.exitCode, 1);
          expect(
            jsonDecode(result.stderr as String)['code'],
            kind == 'missing'
                ? 'STAGING_QUERY_ADC_UNREADABLE'
                : kind == 'writer'
                ? 'STAGING_CREDENTIAL_TARGET_REJECTED'
                : 'STAGING_QUERY_ADC_JSON_INVALID',
          );
          expect(
            '${result.stdout}${result.stderr}',
            isNot(contains('SYNTHETIC_SECRET')),
          );
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    },
  );
  test(
    'real Dart local validation from a different native startup directory',
    () async {
      final dir = Directory.systemTemp.createTempSync('hucares index startup ');
      try {
        final adc = File(p.join(dir.path, 'reader.json'))
          ..writeAsStringSync(jsonEncode(stagingAdc(StagingConfig.reader)));
        final sdk = Directory(
          p.join(dir.path, 'Google', 'Cloud SDK', 'google-cloud-sdk', 'bin'),
        )..createSync(recursive: true);
        File(
          p.join(sdk.path, 'gcloud.cmd'),
        ).writeAsStringSync('@echo off\r\nexit /b 0\r\n');
        final result = await Process.run(
          shell,
          [
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            p.absolute('tool/staging_sos_indexes.ps1'),
            '-ApprovedProject',
            'hucares-staging',
            '-ReaderAdc',
            adc.path,
            '-DartPath',
            Platform.resolvedExecutable,
            '-ReportPath',
            p.join(dir.path, 'report.json'),
          ],
          workingDirectory: dir.path,
          environment: {
            'LOCALAPPDATA': dir.path,
            'PSModulePath': p.join(p.dirname(shell), 'Modules'),
            'GOOGLE_APPLICATION_CREDENTIALS': p.join(
              dir.path,
              'must-not-use.json',
            ),
          },
        );
        expect(result.exitCode, 1);
        final output = jsonDecode(result.stdout as String);
        expect(
          output['phase'],
          'operator_validation',
          reason: result.stdout as String,
        );
        expect(
          output['code'],
          contains('STAGING_INDEX_OPERATOR_CONFIG_NOT_VISIBLE'),
        );
        expect(output['createdSpecifications'], isEmpty);
      } finally {
        dir.deleteSync(recursive: true);
      }
    },
    skip: !Platform.isWindows,
    timeout: Timeout(Duration(minutes: 2)),
  );
  for (final mode in [
    'existing',
    'creating',
    'missing',
    'already_exists',
    'no_login',
    'impersonated',
    'permission',
    'repair',
    'wrong_project',
    'create_fail',
    'query_error',
    'bad_adc',
    'script_missing',
    'compile_failed',
    'packages_missing',
  ]) {
    test(
      'PS5.1 approved index orchestration: $mode',
      () async {
        final dir = Directory.systemTemp.createTempSync('hucares-index-mock-');
        try {
          final tool = Directory(p.join(dir.path, 'tool'))..createSync();
          final bin = Directory(p.join(dir.path, 'bin'))..createSync();
          File(
            p.join(bin.path, 'firebase_staging_queries.dart'),
          ).writeAsStringSync('// synthetic');
          if (mode != 'packages_missing') {
            final packages = Directory(p.join(dir.path, '.dart_tool'))
              ..createSync();
            File(
              p.join(packages.path, 'package_config.json'),
            ).writeAsStringSync('{}');
          }
          for (final name in [
            'staging_sos_indexes.ps1',
            'staging_preflight.ps1',
            'staging_auth.ps1',
          ]) {
            File(p.join('tool', name)).copySync(p.join(tool.path, name));
          }
          File(p.join(dir.path, 'mock.ps1')).writeAsStringSync(mock);
          final sdk = Directory(
            p.join(dir.path, 'Google', 'Cloud SDK', 'google-cloud-sdk', 'bin'),
          )..createSync(recursive: true);
          String launcher(String kind) =>
              '@echo off\r\nset INDEX_TOOL=$kind\r\n"$shell" -NoProfile -ExecutionPolicy Bypass -File "${p.join(dir.path, 'mock.ps1')}" %*\r\nexit /b %errorlevel%\r\n';
          File(
            p.join(sdk.path, 'gcloud.cmd'),
          ).writeAsStringSync(launcher('gcloud'));
          final dart = File(p.join(dir.path, 'dart.cmd'))
            ..writeAsStringSync(launcher('dart'));
          final adc = File(p.join(dir.path, 'adc.json'))
            ..writeAsStringSync('{}');
          final state = Directory(p.join(dir.path, 'state'))..createSync();
          final trace = File(p.join(dir.path, 'trace.txt'));
          final report = File(p.join(dir.path, 'report.json'));
          final result = await Process.run(
            shell,
            [
              '-NoProfile',
              '-ExecutionPolicy',
              'Bypass',
              '-File',
              p.join(tool.path, 'staging_sos_indexes.ps1'),
              '-ApprovedProject',
              'hucares-staging',
              '-ReaderAdc',
              adc.path,
              '-DartPath',
              dart.path,
              '-ReportPath',
              report.path,
            ],
            environment: {
              'LOCALAPPDATA': dir.path,
              'INDEX_MODE': mode,
              'INDEX_STATE': state.path,
              'INDEX_TRACE': trace.path,
              'INDEX_EXPECTED_CWD': dir.path,
              'PSModulePath': p.join(p.dirname(shell), 'Modules'),
            },
          );
          final success = [
            'creating',
            'existing',
            'missing',
            'already_exists',
          ].contains(mode);
          expect(
            result.exitCode,
            success
                ? 0
                : mode == 'query_error'
                ? 2
                : 1,
            reason: '${result.stdout}\n${result.stderr}',
          );
          final commands = trace.existsSync()
              ? trace.readAsLinesSync()
              : <String>[];
          final creates = commands
              .where((s) => s.contains('composite create'))
              .toList();
          expect(
            creates.length,
            ['missing', 'already_exists'].contains(mode)
                ? 3
                : mode == 'create_fail'
                ? 1
                : 0,
          );
          expect(
            commands.any(
              (s) => RegExp(
                r'\b(delete|deploy|update|set-iam-policy|login)\b',
              ).hasMatch(s),
            ),
            false,
          );
          expect(
            '${result.stdout}${result.stderr}',
            isNot(contains('SYNTHETIC_SECRET')),
          );
          final expectedCode = switch (mode) {
            'bad_adc' => 'STAGING_INDEX_DART_STAGING_QUERY_ADC_UNREADABLE',
            'script_missing' => 'STAGING_INDEX_DART_SCRIPT_NOT_FOUND',
            'compile_failed' => 'STAGING_INDEX_DART_COMPILATION_FAILED',
            'packages_missing' => 'STAGING_INDEX_DART_PACKAGES_MISSING',
            _ => null,
          };
          if (expectedCode != null) {
            expect(result.stdout, contains(expectedCode));
            expect(commands, isEmpty);
          }
          if (success || mode == 'query_error') {
            final data = jsonDecode(report.readAsStringSync());
            expect(data['indexesReady'], 3);
            expect(data['sosFilterChecksSuccessful'], 11);
            expect(data['fullIndexCoverageClaimed'], false);
          } else {
            expect(report.existsSync(), false);
          }
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
      skip: !Platform.isWindows,
      timeout: Timeout(Duration(minutes: 2)),
    );
  }
}
