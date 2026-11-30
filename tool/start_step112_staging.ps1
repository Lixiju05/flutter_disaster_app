param(
 [Parameter(Mandatory=$true)][ValidateSet('Check','Backend','Web','StopBackend','StopWeb')][string]$Mode,
 [string]$ReaderAdc=(Join-Path $env:USERPROFILE '.config\gcloud-hucares-staging\application_default_credentials.json'),
 [string]$WriterAdc=(Join-Path $env:USERPROFILE '.config\gcloud-hucares-writer\application_default_credentials.json'),
 [string]$WriteManifest,
 [string]$ApproveManifestRunId,
 [string]$DartPath=(Join-Path $env:USERPROFILE 'Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'),
 [string]$FlutterPath=(Join-Path $env:USERPROFILE 'Flutter\flutter\bin\flutter.bat'),
 [string]$PythonPath='C:\Python314\python.exe'
)
# Windows PowerShell 5.1. No login/IAM/Rules/index changes or implicit cloud seed.
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$server=Join-Path $root 'admin_server\bin\firebase_staging_ui_server.dart'
$web=Join-Path $root '.dart_tool\step112-web'
function Test-Port([int]$Port){ @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue).Count -gt 0 }
if($Mode -in @('StopBackend','StopWeb')) {
 $port=if($Mode -eq 'StopBackend'){8088}else{8093}
 $listen=@(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
 if(-not $listen){Write-Host 'Already stopped';return}
 if(@($listen.OwningProcess | Select-Object -Unique).Count -ne 1){throw 'STAGING_PROCESS_AMBIGUOUS'}
 $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+$listen[0].OwningProcess)
 $expected=if($Mode -eq 'StopBackend'){$server}else{$web}
 $normalized=$expected.Replace('/','\').ToLowerInvariant()
 $command=if($proc.CommandLine){$proc.CommandLine.Replace('/','\').ToLowerInvariant()}else{''}
 $owned=$command.Contains($normalized)
 # dart run may re-exec dartvm with a relative source path. Require its parent
 # to retain the exact absolute entry point, not just the port or basename.
 if(-not $owned -and $Mode -eq 'StopBackend' -and $command.Contains('bin\firebase_staging_ui_server.dart')) {
  $parent=Get-CimInstance Win32_Process -Filter ('ProcessId='+$proc.ParentProcessId)
  $owned=$parent.CommandLine -and $parent.CommandLine.Replace('/','\').ToLowerInvariant().Contains($normalized)
 }
 if(-not $owned -or ($Mode -eq 'StopWeb' -and -not $command.Contains('http.server 8093')) -or
   @($listen | Where-Object {$_.LocalAddress -ne '127.0.0.1'}).Count){throw 'STAGING_PROCESS_IDENTITY_NOT_CONFIRMED_USE_ORIGINAL_CONSOLE_CTRL_C'}
 Stop-Process -Id $proc.ProcessId -ErrorAction Stop
 Write-Host ('Stopped verified STEP11.2 service '+$port);return
}
if($Mode -eq 'Web') {
 if(Test-Port 8093){throw 'PORT_8093_IN_USE_DO_NOT_STOP_UNKNOWN_PROCESS'}
 if(-not (Test-Path -LiteralPath $FlutterPath) -or -not (Test-Path -LiteralPath $PythonPath)){throw 'FLUTTER_OR_PYTHON_NOT_FOUND'}
 Push-Location $root
 try {
  $pub=(Get-Content -LiteralPath (Join-Path $root 'admin_server\docs\step112b_approved_manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json).noticeTestPublicKeys.'1'
  if($pub -notmatch '^[a-f0-9]{64}$'){throw 'STAGING_TEST_PUBLIC_KEY_REQUIRED'}
  & $FlutterPath --no-version-check build web --release --no-pub --output=$web --dart-define=ADMIN_STAGING=true --dart-define=API_BASE_URL=http://127.0.0.1:8088 --dart-define=ADMIN_STAGING_NOTICE_PUBLIC_KEY=$pub
  if($LASTEXITCODE -ne 0){throw 'STAGING_WEB_BUILD_FAILED'}
  Write-Host 'Staging UI: http://127.0.0.1:8093 ; Ctrl+C stops ONLY this Web server.'
  & $PythonPath -m http.server 8093 --bind 127.0.0.1 --directory $web
 } finally {Pop-Location}
 return
}
foreach($p in @($ReaderAdc,$WriterAdc,$DartPath)){
 if(-not [IO.Path]::IsPathRooted($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)){throw 'STAGING_REQUIRED_ABSOLUTE_FILE_MISSING'}
}
if($ReaderAdc -eq $WriterAdc){throw 'STAGING_IDENTITIES_MIXED'}
foreach($entry in @(@($ReaderAdc,'hucares-test-reader'),@($WriterAdc,'hucares-test-writer'))){
 $raw=Get-Content -LiteralPath $entry[0] -Raw | ConvertFrom-Json
 $url='https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/'+$entry[1]+'@hucares-staging.iam.gserviceaccount.com:generateAccessToken'
 if($raw.type -cne 'impersonated_service_account' -or $raw.service_account_impersonation_url -cne $url -or $raw.private_key -or $raw.source_credentials.type -cne 'authorized_user' -or
    ($raw.quota_project_id -and $raw.quota_project_id -cne 'hucares-staging') -or
    ($raw.source_credentials.quota_project_id -and $raw.source_credentials.quota_project_id -cne 'hucares-staging')){throw 'STAGING_ADC_TARGET_REJECTED'}
 $raw=$null
}
if($Mode -eq 'Check') {
 Write-Host ('STAGING_LOCAL_SCOPE_CHECKED; 8088 free='+(-not (Test-Port 8088))+'; 8093 free='+(-not (Test-Port 8093)))
 Write-Host 'Cloud Auth/API Key/preflight/Rules and full transactions are NOT claimed verified.';return
}
if(Test-Port 8088){throw 'PORT_8088_IN_USE_DO_NOT_STOP_UNKNOWN_PROCESS'}
if($WriteManifest) {
 $m=Get-Content -LiteralPath $WriteManifest -Raw | ConvertFrom-Json
 if($m.project -cne 'hucares-staging' -or $m.database -cne '(default)' -or $m.runId -cne $ApproveManifestRunId -or $m.runId -notmatch '^hucares_staging_[a-f0-9]{32}$'){throw 'EXACT_EXISTING_MANIFEST_APPROVAL_REQUIRED'}
}
$settings=@{
 STAGING_UI_ENABLED='true';STAGING_APPROVED_PROJECT='hucares-staging';STAGING_DATABASE_ID='(default)';
 STAGING_READER_SERVICE_ACCOUNT='hucares-test-reader@hucares-staging.iam.gserviceaccount.com';
 STAGING_WRITER_SERVICE_ACCOUNT='hucares-test-writer@hucares-staging.iam.gserviceaccount.com';
 STAGING_READER_ADC=$ReaderAdc;STAGING_WRITER_ADC=$WriterAdc;GOOGLE_APPLICATION_CREDENTIALS=$ReaderAdc;
 FIREBASE_PROJECT_ID='hucares-staging';FIREBASE_DATABASE_ID='(default)';FIREBASE_READ_ONLY='true';
 NOTIFICATIONS_ENABLED='false';FIRESTORE_WRITER_ENABLED='false';SOS_WRITES_ENABLED='false';SUPPLY_WRITES_ENABLED='false';
 STAGING_UI_ALLOW_WRITES=$(if($WriteManifest){'true'}else{'false'});STAGING_UI_WRITE_MANIFEST=$WriteManifest;
 FIREBASE_AUTH_EMULATOR_HOST=$null;FIRESTORE_EMULATOR_HOST=$null;
 FIRESTORE_PROJECT_ID='hucares-staging';FIRESTORE_DATABASE_ID='(default)';FIREBASE_ADMIN_PROJECT_ID='hucares-staging';
 SOS_FIREBASE_PROJECT_ID='hucares-staging';SOS_FIREBASE_DATABASE_ID='(default)';
 CLOUDSDK_CONFIG=(Join-Path $env:USERPROFILE '.config\gcloud-hucares-staging')
}
$previous=@{}
foreach($k in $settings.Keys){$previous[$k]=[Environment]::GetEnvironmentVariable($k,'Process')}
$previous['STAGING_AUTH_API_KEY']=$env:STAGING_AUTH_API_KEY
$previous['STAGING_PREFLIGHT_FILE']=$env:STAGING_PREFLIGHT_FILE
try {
 foreach($k in $settings.Keys){[Environment]::SetEnvironmentVariable($k,$settings[$k],'Process')}
 if(-not $env:STAGING_AUTH_API_KEY){
  $secure=Read-Host 'hucares-staging Firebase Web API Key (masked; NOT an account password)' -AsSecureString
  $ptr=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try{$env:STAGING_AUTH_API_KEY=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)}finally{[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr);$secure.Dispose()}
 }
 if(-not $env:STAGING_AUTH_API_KEY){throw 'STAGING_AUTH_API_KEY_REQUIRED'}
 $reportRoot=Join-Path $env:USERPROFILE 'HuCARES_Local\step112'
 New-Item -ItemType Directory -Path $reportRoot -Force | Out-Null
 $report=Join-Path $reportRoot ('preflight-'+[guid]::NewGuid().ToString('N')+'.json')
 & (Join-Path $root 'admin_server\tool\staging_preflight.ps1') -ReportPath $report
 $env:STAGING_PREFLIGHT_FILE=$report
 Push-Location (Join-Path $root 'admin_server')
 try { & $DartPath --suppress-analytics run $server; if($LASTEXITCODE -ne 0){throw 'STAGING_SERVER_NOT_READY_SEE_SAFE_ERROR_CODE'} } finally {Pop-Location}
} finally {
 foreach($k in $previous.Keys){[Environment]::SetEnvironmentVariable($k,$previous[$k],'Process')}
}
