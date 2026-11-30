param(
  [Parameter(Mandatory=$true)][ValidateSet('staging','production-readonly')][string]$Mode,
  [Parameter(Mandatory=$true)][string]$ApiOrigin,
  [Parameter(Mandatory=$true)][string]$WebOrigin,
  [string]$Flutter = 'flutter',
  [switch]$SameOrigin
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
function Assert-Origin([string]$Value) {
  $u = [Uri]$Value
  if (-not $u.IsAbsoluteUri -or $u.Scheme -ne 'https' -or $u.UserInfo -or $u.Query -or $u.Fragment -or $u.AbsolutePath -ne '/' -or $Value -ne $u.GetLeftPart([UriPartial]::Authority) -or $u.HostNameType -eq [UriHostNameType]::IPv4 -or $u.HostNameType -eq [UriHostNameType]::IPv6 -or $u.Host -eq 'localhost' -or -not $u.Host.Contains('.')) { throw 'DEPLOYMENT_HTTPS_ORIGIN_REQUIRED' }
}
Assert-Origin $ApiOrigin
Assert-Origin $WebOrigin
if ($SameOrigin -and $ApiOrigin -ne $WebOrigin) { throw 'DEPLOYMENT_SAME_ORIGIN_REQUIRED' }
$root = Split-Path -Parent $PSScriptRoot
$project = if ($Mode -eq 'staging') { 'hucares-staging' } else { 'bitchat-android-disaster-app' }
$base = if ($SameOrigin) { '/api' } else { "$ApiOrigin/api" }
Push-Location $root
try {
  & $Flutter --no-version-check build web --release --no-pub --pwa-strategy=none `
    "--output=.dart_tool/step113/web-$Mode" `
    "--dart-define=ADMIN_DEPLOYMENT_MODE=$Mode" `
    "--dart-define=ADMIN_FIREBASE_PROJECT=$project" `
    '--dart-define=ADMIN_FIREBASE_DATABASE=(default)' `
    "--dart-define=ADMIN_API_ORIGIN=$ApiOrigin" `
    "--dart-define=ADMIN_WEB_ORIGIN=$WebOrigin" `
    "--dart-define=API_BASE_URL=$base"
  if ($LASTEXITCODE -ne 0) { throw 'DEPLOYMENT_WEB_BUILD_FAILED' }
  Write-Output "LOCAL_BUILD_READY: .dart_tool/step113/web-$Mode (not deployed)"
} finally { Pop-Location }
