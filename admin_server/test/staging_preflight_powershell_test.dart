import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// Entire preflight runs with a fake native gcloud.cmd and mocked REST method.
// No real credentials, gcloud, Firebase, ADC or cloud requests are used.
const fakeGcloud = r'''@echo off
>> "%HUCARES_PREFLIGHT_TRACE%" echo %1 %2
if "%~1"=="config" goto config
if "%HUCARES_PREFLIGHT_MODE%"=="metadata_warning" echo SYNTHETIC_STDERR_WARNING 1>&2
if "%~1"=="auth" goto auth
if "%~1"=="projects" goto projects
if "%~1"=="firestore" goto firestore
if "%~1"=="iam" goto iam
if "%~1"=="services" goto services
exit /b 98
:config
if "%HUCARES_PREFLIGHT_MODE%"=="config_banner" echo Your active configuration is: [hucares-staging] 1>&2
if "%HUCARES_PREFLIGHT_MODE%"=="unknown_banner" echo Unknown diagnostic 1>&2
if "%HUCARES_PREFLIGHT_MODE%"=="impersonated" goto impersonated
if "%HUCARES_PREFLIGHT_MODE%"=="config_fail" goto config_fail
if "%HUCARES_PREFLIGHT_MODE%"=="empty_config" exit /b 0
if "%HUCARES_PREFLIGHT_MODE%"=="stdout_unset" goto stdout_unset
if "%HUCARES_PREFLIGHT_MODE%"=="metadata_warning" goto stdout_unset
echo (unset) 1>&2
exit /b 0
:stdout_unset
echo (unset)
exit /b 0
:config_fail
echo (unset) 1>&2
exit /b 7
:impersonated
echo unexpected@example.invalid
exit /b 0
:auth
if "%~2"=="print-access-token" goto token
echo operator@example.invalid
if "%HUCARES_PREFLIGHT_MODE%"=="active_fail" exit /b 4
exit /b 0
:token
echo SYNTHETIC_OPERATOR_TOKEN_NEVER_LOG
if "%HUCARES_PREFLIGHT_MODE%"=="token_fail" exit /b 6
exit /b 0
:projects
if "%~2"=="get-iam-policy" goto policy
if "%HUCARES_PREFLIGHT_MODE%"=="malformed_json" goto malformed
echo {"projectId":"hucares-staging","projectNumber":"123456"}
if "%HUCARES_PREFLIGHT_MODE%"=="metadata_fail" echo SYNTHETIC_STDERR_SECRET_NEVER_LOG 1>&2
if "%HUCARES_PREFLIGHT_MODE%"=="metadata_fail" exit /b 9
exit /b 0
:malformed
echo not-json
exit /b 0
:policy
echo {"bindings":[{"role":"roles/datastore.viewer","members":["serviceAccount:hucares-test-reader@hucares-staging.iam.gserviceaccount.com"]},{"role":"projects/hucares-staging/roles/hucaresTestWriter","members":["serviceAccount:hucares-test-writer@hucares-staging.iam.gserviceaccount.com"]}]}
exit /b 0
:firestore
if "%~2"=="indexes" goto indexes
echo {"name":"projects/hucares-staging/databases/(default)","type":"FIRESTORE_NATIVE"}
exit /b 0
:indexes
echo []
exit /b 0
:iam
if "%~2"=="roles" goto role
echo {"email":"%~4","disabled":false}
exit /b 0
:role
echo {"includedPermissions":["datastore.databases.get","datastore.entities.get","datastore.entities.list","datastore.entities.create","datastore.entities.update"]}
exit /b 0
:services
echo [{"config":{"name":"firestore.googleapis.com"}},{"config":{"name":"iamcredentials.googleapis.com"}},{"config":{"name":"identitytoolkit.googleapis.com"}}]
exit /b 0
''';

const harness = r'''
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -ge 7){$PSNativeCommandUseErrorActionPreference=$true}
function Invoke-RestMethod {
  param([string]$Method,[string]$Uri,[hashtable]$Headers)
  if($Method -ne 'Get' -or $Headers.Authorization -ne 'Bearer SYNTHETIC_OPERATOR_TOKEN_NEVER_LOG' -or $Headers['x-goog-user-project'] -ne 'hucares-staging'){throw 'Unexpected mock request'}
  if($Uri -eq 'https://identitytoolkit.googleapis.com/admin/v2/projects/hucares-staging/config') {return @{signIn=@{email=@{enabled=$true}}}}
  if($Uri -eq 'https://apikeys.googleapis.com/v2/keys:lookupKey?keyString=synthetic-key') {return @{parent='projects/123456/locations/global'}}
  throw 'All real network requests are forbidden in this test'
}
try {
  & $env:HUCARES_PREFLIGHT_SCRIPT -ReportPath $env:HUCARES_PREFLIGHT_REPORT
  if($ErrorActionPreference -ne 'Stop'){throw 'Global error policy changed'}
  if($PSVersionTable.PSVersion.Major -ge 7 -and $PSNativeCommandUseErrorActionPreference -ne $true){throw 'Native error policy changed'}
  Write-Output ('POLICY_UNCHANGED;PS='+$PSVersionTable.PSVersion.Major)
} catch {Write-Error -Message $_.Exception.Message -ErrorAction Continue; exit 1}
''';

