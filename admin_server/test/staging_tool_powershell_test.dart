import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// Native commands and preflight are replaced only in a temporary tool copy.
// These tests never execute gcloud, Firebase Auth or a real Firestore request.
const fakeDart = r'''@echo off
>> "%HUCARES_STAGING_TRACE%" echo %~4
if "%HUCARES_STAGING_FAIL%"=="true" goto fail
if "%~4"=="check" goto check
echo {"status":"passed","project":"hucares-staging","writes":0}
exit /b 0
:check
echo {"status":"locally_ready","networkRequests":0,"cloudSuccessClaimed":false}
exit /b 0
:fail
echo {"status":"failed","code":"STAGING_SETTINGS_INCOMPLETE","issues":[{"setting":"STAGING_AUTH_API_KEY","code":"STAGING_REQUIRED_SETTING_MISSING"}]} 1>&2
exit /b 2
''';

void main() {
  if (!Platform.isWindows) return;
  final shell = p.join(
    Platform.environment['SystemRoot']!,
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  for (final scenario in [
    'check',
    'readonly',
    'readonly_existing',
    'writer',
    'rules',
    'cleanup',
    'writer_unapproved',
    'rules_unapproved',
    'cleanup_unapproved',
    'check_missing',
    'writer_missing',
  ]) {
    test(
      'PowerShell 5.1 staging tool: $scenario (all cloud transports mocked)',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'hucares_staging_ps_',
        );
        try {
          final tools = await Directory(p.join(dir.path, 'tool')).create();
          final script = p.join(tools.path, 'staging_acceptance.ps1');
          await File('tool/staging_acceptance.ps1').copy(script);
          await File(p.join(tools.path, 'staging_preflight.ps1')).writeAsString(
            r'''
param([string]$ReportPath)
Add-Content -LiteralPath $env:HUCARES_STAGING_TRACE -Value 'preflight'
'{"status":"synthetic_only"}' | Set-Content -LiteralPath $ReportPath
''',
          );
          final dart = p.join(dir.path, 'fake dart.cmd'),
              trace = p.join(dir.path, 'trace.txt');
          await File(dart).writeAsString(fakeDart.replaceAll('\n', '\r\n'));
          final manifest = p.join(dir.path, 'manifest.json');
          if (scenario != 'readonly') {
            await File(
              manifest,
            ).writeAsString(jsonEncode({'runId': 'synthetic-run'}));
          }
          final mode = scenario.split('_').first;
          final r = await Process.run(
            shell,
            [
              '-NoProfile',
              '-NonInteractive',
              '-ExecutionPolicy',
              'Bypass',
              '-File',
              script,
              '-Mode',
              mode,
              '-Manifest',
              manifest,
              '-Preflight',
              p.join(dir.path, 'old-report.json'),
              '-DartPath',
              dart,
              if (scenario == 'writer' || scenario == 'writer_missing') ...[
                '-ApproveWriterProject',
                'hucares-staging',
              ],
              if (scenario == 'rules') ...[
                '-ApproveRulesProject',
                'hucares-staging',
              ],
              if (scenario == 'cleanup') ...[
                '-ApproveCleanupRunId',
                'synthetic-run',
              ],
            ],
            environment: {
              'HUCARES_STAGING_TRACE': trace,
              'HUCARES_STAGING_FAIL': scenario.endsWith('_missing')
                  ? 'true'
                  : 'false',
            },
          );
          final calls = File(trace).existsSync()
              ? File(trace).readAsLinesSync().map((s) => s.trim()).toList()
              : <String>[];
          final failure =
              scenario.endsWith('_unapproved') || scenario.endsWith('_missing');
          expect(
            r.exitCode,
            failure ? 1 : 0,
            reason: '${r.stdout}\n${r.stderr}',
          );
          if (scenario.endsWith('_unapproved')) {
            expect(calls, isEmpty);
          } else if (scenario.endsWith('_missing')) {
            expect(calls, ['check']);
            expect(r.stdout.toString(), contains('STAGING_AUTH_API_KEY'));
          } else {
            expect(calls, switch (mode) {
              'check' => ['check'],
              'readonly' =>
                scenario == 'readonly'
                    ? ['check', 'plan', 'preflight', 'probe']
                    : ['check', 'preflight', 'probe'],
              'writer' => ['check', 'writer-test'],
              'rules' => ['check', 'rules-test'],
              _ => ['check', 'cleanup'],
            });
          }
          expect(calls, isNot(contains('reader-denial')));
          expect('${r.stdout}${r.stderr}', isNot(contains('refresh_token')));
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );
  }
}
