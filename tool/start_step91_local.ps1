[CmdletBinding()]
param([ValidateSet('Seed','Backend','Flutter')][string]$Mode='Backend',[switch]$AskPassword)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
$flutter=Join-Path $env:USERPROFILE 'Flutter\flutter\bin\flutter.bat'
$dart=Join-Path $env:USERPROFILE 'Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'
$settings=@{
FIREBASE_BUSINESS_EMULATOR_SERVER='true'; ADMIN_AUTH_MODE='firebase'; FIREBASE_ADMIN_ENABLED='true'; FIREBASE_ADMIN_ENV='emulator';
FIREBASE_ENABLED='true'; FIREBASE_PROJECT_ID='demo-hucares-sos'; FIREBASE_ADMIN_PROJECT_ID='demo-hucares-sos'; FIREBASE_DATABASE_ID='puli-demo';
FIREBASE_READ_ONLY='true'; NOTIFICATIONS_ENABLED='false'; FIRESTORE_WRITER_ENABLED='false'; FIREBASE_AUTH_API_KEY='synthetic-local-only';
FIREBASE_AUTH_EMULATOR_HOST='127.0.0.1:9098'; FIRESTORE_EMULATOR_HOST='127.0.0.1:9099';
FIREBASE_USERS_ENABLED='true'; FIREBASE_USERS_SCOPE='project'; FIREBASE_REPORTS_ENABLED='true'; FIREBASE_REPORTS_SCOPE='project';
SOS_ENABLED='true'; SOS_READS_ENABLED='true'; SOS_WRITES_ENABLED='true'; SOS_FIREBASE_PROJECT_ID='demo-hucares-sos'; SOS_FIREBASE_DATABASE_ID='puli-demo'; SOS_SCOPE='project';
SUPPLY_REQUEST_ISSUES_ENABLED='true'; HEALTH_HANDLING_ENABLED='true'; LOCAL_DEMO_DATASET='puli'; LOCAL_NOTIFICATIONS_ENABLED='true'; SUPPLY_ENABLED='true'; SUPPLY_READS_ENABLED='true'; SUPPLY_WRITES_ENABLED='true'; SUPPLY_SCOPE='project'
}

foreach($key in $settings.Keys){[Environment]::SetEnvironmentVariable($key,$settings[$key],'Process')}
foreach($port in @(9098,9099)){$s=New-Object Net.Sockets.TcpClient;try{$s.Connect('127.0.0.1',$port)}finally{$s.Dispose()}}
Set-Location -LiteralPath $root
if($Mode -eq 'Seed'){
 $folder=Join-Path $env:TEMP 'hucares-puli-demo'
 $null=New-Item -ItemType Directory -Path $folder -Force
 $file=Join-Path $folder 'credential.dpapi.xml'
 if(Test-Path -LiteralPath $file){$credential=Import-Clixml -LiteralPath $file}
 else{
  if($AskPassword){$secure=Read-Host 'Choose local demonstration password (at least 6 characters)' -AsSecureString}
  else{$bytes=New-Object byte[] 24;$rng=[Security.Cryptography.RandomNumberGenerator]::Create();try{$rng.GetBytes($bytes)}finally{$rng.Dispose()};$secure=ConvertTo-SecureString ([Convert]::ToBase64String($bytes)) -AsPlainText -Force}
  $credential=New-Object Management.Automation.PSCredential('puli.admin@example.invalid',$secure)
  $credential|Export-Clixml -LiteralPath $file
 }
 $env:PULI_DEMO_ADMIN_EMAIL=$credential.UserName
 $env:PULI_DEMO_ADMIN_PASSWORD=$credential.GetNetworkCredential().Password
 try{Push-Location admin_server;& $dart --suppress-analytics run bin/seed_puli_demo.dart;$result=$LASTEXITCODE;Pop-Location;if($result -ne 0){throw 'Local Puli seed did not complete'}}
 finally{Remove-Item Env:PULI_DEMO_ADMIN_PASSWORD -ErrorAction SilentlyContinue;Remove-Item Env:PULI_DEMO_ADMIN_EMAIL -ErrorAction SilentlyContinue}
 Write-Host 'Login email: puli.admin@example.invalid (password never printed)'
 Write-Host "Protected local credential: $file"
 return
}
$targetPort=if($Mode -eq 'Backend'){8086}else{8091}
$s=New-Object Net.Sockets.TcpClient
try{try{$s.Connect('127.0.0.1',$targetPort);$occupied=$true}catch{$occupied=$false}}finally{$s.Dispose()}
if($occupied){throw "Port $targetPort already in use. This script never stops it automatically."}
if($Mode -eq 'Backend'){
 Push-Location admin_server
 try{& $dart --suppress-analytics run bin/firebase_business_emulator_server.dart}finally{Pop-Location}
}else{& $flutter run --no-pub -d web-server --web-hostname 127.0.0.1 --web-port 8091 --dart-define=API_BASE_URL=http://127.0.0.1:8086 --dart-define=ADMIN_FIREBASE_PROJECT=demo-hucares-sos}