void main() {
  final shells = <String>[];
  if (Platform.isWindows) {
    final win = p.join(
      Platform.environment['SystemRoot'] ?? r'C:\Windows',
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    if (File(win).existsSync()) shells.add(win);
    // Do not execute a WindowsApps/Store alias if PowerShell 7 is not installed.
    final modern = p.join(
      Platform.environment['ProgramFiles'] ?? r'C:\Program Files',
      'PowerShell',
      '7',
      'pwsh.exe',
    );
    if (File(modern).existsSync()) shells.add(modern);
  }
  for (final shell in shells) {
    group(p.basename(shell), () {
      for (final mode in [
        'stderr_unset',
        'stdout_unset',
        'metadata_warning',
        'config_banner',
        'unknown_banner',
        'config_fail',
        'impersonated',
        'empty_config',
        'active_fail',
        'token_fail',
        'metadata_fail',
        'malformed_json',
        'missing_executable',
      ]) {
        test('preflight native stream handling: $mode', () async {
          final dir = await Directory.systemTemp.createTemp(
            'hucares_ps_preflight_',
          );
          final fake = p.join(
            dir.path,
            'Google',
            'Cloud SDK',
            'google-cloud-sdk',
            'bin',
            'gcloud.cmd',
          );
          final report = p.join(dir.path, 'report.json'),
              trace = p.join(dir.path, 'trace.txt');
          final driver = File(p.join(dir.path, 'harness.ps1'));
          try {
            if (mode != 'missing_executable') {
              await File(fake).parent.create(recursive: true);
              await File(
                fake,
              ).writeAsString(fakeGcloud.replaceAll('\n', '\r\n'));
            }
            await driver.writeAsString(harness);
            final result = await Process.run(
              shell,
              // Test child only; does not persist a user/machine policy change.
              [
                '-NoProfile',
                '-NonInteractive',
                '-ExecutionPolicy',
                'Bypass',
                '-File',
                driver.path,
              ],
              environment: {
                'LOCALAPPDATA': dir.path,
                'HUCARES_PREFLIGHT_MODE': mode,
                'HUCARES_PREFLIGHT_TRACE': trace,
                'HUCARES_PREFLIGHT_SCRIPT': p.absolute(
                  'tool/staging_preflight.ps1',
                ),
                'HUCARES_PREFLIGHT_REPORT': report,
                'STAGING_APPROVED_PROJECT': 'hucares-staging',
                'STAGING_DATABASE_ID': '(default)',
                'STAGING_READER_SERVICE_ACCOUNT':
                    'hucares-test-reader@hucares-staging.iam.gserviceaccount.com',
                'STAGING_WRITER_SERVICE_ACCOUNT':
                    'hucares-test-writer@hucares-staging.iam.gserviceaccount.com',
                'STAGING_AUTH_API_KEY': 'synthetic-key',
                'CLOUDSDK_AUTH_IMPERSONATE_SERVICE_ACCOUNT': '',
              },
            );
            final output = '${result.stdout}\n${result.stderr}';
            expect(
              output,
              isNot(contains('SYNTHETIC_OPERATOR_TOKEN_NEVER_LOG')),
            );
            expect(
              output,
              isNot(contains('SYNTHETIC_STDERR_SECRET_NEVER_LOG')),
            );
            final success = {
              'stderr_unset',
              'stdout_unset',
              'metadata_warning',
              'config_banner',
            }.contains(mode);
            expect(result.exitCode, success ? 0 : 1, reason: output);
            expect(File(report).existsSync(), success);
            if (success) {
              expect(output, contains('STAGING_PREFLIGHT_PASSED'));
              expect(output, contains('POLICY_UNCHANGED'));
              final data = jsonDecode(await File(report).readAsString()) as Map;
              expect(data['project'], 'hucares-staging');
              expect(data['compositeIndexCount'], 0);
              expect(data['cleanupDeleteAllowed'], false);
              expect(data['authApiKeyProjectVerified'], true);
            } else {
              expect(output, isNot(contains('STAGING_PREFLIGHT_PASSED')));
              if (mode == 'config_fail') {
                expect(output, contains('exit code 7'));
              }
              if (mode == 'metadata_fail') {
                expect(output, contains('exit code 9'));
              }
              if (mode == 'active_fail') {
                expect(output, contains('exit code 4'));
              }
              if (mode == 'token_fail') expect(output, contains('exit code 6'));
              if (mode == 'malformed_json') {
                expect(output, contains('metadata response was invalid'));
              }
              if (mode == 'missing_executable') {
                expect(output, contains('gcloud executable is unavailable'));
              }
              if ({
                'impersonated',
                'empty_config',
                'config_fail',
              }.contains(mode)) {
                expect(
                  await File(trace).readAsString(),
                  isNot(contains('projects')),
                );
              }
            }
          } finally {
            final root = p.normalize(p.absolute(dir.path));
            if (!p.isWithin(
                  p.normalize(p.absolute(Directory.systemTemp.path)),
                  root,
                ) ||
                !p.basename(root).startsWith('hucares_ps_preflight_')) {
              throw StateError('Unexpected test directory');
            }
            await dir.delete(recursive: true);
          }
        });
      }
    });
  }
  test(
    'preflight PowerShell AST parses without executing the script',
    () async {
      final shell = shells.first;
      final file = p
          .absolute('tool/staging_preflight.ps1')
          .replaceAll("'", "''");
      final result = await Process.run(shell, [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "\$tokens=\$null;\$errors=\$null;[System.Management.Automation.Language.Parser]::ParseFile('$file',[ref]\$tokens,[ref]\$errors)|Out-Null;if(\$errors.Count){exit 1};Write-Output 'SYNTAX_OK'",
      ]);
      expect(result.exitCode, 0);
      expect(result.stdout, contains('SYNTAX_OK'));
    },
    skip: shells.isEmpty ? 'Windows PowerShell is required' : false,
  );
}
