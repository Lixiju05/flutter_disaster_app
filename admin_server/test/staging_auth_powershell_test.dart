import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// Real Windows PowerShell 5.1 code, synthetic credentials, intercepted HTTP only.
const harness = r'''
$ErrorActionPreference='Stop'
$global:testAuthHttpCalls=0
$global:testAuthCredentialCalls=0
$global:testCredentialErrorType='none'
$global:testCredentialErrorId='none'
function Read-Host([string]$Prompt) {return 'synthetic-key'}
function Get-Credential([string]$Message) {
  $global:testAuthCredentialCalls++
  $name=if($Message -match 'admin'){'admin@example.invalid'}else{'resident@example.invalid'}
  try {return [pscredential]::new($name,(ConvertTo-SecureString 'SYNTHETIC_PASSWORD_MUST_NOT_LOG' -AsPlainText -Force))}
  catch {$global:testCredentialErrorType=$_.Exception.GetType().FullName;$global:testCredentialErrorId=$_.FullyQualifiedErrorId;throw 'TEST_SYNTHETIC_CREDENTIAL_FAILURE'}
}
function Convert-Part($Object) {
  return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Object | ConvertTo-Json -Compress))).TrimEnd('=').Replace('+','-').Replace('/','_')
}
function Invoke-RestMethod {
  param([string]$Method,[string]$Uri,[string]$ContentType,[string]$Body,[int]$MaximumRedirection,[int]$TimeoutSec,[string]$ErrorAction)
  $global:testAuthHttpCalls++
  if($Method -ne 'Post' -or $MaximumRedirection -ne 0 -or $TimeoutSec -ne 20 -or $Uri -notin @(
    'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=synthetic-key',
    'https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=synthetic-key')) {throw 'REAL_NETWORK_FORBIDDEN'}
  $data=$Body | ConvertFrom-Json
  $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  if($Uri -match 'signInWithPassword') {
    if($data.password -ne 'SYNTHETIC_PASSWORD_MUST_NOT_LOG'){throw 'bad secret'}
    $uid=if($data.email -eq 'admin@example.invalid'){'synthetic-admin'}else{'synthetic-resident'}
    if($env:AUTH_SCENARIO -eq 'same_uid'){$uid='synthetic-admin'}
    $project=if($env:AUTH_SCENARIO -eq 'wrong_project'){'bitchat-android-disaster-app'}else{'hucares-staging'}
    $exp=if($env:AUTH_SCENARIO -eq 'expired_token'){$now-1}else{$now+3600}
    $jwt=(Convert-Part @{alg='RS256';kid='synthetic'})+'.'+(Convert-Part @{
      sub=$uid;aud=$project;iss="https://securetoken.google.com/$project";exp=$exp;iat=$now-1;auth_time=$now-10
    })+'.synthetic_signature'
    if($env:AUTH_SCENARIO -eq 'oauth_token'){$jwt='SYNTHETIC_OAUTH_MUST_NOT_LOG'}
    if($env:AUTH_SCENARIO -eq 'uid_mismatch'){$uid='another-synthetic-user'}
    return @{localId=$uid;idToken=$jwt;refreshToken='SYNTHETIC_REFRESH_MUST_NOT_LOG'}
  }
  $part=$data.idToken.Split('.')[1].Replace('-','+').Replace('_','/')
  while(($part.Length % 4) -ne 0){$part+='='}
  $uid=([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part)) | ConvertFrom-Json).sub
  if($env:AUTH_SCENARIO -eq 'lookup_failure'){throw 'SYNTHETIC_RAW_RESPONSE_MUST_NOT_LOG'}
  $since=if($env:AUTH_SCENARIO -eq 'revoked'){$now}else{$now-100}
  return @{users=@(@{localId=$uid;disabled=($env:AUTH_SCENARIO -eq 'disabled');validSince=[string]$since})}
}
try {
  if($env:AUTH_SCENARIO -in @('bad_report','expired_report','repo_storage','linked_storage')) {
    . $env:AUTH_HELPER
    Initialize-StagingAuth -Preflight $env:AUTH_PREFLIGHT -TokenDirectory $env:AUTH_STORAGE
  } else {
    $scope=if($env:AUTH_SCENARIO -eq 'writer'){'writer'}else{'both'}
    & $env:AUTH_TOOL -Mode auth -Manifest $env:AUTH_MANIFEST -Preflight $env:AUTH_PREFLIGHT -TokenDirectory $env:AUTH_STORAGE -DartPath $env:AUTH_DART -AuthScope $scope
    if(-not $?){throw 'STAGING_AUTH_CHILD_FAILED'}
    if(-not $env:STAGING_ADMIN_UID -or -not $env:STAGING_ADMIN_TOKEN_FILE){throw 'STATE_MISSING'}
    if($scope -eq 'both' -and -not $env:STAGING_RESIDENT_TOKEN_FILE){throw 'STATE_MISSING'}
    $rules=(Get-Acl -LiteralPath $env:STAGING_ADMIN_TOKEN_FILE).GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if(@($rules | Where-Object {$_.IdentityReference.Value -ne $sid}).Count){throw 'ACL_TOO_BROAD'}
    Write-Output ('AUTH_TEST_PASSED;requests='+$global:testAuthHttpCalls)
  }
} catch {
  Write-Output ('AUTH_TEST_REQUESTS='+$global:testAuthHttpCalls+';CREDENTIAL_CALLS='+$global:testAuthCredentialCalls+';TYPE='+$global:testCredentialErrorType+';ID='+$global:testCredentialErrorId)
  Write-Error 'STAGING_AUTH_TEST_REJECTED (no secret response)' -ErrorAction Continue;exit 1
}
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
    'both',
    'writer',
    'same_uid',
    'wrong_project',
    'expired_token',
    'oauth_token',
    'uid_mismatch',
    'disabled',
    'revoked',
    'lookup_failure',
    'bad_report',
    'expired_report',
    'repo_storage',
    'linked_storage',
    'renew_preflight',
  ]) {
    test('PowerShell staging Auth: $scenario (no real accounts/network)', () async {
      final dir = await Directory.systemTemp.createTemp('hucares_auth_setup_');
      try {
        final tools = await Directory(p.join(dir.path, 'tool')).create();
        for (final name in ['staging_auth.ps1', 'staging_acceptance.ps1']) {
          await File(p.join('tool', name)).copy(p.join(tools.path, name));
        }
        final report = {
          'project': scenario == 'bad_report'
              ? 'bitchat-android-disaster-app'
              : 'hucares-staging',
          'database': '(default)',
          'reader':
              'hucares-test-reader@hucares-staging.iam.gserviceaccount.com',
          'writer':
              'hucares-test-writer@hucares-staging.iam.gserviceaccount.com',
          'checkedAt': scenario == 'expired_report'
              ? '2000-01-01T00:00:00Z'
              : DateTime.now().toUtc().toIso8601String(),
          'iamChecked': true,
          'apisChecked': true,
          'indexesChecked': true,
          'authEmailPasswordEnabled': true,
          'authApiKeyProjectVerified': true,
          'authApiKeySha256': sha256
              .convert(utf8.encode('synthetic-key'))
              .toString(),
        };
        final preflight = p.join(dir.path, 'preflight.json');
        if (scenario != 'renew_preflight') {
          await File(preflight).writeAsString(jsonEncode(report));
        }
        await File(p.join(tools.path, 'staging_preflight.ps1')).writeAsString(
          'param([string]\$ReportPath)\n\$env:AUTH_REPORT_JSON | Set-Content -LiteralPath \$ReportPath -Encoding UTF8\n',
        );
        final manifest = p.join(dir.path, 'manifest.json');
        await File(
          manifest,
        ).writeAsString('{}'); // Native CLI is mocked, not business data.
        final dart = p.join(dir.path, 'fake.cmd');
        await File(dart).writeAsString(
          '@echo off\r\necho {"status":"locally_ready","networkRequests":0}\r\nexit /b 0\r\n',
        );
        var storage = dir.path;
        if (scenario == 'repo_storage') {
          storage = (await Directory(
            p.join(dir.path, 'repository'),
          ).create()).path;
          await File(
            p.join(storage, '.git'),
          ).writeAsString('gitdir: synthetic');
        }
        if (scenario == 'linked_storage') {
          final target = await Directory(p.join(dir.path, 'external')).create();
          storage = p.join(dir.path, 'link');
          await Link(storage).create(target.path);
        }
        final driver = File(p.join(dir.path, 'driver.ps1'));
        await driver.writeAsString(harness);
        final r = await Process.run(
          shell,
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            driver.path,
          ],
          environment: {
            // Windows PowerShell 5.1 must not autoload PowerShell 7's Security
            // module inherited from the test launcher (different .NET runtime).
            // Child process only; never change the developer's module settings.
            'PSModulePath': p.join(p.dirname(shell), 'Modules'),
            'AUTH_SCENARIO': scenario,
            'AUTH_HELPER': p.join(tools.path, 'staging_auth.ps1'),
            'AUTH_TOOL': p.join(tools.path, 'staging_acceptance.ps1'),
            'AUTH_DART': dart,
            'AUTH_PREFLIGHT': preflight,
            'AUTH_MANIFEST': manifest,
            'AUTH_STORAGE': storage,
            'AUTH_REPORT_JSON': jsonEncode(report),
            'STAGING_AUTH_API_KEY': 'synthetic-key',
            'STAGING_RESIDENT_UID': 'synthetic-resident',
            'STAGING_ADMIN_UID': '',
            'STAGING_ADMIN_TOKEN_FILE': '',
            'STAGING_RESIDENT_TOKEN_FILE': '',
          },
        );
        final out = '${r.stdout}\n${r.stderr}';
        final success = {
          'both',
          'writer',
          'renew_preflight',
        }.contains(scenario);
        expect(r.exitCode, success ? 0 : 1, reason: out);
        expect(out, isNot(contains('SYNTHETIC_PASSWORD_MUST_NOT_LOG')));
        expect(out, isNot(contains('SYNTHETIC_REFRESH_MUST_NOT_LOG')));
        expect(out, isNot(contains('synthetic_signature')));
        expect(out, isNot(contains('synthetic-admin')));
        expect(out, isNot(contains('synthetic-resident')));
        expect(out, isNot(contains('SYNTHETIC_RAW_RESPONSE_MUST_NOT_LOG')));
        if ({
          'bad_report',
          'expired_report',
          'repo_storage',
          'linked_storage',
        }.contains(scenario)) {
          expect(out, contains('AUTH_TEST_REQUESTS=0'));
        }
        final tokens = dir
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((f) => f.path.endsWith('-id-token.txt'))
            .toList();
        expect(
          tokens.length,
          success
              ? scenario == 'writer'
                    ? 1
                    : 2
              : 0,
        );
        if (success) {
          expect(
            out,
            contains(
              'AUTH_TEST_PASSED;requests=${scenario == 'writer' ? 2 : 4}',
            ),
          );
          for (final token in tokens) {
            expect(token.readAsStringSync(), contains('synthetic_signature'));
            expect(token.readAsStringSync(), isNot(contains('REFRESH')));
          }
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });
  }
}
