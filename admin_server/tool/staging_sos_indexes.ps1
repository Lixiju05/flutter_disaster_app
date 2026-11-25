param(
  [Parameter(Mandatory=$true)][ValidateSet('hucares-staging')][string]$ApprovedProject,
  [Parameter(Mandatory=$true)][string]$ReaderAdc,
  [string]$DartPath,
  [string]$ReportPath,
  [ValidateRange(1,3600)][int]$MaxWaitSeconds=1800
)
# Creates only the three user-approved staging index shapes. Never deploys an
# index file, deletes indexes, edits IAM/Rules or changes global gcloud config.
$ErrorActionPreference='Stop'
$project='hucares-staging'
$database='(default)'
$gcloud=Join-Path $env:LOCALAPPDATA 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
$created=@()
$phase='local_validation'
try {
  $backendRoot=Split-Path -Parent $PSScriptRoot
  $queryScript=Join-Path $backendRoot 'bin\firebase_staging_queries.dart'
  if(-not (Test-Path -LiteralPath $queryScript -PathType Leaf)){throw 'STAGING_INDEX_DART_SCRIPT_NOT_FOUND'}
  if(-not (Test-Path -LiteralPath (Join-Path $backendRoot '.dart_tool\package_config.json') -PathType Leaf)){throw 'STAGING_INDEX_DART_PACKAGES_MISSING (restore backend dependencies before retry)'}
  if($ApprovedProject -cne $project){throw 'STAGING_INDEX_PROJECT_REJECTED'}
  if(-not [IO.Path]::IsPathRooted($ReaderAdc) -or -not (Test-Path -LiteralPath $ReaderAdc -PathType Leaf)){throw 'STAGING_INDEX_READER_ADC_REQUIRED'}
  if(-not $DartPath){
    $dartCommand=Get-Command dart -ErrorAction SilentlyContinue
    if($null -eq $dartCommand){throw 'STAGING_INDEX_DART_EXECUTABLE_MISSING'}
    $DartPath=$dartCommand.Source
  }
  if(-not [IO.Path]::IsPathRooted($DartPath) -or -not (Test-Path -LiteralPath $DartPath -PathType Leaf)){throw 'STAGING_INDEX_DART_EXECUTABLE_MISSING'}
  if(-not $ReportPath){$ReportPath=Join-Path $env:TEMP ('hucares-sos-index-acceptance-'+[guid]::NewGuid().ToString('N')+'.json')}
  if(-not [IO.Path]::IsPathRooted($ReportPath) -or -not $ReportPath.EndsWith('.json') -or (Test-Path -LiteralPath $ReportPath)){throw 'STAGING_INDEX_NEW_REPORT_PATH_REQUIRED'}
  . (Join-Path $PSScriptRoot 'staging_auth.ps1')
  [void](Assert-StagingTokenDirectory (Split-Path -Parent $ReportPath))
  # Reuse the tested PS5.1 native-stream capture without executing preflight.
  $tokens=$null;$errors=$null
  $ast=[Management.Automation.Language.Parser]::ParseInput((Get-Content (Join-Path $PSScriptRoot 'staging_preflight.ps1') -Raw),[ref]$tokens,[ref]$errors)
  $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GcloudCapture'},$true)
  if($errors.Count -or $null -eq $fn){throw 'STAGING_INDEX_CAPTURE_UNAVAILABLE'}
  $capture=$fn.Extent.Text.Replace('Invoke-GcloudCapture([string[]]$Arguments)','Invoke-IndexToolCapture([string]$Executable,[string[]]$Arguments)').Replace('$gcloud','$Executable')
  $capture=$capture.Replace("if(`$result.ExitCode -ne 0){throw ('gcloud failed (exit code '+`$result.ExitCode+'); no cloud settings changed')}",'')
  # A bounded multi-query read-only catalog can legitimately take over a minute.
  $capture=$capture.Replace('WaitForExit(60000)','WaitForExit(300000)')
  # Set-Location changes PowerShell's provider location, not necessarily the
  # native process CWD. Always set the child CWD; never change the host process CWD.
  $capture=$capture.Replace('$start.UseShellExecute=$false','$start.WorkingDirectory=$backendRoot; $start.UseShellExecute=$false')
  . ([scriptblock]::Create($capture))
  function Throw-ToolFailure($Result,[bool]$IsDart) {
    if($IsDart) {
      # Only expose recognized diagnostic categories, never raw stderr/paths/ADC.
      try {
        $failure=$Result.StdErr.Trim()|ConvertFrom-Json -ErrorAction Stop
        if($failure.code -is [string] -and $failure.code -cmatch '^(STAGING|FIRESTORE)_[A-Z0-9_]{1,100}$'){throw ('STAGING_INDEX_DART_'+$failure.code)}
      } catch {
        if($_.Exception.Message -cmatch '^STAGING_INDEX_DART_'){throw}
      }
      if($Result.StdErr -match 'Could not find file|No such file|Unable to find|does not exist'){throw 'STAGING_INDEX_DART_SCRIPT_NOT_FOUND (check backend files and child working directory)'}
      if($Result.StdErr -match 'Could not resolve|Error when reading|Couldn.t resolve the package|package_config'){throw 'STAGING_INDEX_DART_DEPENDENCIES_UNAVAILABLE'}
      if($Result.StdErr -match 'Error:|Compilation failed|compile'){throw 'STAGING_INDEX_DART_COMPILATION_FAILED (run local dart analyze; raw source output suppressed)'}
      if($Result.StdErr -match 'Access.*denied|Permission denied|errno = 5'){throw 'STAGING_INDEX_DART_LOCAL_ACCESS_DENIED'}
      if($Result.StdErr -match 'not recognized|cannot find the path|cannot find the file'){throw 'STAGING_INDEX_DART_LAUNCH_PATH_INVALID'}
      throw ('STAGING_INDEX_DART_STARTUP_FAILED_EXIT_'+$Result.ExitCode+' (no structured Dart diagnostic; no gcloud operation in local_validation)')
    }
    if($Result.StdErr -match 'PERMISSION_DENIED|permission denied|does not have permission'){throw 'STAGING_INDEX_PERMISSION_DENIED (use an already-authorized operator; IAM is not changed)'}
    throw ('STAGING_INDEX_TOOL_FAILED_EXIT_'+$Result.ExitCode+' (raw output suppressed; relist before retry)')
  }
  function Read-ToolJson([string]$Executable,[string[]]$Arguments) {
    $r=Invoke-IndexToolCapture $Executable $Arguments
    if($r.ExitCode -ne 0) {Throw-ToolFailure $r ($Executable -ceq $DartPath)}
    try{return ($r.StdOut|ConvertFrom-Json -ErrorAction Stop)}catch{throw 'STAGING_INDEX_INVALID_TOOL_RESPONSE'}
  }
  # CLI uses explicit key/value arguments, including database, on every run.
  $dartArgs=@('--suppress-analytics','run',$queryScript,'--project',$project,'--database',$database,'--reader-adc',$ReaderAdc)
  $priorLocation=Get-Location
  try {
    Set-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
    $local=Read-ToolJson $DartPath ($dartArgs+@('--validate-only','true'))
  } finally {Set-Location -LiteralPath $priorLocation.Path}
  if($local.status -cne 'reader_configuration_validated' -or $local.project -cne $project -or $local.database -cne $database -or $local.networkRequests -ne 0){throw 'STAGING_INDEX_READER_VALIDATION_FAILED'}
  $phase='operator_validation'
  $activeResult=Invoke-IndexToolCapture $gcloud @('auth','list','--filter=status:ACTIVE','--format=value(account)')
  if($activeResult.ExitCode -ne 0){throw 'STAGING_INDEX_OPERATOR_QUERY_FAILED'}
  $active=$activeResult.StdOut.Trim()
  if(-not $active){throw 'STAGING_INDEX_OPERATOR_CONFIG_NOT_VISIBLE (check CLOUDSDK_CONFIG for the already-authenticated operator; no login attempted)'}
  if($active -match '[\r\n]' -or $active -match 'gserviceaccount.com$'){throw 'STAGING_INDEX_OPERATOR_USER_REQUIRED'}
  $imp=Invoke-IndexToolCapture $gcloud @('config','get-value','auth/impersonate_service_account')
  if($imp.ExitCode -ne 0){throw 'STAGING_INDEX_IMPERSONATION_CHECK_FAILED'}
  $lines=@($imp.StdErr -split '\r?\n'|ForEach-Object {$_.Trim()}|Where-Object {$_ -and $_ -cnotmatch '^Your active configuration is: \[[a-z][a-z0-9-]*\]$'})
  if(-not ($imp.StdOut.Trim() -ceq '(unset)' -or (-not $imp.StdOut.Trim() -and $lines.Count -eq 1 -and $lines[0] -ceq '(unset)'))){throw 'STAGING_INDEX_IMPLICIT_IMPERSONATION_REJECTED'}
  $common=@('--project=hucares-staging','--database=(default)','--format=json','--quiet','--verbosity=error','--no-log-http')
  function Read-Indexes {
    $raw=@(Read-ToolJson $gcloud (@('firestore','indexes','composite','list')+$common) | Where-Object {$null -ne $_})
    foreach($index in $raw) {
      if($index.name -cnotmatch '^projects/hucares-staging/databases/\(default\)/collectionGroups/[^/]+/indexes/[^/]+$'){throw 'STAGING_INDEX_RESPONSE_SCOPE_REJECTED'}
    }
    return $raw
  }
  $specs=@(
    @{key='SOS-I1';equal=@('handling.status')},
    @{key='SOS-I2';equal=@('resident.state')},
    @{key='SOS-I3';equal=@('handling.status','resident.state')}
  )
  function Find-Matching($Indexes,$Spec) {
    foreach($index in $Indexes) {
      if($index.name -cnotmatch '/collectionGroups/sos_events/indexes/[^/]+$' -or $index.queryScope -cne 'COLLECTION'){continue}
      $fields=@($index.fields)
      if($fields.Count -ne ($Spec.equal.Count+2)){continue}
      $tail=$fields[-2];$name=$fields[-1]
      if($tail.fieldPath -cne 'resident.reportedAt' -or $tail.order -cne 'DESCENDING' -or $name.fieldPath -cne '__name__' -or $name.order -cne 'DESCENDING'){continue}
      $head=@($fields[0..($Spec.equal.Count-1)])
      if(@($head|Where-Object {$_.order -cne 'ASCENDING'}).Count){continue}
      if((@($head|ForEach-Object {$_.fieldPath}|Sort-Object) -join ',') -ceq (@($Spec.equal|Sort-Object) -join ',')){$index}
    }
  }
  $phase='index_list'
  $indexes=@(Read-Indexes)
  # No other shapes or collections can enter the create command.
  foreach($spec in $specs) {
    $matches=@(Find-Matching $indexes $spec)
    if(@($matches|Where-Object {$_.state -cnotin @('READY','CREATING')}).Count){throw 'STAGING_INDEX_NEEDS_REPAIR (no delete or replacement authorized)'}
    if($matches.Count){Write-Host ($spec.key+': reuse existing');continue}
    $phase='create_'+$spec.key
    $createArguments=@('firestore','indexes','composite','create','--collection-group=sos_events','--query-scope=collection','--async')+$common
    foreach($field in $spec.equal){$createArguments+=('--field-config=field-path='+$field+',order=ascending')}
    $createArguments+=@('--field-config=field-path=resident.reportedAt,order=descending','--field-config=field-path=__name__,order=descending')
    $r=Invoke-IndexToolCapture $gcloud $createArguments
    if($r.ExitCode -ne 0 -and $r.StdErr -notmatch 'ALREADY_EXISTS|already exists') {throw 'STAGING_INDEX_CREATE_FAILED (no automatic retry; relist before retry)'}
    if($r.ExitCode -eq 0){$created+=$spec.key}
    # Re-list also resolves a concurrent creator without duplicating or deleting.
    $indexes=@(Read-Indexes)
    Write-Host ($spec.key+': creation requested or concurrent existing index; waiting for READY')
  }
  $phase='wait_ready'
  $watch=[Diagnostics.Stopwatch]::StartNew()
  while($true) {
    $indexes=@(Read-Indexes)
    $ready=0
    foreach($spec in $specs) {
      $matches=@(Find-Matching $indexes $spec)
      if(@($matches|Where-Object {$_.state -ceq 'NEEDS_REPAIR'}).Count){throw 'STAGING_INDEX_NEEDS_REPAIR'}
      if(@($matches|Where-Object {$_.state -ceq 'READY'}).Count){$ready++}
    }
    Write-Host ('Approved SOS indexes READY: '+$ready+'/3')
    if($ready -eq 3){break}
    if($watch.Elapsed.TotalSeconds -ge $MaxWaitSeconds){throw 'STAGING_INDEX_WAIT_TIMEOUT (indexes retained; rerun safely reuses them)'}
    Start-Sleep -Seconds 10
  }
  $phase='readonly_query_acceptance'
  $priorLocation=Get-Location
  try {
    Set-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
    $q=Invoke-IndexToolCapture $DartPath $dartArgs
  } finally {Set-Location -LiteralPath $priorLocation.Path}
  if($q.ExitCode -notin @(0,2)){Throw-ToolFailure $q $true}
  try{$query=$q.StdOut|ConvertFrom-Json -ErrorAction Stop}catch{throw 'STAGING_INDEX_QUERY_REPORT_INVALID'}
  if($query.project -cne $project -or $query.database -cne $database -or $query.source -cne 'live_firestore' -or $query.firestoreWrites -ne 0){throw 'STAGING_INDEX_QUERY_SCOPE_REJECTED'}
  $filters=@($query.results|Where-Object {$_.query -match '^sos\.(handling|resident)\.'})
  $passed=@($filters|Where-Object {$_.status -in @('success_with_data','success_no_data')}).Count
  $report=@{project=$project;database=$database;indexesReady=3;createdSpecifications=$created;
    sosFilterChecks=$filters.Count;sosFilterChecksSuccessful=$passed;
    sosFilterIndexAcceptancePassed=($filters.Count -eq 11 -and $passed -eq 11);
    fullIndexCoverageClaimed=$false;queryReport=$query}
  [IO.File]::WriteAllText($ReportPath,($report|ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
  Write-Host ('REPORT_FILE='+$ReportPath)
  [pscustomobject]@{status='indexes_ready_queries_executed';indexesReady=3;sosFilterChecks=$filters.Count;sosFilterChecksSuccessful=$passed;querySummary=$query.summary;fullIndexCoverageClaimed=$false} | ConvertTo-Json -Depth 6
  if($filters.Count -ne 11 -or $passed -ne 11 -or $q.ExitCode -ne 0){exit 2}
} catch {
  $message=$_.Exception.Message
  if($message -notmatch '^STAGING_INDEX_'){$message='STAGING_INDEX_TOOL_FAILED (raw output suppressed)'}
  [pscustomobject]@{status='not_completed';phase=$phase;code=$message;createdSpecifications=$created;
    dataWrites=0;iamChanges=0;rulesChanges=0;cleanupExecuted=$false} | ConvertTo-Json -Depth 4
  exit 1
}
