param([string]$Dart = 'dart')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
# This script never loads credentials or seeds data. Existing services stay intact.
foreach ($port in @(9098,9099)) {
  $tcp = New-Object Net.Sockets.TcpClient
  try {
    $pending = $tcp.BeginConnect('127.0.0.1',$port,$null,$null)
    if (-not $pending.AsyncWaitHandle.WaitOne(1500)) { throw 'LOCAL_EMULATOR_REQUIRED' }
    $tcp.EndConnect($pending)
  } finally { $tcp.Dispose() }
}
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback,8089)
try { $listener.Start() } finally { $listener.Stop() }
$settings = @{
  DEPLOYMENT_MODE='local-emulator'; DEPLOYMENT_CREDENTIAL_MODE='emulator'; DEPLOYMENT_CONTAINER='false'; PORT='8089'
  FIREBASE_ENABLED='true'; FIREBASE_PROJECT_ID='demo-hucares-sos'; FIREBASE_DATABASE_ID='(default)'; FIREBASE_READ_ONLY='true'
  ADMIN_AUTH_MODE='firebase'; FIREBASE_ADMIN_ROLE_COLLECTION='admin_roles'; FIREBASE_AUTH_API_KEY='synthetic-local-only'
  FIREBASE_AUTH_EMULATOR_HOST='127.0.0.1:9098'; FIRESTORE_EMULATOR_HOST='127.0.0.1:9099'; CORS_ALLOWED_ORIGINS='http://127.0.0.1:8094'
  DEPLOYMENT_WRITER_ENABLED='false'; DEPLOYMENT_SOS_WRITES='false'; DEPLOYMENT_HEALTH_WRITES='false'; DEPLOYMENT_SUPPLY_WRITES='false'
  FIRESTORE_WRITER_ENABLED='false'; SOS_WRITES_ENABLED='false'; SUPPLY_WRITES_ENABLED='false'; NOTIFICATIONS_ENABLED='false'; ADMIN_NOTICE_PUBLISHING_ENABLED='false'
}
$clear = @('GOOGLE_APPLICATION_CREDENTIALS','GCE_METADATA_HOST','STAGING_UI_ACCEPTANCE_RUN','STAGING_UI_WRITE_MANIFEST','FIRESTORE_PROJECT_ID','FIRESTORE_DATABASE_ID','FIREBASE_ADMIN_PROJECT_ID','SOS_FIREBASE_PROJECT_ID','SOS_FIREBASE_DATABASE_ID')
$saved=@{}
foreach ($k in @($settings.Keys)+$clear) { $saved[$k]=[Environment]::GetEnvironmentVariable($k,'Process') }
Push-Location (Join-Path $root 'admin_server')
try {
  foreach ($k in $clear) { [Environment]::SetEnvironmentVariable($k,$null,'Process') }
  foreach ($k in $settings.Keys) { [Environment]::SetEnvironmentVariable($k,$settings[$k],'Process') }
  & $Dart --suppress-analytics run bin/firebase_deployment_server.dart
  if ($LASTEXITCODE -ne 0) { throw 'LOCAL_DEPLOYMENT_PROCESS_FAILED' }
} finally {
  foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k,$saved[$k],'Process') }
  Pop-Location
}
