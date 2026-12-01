[CmdletBinding()]
param([ValidateSet('Backend','Flutter')][string]$Mode='Backend')
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path $PSScriptRoot -Parent
$port=if($Mode -eq 'Backend'){8087}else{8092}
$socket=New-Object Net.Sockets.TcpClient
try{try{$socket.Connect('127.0.0.1',$port);$busy=$true}catch{$busy=$false}}finally{$socket.Dispose()}
if($busy){throw "Port $port already active; this script does not stop existing services."}
Set-Location -LiteralPath $root
if($Mode -eq 'Flutter'){
 & (Join-Path $env:USERPROFILE 'Flutter\flutter\bin\flutter.bat') run --no-pub -d web-server --web-hostname 127.0.0.1 --web-port 8092 --dart-define=API_BASE_URL=http://127.0.0.1:8087 --dart-define=ADMIN_LIVE_READONLY=true
 if($LASTEXITCODE -ne 0){throw 'Readonly Flutter did not start successfully'}
 return
}
$adc=Join-Path $env:APPDATA 'gcloud\application_default_credentials.json'
if(!(Test-Path -LiteralPath $adc -PathType Leaf)){throw 'Reader ADC is missing'}
$settings=@{MESH_REPORTS_ENABLED='true';FIREBASE_LIVE_READONLY_UI='true';FIREBASE_ENABLED='true';FIREBASE_PROJECT_ID='bitchat-android-disaster-app';FIREBASE_DATABASE_ID='(default)';FIREBASE_READ_ONLY='true';FIRESTORE_WRITER_ENABLED='false';SOS_WRITES_ENABLED='false';SUPPLY_WRITES_ENABLED='false';NOTIFICATIONS_ENABLED='false';FIRESTORE_PROJECT_ID='bitchat-android-disaster-app';FIRESTORE_DATABASE_ID='(default)';ADMIN_AUTH_MODE='firebase'}
foreach($key in $settings.Keys){[Environment]::SetEnvironmentVariable($key,$settings[$key],'Process')}
foreach($key in @('FIREBASE_AUTH_EMULATOR_HOST','FIRESTORE_EMULATOR_HOST','FIRESTORE_WRITER_SOURCE_ADC','FIRESTORE_WRITER_SERVICE_ACCOUNT')){Remove-Item "Env:$key" -ErrorAction SilentlyContinue}
$secure=Read-Host 'Enter Firebase Web API Key for bitchat-android-disaster-app (never printed; backend process only)' -AsSecureString
$credential=New-Object Management.Automation.PSCredential('firebase-config',$secure)
$env:FIREBASE_AUTH_API_KEY=$credential.GetNetworkCredential().Password
try{
 Push-Location admin_server
 try{& (Join-Path $env:USERPROFILE 'Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe') --suppress-analytics run bin/firebase_live_readonly_server.dart;if($LASTEXITCODE -ne 0){throw 'Readonly backend exited with an error; inspect the safe error code'}}finally{Pop-Location}
}finally{Remove-Item Env:FIREBASE_AUTH_API_KEY -ErrorAction SilentlyContinue;Remove-Variable secure,credential -ErrorAction SilentlyContinue}
