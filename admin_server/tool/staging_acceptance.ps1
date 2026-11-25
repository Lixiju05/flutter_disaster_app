param(
  [Parameter(Mandatory=$true)][ValidateSet('auth','check','readonly','writer','rules','cleanup')][string]$Mode,
  [Parameter(Mandatory=$true)][string]$Manifest,
  [string]$Preflight,
  [string]$DartPath,
  [ValidateSet('writer','rules','all')][string]$CheckFor='writer',
  [ValidateSet('both','writer')][string]$AuthScope='both',
  [string]$TokenDirectory,
  [string]$ApproveWriterProject,
  [string]$ApproveRulesProject,
  [string]$ApproveCleanupRunId
)
# Windows PowerShell 5.1. No IAM, Rules, ADC or global write-flag mutation.
$ErrorActionPreference='Stop'
function Invoke-Staging([string[]]$Arguments) {
  Write-Host ('Stage: '+$Arguments[0])
  $parts=@($DartPath,'--suppress-analytics','run','bin/firebase_staging_acceptance.dart')+$Arguments
  foreach($part in $parts){if($null -eq $part -or $part -match '["%!\r\n&|<>^]'){throw 'STAGING_NATIVE_ARGUMENT_REJECTED'}}
  $start=New-Object Diagnostics.ProcessStartInfo
  if($DartPath -match '\.(bat|cmd)$') {
    $start.FileName=Join-Path $env:SystemRoot 'System32\cmd.exe'
    $start.Arguments='/d /v:off /s /c "'+(($parts | ForEach-Object {'"'+$_+'"'}) -join ' ')+'"'
  } else {
    $start.FileName=$DartPath
    $start.Arguments=(($parts[1..($parts.Count-1)] | ForEach-Object {'"'+$_+'"'}) -join ' ')
  }
  $start.WorkingDirectory=Split-Path -Parent $PSScriptRoot
  $start.UseShellExecute=$false
  $start.CreateNoWindow=$true
  $start.RedirectStandardOutput=$true
  $start.RedirectStandardError=$true
  $process=New-Object Diagnostics.Process
  $process.StartInfo=$start
  try {
    if(-not $process.Start()){throw 'STAGING_PROCESS_START_FAILED'}
    $out=$process.StandardOutput.ReadToEndAsync()
    $err=$process.StandardError.ReadToEndAsync()
    if(-not $process.WaitForExit(300000)){try{$process.Kill()}catch{};throw 'STAGING_PROCESS_TIMEOUT_RECONCILE_MANIFEST'}
    $exit=$process.ExitCode
    $raw=if($exit -eq 0){$out.GetAwaiter().GetResult()}else{$err.GetAwaiter().GetResult()}
    try{$result=$raw.Trim() | ConvertFrom-Json -ErrorAction Stop}catch{throw 'STAGING_INVALID_TOOL_RESPONSE (raw output suppressed)'}
    # Never echo arbitrary native stderr, JWTs, credentials or document bodies.
    $summary=[ordered]@{}
    foreach($key in @('status','code','project','database','identity','httpStatus','writes','documentsRead','plannedDocuments','networkRequests','cloudSuccessClaimed','verification','stockQty','documents','protectedWritesDenied','ownerRead','pendingCloudChecks','issues','sos','handling','idempotency','versionConflict','rollback','deliveryVerified','iamNotUsedForRules','cloudIamWriteDenied')) {
      if($result.PSObject.Properties.Name -contains $key){$summary[$key]=$result.$key}
    }
    $summary | ConvertTo-Json -Depth 6 | Write-Host
    if($exit -ne 0){throw 'STAGING_COMMAND_FAILED (see sanitized issues above; no automatic retry)'}
  } finally {$process.Dispose()}
}
try {
  if(-not [IO.Path]::IsPathRooted($Manifest) -or -not $Manifest.EndsWith('.json')){throw 'STAGING_MANIFEST_PATH_REQUIRED'}
  if(-not $DartPath){$DartPath=(Get-Command dart -ErrorAction Stop).Source}
  if(-not (Test-Path -LiteralPath $DartPath -PathType Leaf)){throw 'STAGING_DART_NOT_FOUND'}
  if($Mode -eq 'writer' -and $ApproveWriterProject -cne 'hucares-staging'){throw 'STAGING_WRITER_APPROVAL_REQUIRED'}
  if($Mode -eq 'rules' -and $ApproveRulesProject -cne 'hucares-staging'){throw 'STAGING_RULES_APPROVAL_REQUIRED'}
  if($Mode -eq 'cleanup') {
    if(-not $ApproveCleanupRunId){throw 'STAGING_CLEANUP_APPROVAL_REQUIRED'}
    $run=(Get-Content -LiteralPath $Manifest -Raw | ConvertFrom-Json).runId
    if($ApproveCleanupRunId -cne $run){throw 'STAGING_CLEANUP_APPROVAL_MISMATCH'}
  }
  if(-not $Preflight){$Preflight=$env:STAGING_PREFLIGHT_FILE}
  if($Mode -eq 'auth') {
    Invoke-Staging @('check','--for','readonly','--manifest',$Manifest)
    . (Join-Path $PSScriptRoot 'staging_auth.ps1')
    if(-not $TokenDirectory){$TokenDirectory=Split-Path -Parent $Manifest}
    $TokenDirectory=Assert-StagingTokenDirectory $TokenDirectory
    if(-not $env:STAGING_AUTH_API_KEY){$env:STAGING_AUTH_API_KEY=Read-Host 'hucares-staging Firebase Web API Key'}
    if(-not $env:STAGING_AUTH_API_KEY){throw 'STAGING_AUTH_API_KEY_REQUIRED'}
    $needsPreflight=$false
    try{Assert-StagingAuthPreflight $Preflight}catch{$needsPreflight=$true}
    if($needsPreflight) {
      $Preflight=Join-Path $TokenDirectory ('preflight-'+[guid]::NewGuid().ToString('N')+'.json')
      & (Join-Path $PSScriptRoot 'staging_preflight.ps1') -ReportPath $Preflight
      if(-not $?){throw 'STAGING_PREFLIGHT_FAILED'}
    }
    Initialize-StagingAuth -Preflight $Preflight -TokenDirectory $TokenDirectory -Scope $AuthScope
    $target=if($AuthScope -eq 'both'){'all'}else{'writer-test'}
    Invoke-Staging @('check','--for',$target,'--manifest',$Manifest,'--preflight',$Preflight)
  } elseif($Mode -eq 'readonly') {
    if(-not (Test-Path -LiteralPath $Manifest)) {
      Invoke-Staging @('check','--for','plan','--manifest',$Manifest)
      Invoke-Staging @('plan','--manifest',$Manifest)
    } else {
      # Inspect all local scope/ADC/manifest settings before contacting gcloud.
      # A missing/stale preflight is expected here; the CLI has a dedicated
      # local check target so invalid credentials cannot trigger cloud requests.
      Invoke-Staging @('check','--for','readonly','--manifest',$Manifest)
    }
    if(-not $Preflight){$Preflight=Join-Path (Split-Path -Parent $Manifest) ('preflight-'+[guid]::NewGuid().ToString('N')+'.json')}
    & (Join-Path $PSScriptRoot 'staging_preflight.ps1') -ReportPath $Preflight
    if(-not $?){throw 'STAGING_PREFLIGHT_FAILED'}
    Write-Host ('Preflight report: '+$Preflight)
    Invoke-Staging @('probe','--manifest',$Manifest,'--preflight',$Preflight)
  } else {
    $target=switch($Mode){'check'{switch($CheckFor){'writer'{'writer-test'} 'rules'{'rules-test'} 'all'{'all'}}} 'writer'{'writer-test'} 'rules'{'rules-test'} 'cleanup'{'cleanup'}}
    $params=@('--manifest',$Manifest,'--preflight',$(if($Preflight){$Preflight}else{''}))
    Invoke-Staging (@('check','--for',$target)+$params)
    if($Mode -eq 'writer'){Invoke-Staging (@('writer-test')+$params+@('--confirm-write',$ApproveWriterProject))}
    if($Mode -eq 'rules'){Invoke-Staging (@('rules-test')+$params+@('--confirm-write',$ApproveRulesProject))}
    if($Mode -eq 'cleanup'){Invoke-Staging (@('cleanup')+$params+@('--confirm-cleanup',$ApproveCleanupRunId))}
  }
} catch {
  # Only our fixed messages leave this boundary. Native/HTTP responses do not.
  $message=$_.Exception.Message
  if($message -notmatch '^STAGING_'){$message='STAGING_TOOL_FAILED (no raw response disclosed)'}
  Write-Error $message -ErrorAction Continue
  exit 1
}
