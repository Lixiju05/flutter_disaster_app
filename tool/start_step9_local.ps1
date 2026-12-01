[CmdletBinding()]
param([ValidateSet('Seed','Backend','Flutter')][string]$Mode='Backend', [switch]$AskPassword)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
$flutter=Join-Path $env:USERPROFILE 'Flutter\flutter\bin\flutter.bat'
$dart=Join-Path $env:USERPROFILE 'Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'
if (!(Test-Path -LiteralPath $dart) -or !(Test-Path -LiteralPath $flutter)) {throw 'Flutter SDK not found at expected local path'}
# No ADC, production URL, database or network-configurable host is used here.
$settings=@{
FIREBASE_BUSINESS_EMULATOR_SERVER='true'; ADMIN_AUTH_MODE='firebase'; FIREBASE_ADMIN_ENABLED='true'; FIREBASE_ADMIN_ENV='emulator';
FIREBASE_ENABLED='true'; FIREBASE_PROJECT_ID='demo-hucares-sos'; FIREBASE_ADMIN_PROJECT_ID='demo-hucares-sos'; FIREBASE_DATABASE_ID='(default)';
FIREBASE_READ_ONLY='true'; NOTIFICATIONS_ENABLED='false'; FIRESTORE_WRITER_ENABLED='false'; FIREBASE_AUTH_API_KEY='synthetic-local-only';
FIREBASE_AUTH_EMULATOR_HOST='127.0.0.1:9098'; FIRESTORE_EMULATOR_HOST='127.0.0.1:9099';
FIREBASE_USERS_ENABLED='true'; FIREBASE_USERS_SCOPE='project'; FIREBASE_REPORTS_ENABLED='true'; FIREBASE_REPORTS_SCOPE='project';
SOS_ENABLED='true'; SOS_READS_ENABLED='true'; SOS_WRITES_ENABLED='true'; SOS_FIREBASE_PROJECT_ID='demo-hucares-sos'; SOS_FIREBASE_DATABASE_ID='(default)'; SOS_SCOPE='project';
SUPPLY_REQUEST_ISSUES_ENABLED='true'; SUPPLY_ENABLED='true'; SUPPLY_READS_ENABLED='true'; SUPPLY_WRITES_ENABLED='true'; SUPPLY_SCOPE='project'
}
foreach($key in $settings.Keys){[Environment]::SetEnvironmentVariable($key,$settings[$key],'Process')}
# Fail closed if either local Emulator is unavailable. Never starts a cloud fallback.
foreach($port in @(9098,9099)) {
 $socket=New-Object Net.Sockets.TcpClient
 try {$socket.Connect('127.0.0.1',$port)} finally {$socket.Dispose()}
}
Set-Location -LiteralPath $root
if ($Mode -in @('Backend','Flutter')) {
 $targetPort=if($Mode -eq 'Backend'){8086}else{8091}
 $probeSocket=New-Object Net.Sockets.TcpClient
 try {
  try {$probeSocket.Connect('127.0.0.1',$targetPort);$occupied=$true} catch {$occupied=$false}
 } finally {$probeSocket.Dispose()}
 if($occupied){throw "Local port $targetPort already in use. Use the existing test service; this script never kills it."}
}
if ($Mode -eq 'Backend') {
 Push-Location (Join-Path $root 'admin_server')
 try { & $dart run bin/firebase_business_emulator_server.dart; if($LASTEXITCODE -ne 0){throw 'Local backend stopped with an error'} } finally {Pop-Location}
 return
}
if ($Mode -eq 'Flutter') {
 & $flutter run --no-pub -d web-server --web-hostname 127.0.0.1 --web-port 8091 --dart-define=API_BASE_URL=http://127.0.0.1:8086 --dart-define=ADMIN_FIREBASE_PROJECT=demo-hucares-sos
 return
}
$prefix='ui9-'+[Guid]::NewGuid().ToString('N').Substring(0,12)
$email=$prefix+'@example.invalid'
if($AskPassword){$secure=Read-Host 'Local synthetic administrator password (at least 6 characters)' -AsSecureString}
else {
 $bytes=New-Object byte[] 24
 $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
 try {$rng.GetBytes($bytes)} finally {$rng.Dispose()}
 $secure=ConvertTo-SecureString ([Convert]::ToBase64String($bytes)) -AsPlainText -Force
}
$credential=New-Object Management.Automation.PSCredential($email,$secure)
$folder=Join-Path $env:TEMP 'hucares-step9-local'
$null=New-Item -ItemType Directory -Path $folder -Force
$credential|Export-Clixml -LiteralPath (Join-Path $folder 'credential.xml')
$authBody=@{email=$email;password=$credential.GetNetworkCredential().Password;returnSecureToken=$true}|ConvertTo-Json -Compress
try {
 $auth=Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:signUp?key=synthetic-local-only' -ContentType 'application/json' -Body $authBody
} catch {throw 'LOCAL_AUTH_SEED_FAILED (response suppressed)'} finally {$authBody=$null}
$uid=$auth.localId
$auth=$null
$proposal=Get-Content -LiteralPath (Join-Path $root 'admin_server/docs/examples/step8_20_staging_data_proposal.json') -Raw -Encoding UTF8
$proposal=$proposal.Replace('stg820',$prefix).Replace('Stage820 Synthetic User','Local synthetic resident').Replace('STAGING-ONLY','LOCAL-ONLY')|ConvertFrom-Json
$docs=New-Object System.Collections.ArrayList
foreach($doc in $proposal.documents){[void]$docs.Add($doc)}
$perms=@('users.read','users.contact.read','health.read','sos.read','sos.write','dashboard.read','supply.read','supply.requests.write','inventory.write')
[void]$docs.Add(@{path='admin_roles/'+$uid;fields=@{schemaVersion=@{integerValue='1'};role=@{stringValue='admin'};enabled=@{booleanValue=$true};permissions=@{arrayValue=@{values=@($perms|ForEach-Object {@{stringValue=$_}})}}}})
# Give only the local synthetic item stock for the independent issue operation.
$item=$docs|Where-Object {$_.path -eq ('supply_items/'+$prefix+'-item-a')}
$item.fields.inventoryQty.integerValue='5'
$sos=$docs|Where-Object {$_.path -eq ('sos_events/'+$prefix+'-sos-a')}
$gps=$sos|ConvertTo-Json -Depth 40|ConvertFrom-Json
$gps.path='sos_events/'+$prefix+'-sos-b'
$gps.fields.sosEventId.stringValue=$prefix+'-sos-b'
$gps.fields.resident.mapValue.fields.location.mapValue.fields.latitude=@{doubleValue=23.9520711}
$gps.fields.resident.mapValue.fields.location.mapValue.fields.longitude=@{doubleValue=120.927849}
[void]$docs.Add($gps)
$base='projects/demo-hucares-sos/databases/(default)/documents/'
$writes=@($docs|ForEach-Object {@{update=@{name=$base+$_.path;fields=$_.fields};currentDocument=@{exists=$false}}})
$payload=@{writes=$writes}|ConvertTo-Json -Depth 60 -Compress
try {$null=Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/(default)/documents:commit' -Headers @{Authorization='Bearer owner'} -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($payload))}
catch {throw 'LOCAL_FIRESTORE_SEED_FAILED (no cloud fallback, response suppressed)'}
@{project='demo-hucares-sos';email=$email;prefix=$prefix;uid=$uid;documents=$docs.Count}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $folder 'state.json') -Encoding UTF8
Write-Host "LOCAL_ONLY_READY documents=$($docs.Count)"
Write-Host "Login email: $email"
Write-Host "DPAPI credential: $(Join-Path $folder 'credential.xml') (current Windows user only; never commit)"
