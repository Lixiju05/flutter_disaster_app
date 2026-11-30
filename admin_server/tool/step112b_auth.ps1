param([hashtable]$Credentials=@{})
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$m=Get-Content -LiteralPath (Join-Path $root 'admin_server\docs\step112b_approved_manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if($m.project -cne 'hucares-staging' -or $m.database -cne '(default)' -or $m.runId -notmatch '^stg112b-\d{8}-[a-f0-9]{10}$'){throw 'STEP112B_MANIFEST_REJECTED'}
if(-not $env:STAGING_AUTH_API_KEY){throw 'USE_STEP112B_AUTH_LAUNCHER_NO_KEY_PRINTING'}
$env:STAGING_APPROVED_PROJECT='hucares-staging';$env:STAGING_DATABASE_ID='(default)'
$env:STAGING_READER_SERVICE_ACCOUNT='hucares-test-reader@hucares-staging.iam.gserviceaccount.com'
$env:STAGING_WRITER_SERVICE_ACCOUNT='hucares-test-writer@hucares-staging.iam.gserviceaccount.com'
$env:STAGING_READER_ADC=Join-Path $env:USERPROFILE '.config\gcloud-hucares-staging\application_default_credentials.json'
$env:STAGING_WRITER_ADC=Join-Path $env:USERPROFILE '.config\gcloud-hucares-writer\application_default_credentials.json'
$env:FIREBASE_READ_ONLY='true';$env:NOTIFICATIONS_ENABLED='false';$env:FIRESTORE_WRITER_ENABLED='false';$env:SOS_WRITES_ENABLED='false';$env:SUPPLY_WRITES_ENABLED='false'
foreach($name in @('FIREBASE_PROJECT_ID','FIRESTORE_PROJECT_ID','FIREBASE_ADMIN_PROJECT_ID','SOS_FIREBASE_PROJECT_ID')){[Environment]::SetEnvironmentVariable($name,'hucares-staging','Process')}
foreach($name in @('FIREBASE_DATABASE_ID','FIRESTORE_DATABASE_ID','SOS_FIREBASE_DATABASE_ID')){[Environment]::SetEnvironmentVariable($name,'(default)','Process')}
foreach($name in @('FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST')){[Environment]::SetEnvironmentVariable($name,$null,'Process')}
$folder=Join-Path $env:USERPROFILE ('HuCARES_Local\step112b_'+$m.runId)
if(-not (Test-Path -LiteralPath $folder -PathType Container)){throw 'STEP112B_CONFIG_BACKUP_REQUIRED'}
$preflight=Join-Path $folder ('preflight-auth-'+[guid]::NewGuid().ToString('N')+'.json')
& (Join-Path $PSScriptRoot 'staging_preflight.ps1') -ReportPath $preflight
. (Join-Path $PSScriptRoot 'staging_auth.ps1')
if($Credentials.Count -eq 2){Write-Host 'Using the two approved DPAPI-restored credentials in memory; no further password prompt.'}else{Write-Host 'Use the two existing staging synthetic accounts; enter passwords locally.'}
Initialize-StagingAuth -Preflight $preflight -TokenDirectory $folder -Scope both -Credentials $Credentials
if($env:STAGING_ADMIN_UID -cne $m.identities.adminUid -or $env:STAGING_RESIDENT_UID -cne $m.identities.residentUid){throw 'ONLY_THE_TWO_EXISTING_APPROVED_SYNTHETIC_ACCOUNTS_ALLOWED'}
$reference=[ordered]@{schemaVersion=1;project='hucares-staging';database='(default)';runId=$m.runId;
 adminTokenFile=$env:STAGING_ADMIN_TOKEN_FILE;residentTokenFile=$env:STAGING_RESIDENT_TOKEN_FILE;preflight=$preflight;
 createdAtUtc=[DateTime]::UtcNow.ToString('o');containsTokenValues=$false}
$path=Join-Path $folder 'auth_reference.json'
[IO.File]::WriteAllText($path,($reference|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
Write-Host 'STEP112B_AUTH_READY; new private token files outside Repository; no password or Token printed.'
Write-Host 'You may also sign in at http://127.0.0.1:8093 with staging-admin@example.com for UI acceptance.'
