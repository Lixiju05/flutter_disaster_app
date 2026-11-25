param([Parameter(Mandatory=$true)][string]$ReportPath)
$ErrorActionPreference='Stop'
$project='hucares-staging'
$reader='hucares-test-reader@hucares-staging.iam.gserviceaccount.com'
$writer='hucares-test-writer@hucares-staging.iam.gserviceaccount.com'
$gcloud=Join-Path $env:LOCALAPPDATA 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
if(-not [IO.Path]::IsPathRooted($ReportPath) -or -not $ReportPath.EndsWith('.json') -or (Test-Path -LiteralPath $ReportPath)) {throw 'Use a NEW absolute .json report path outside the Repository'}
if($env:STAGING_APPROVED_PROJECT -ne $project -or $env:STAGING_DATABASE_ID -ne '(default)' -or $env:STAGING_READER_SERVICE_ACCOUNT -ne $reader -or $env:STAGING_WRITER_SERVICE_ACCOUNT -ne $writer) {throw 'Explicit staging scope required'}
if($env:CLOUDSDK_AUTH_IMPERSONATE_SERVICE_ACCOUNT) {throw 'Use an operator user, not implicit service-account impersonation'}
function Invoke-GcloudCapture([string[]]$Arguments) {
  # Windows PowerShell 5.1 can turn redirected native stderr into a terminating
  # NativeCommandError. Capture OS streams directly; do not weaken PS policies.
  if(-not (Test-Path -LiteralPath $gcloud -PathType Leaf)){throw 'gcloud executable is unavailable'}
  $parts=@($gcloud)+$Arguments
  foreach($part in $parts) {
    # cmd.exe is needed for gcloud.cmd. Quote each argument and reject shell
    # expansion/metacharacters rather than composing executable input.
    if($null -eq $part -or $part -match '["%!\r\n&|<>^]'){throw 'Unsupported gcloud argument or executable path'}
  }
  $quoted=@($parts | ForEach-Object {'"'+$_+'"'})
  $start=New-Object System.Diagnostics.ProcessStartInfo
  $start.FileName=Join-Path $env:SystemRoot 'System32\cmd.exe'
  $start.Arguments='/d /v:off /s /c "'+($quoted -join ' ')+'"'
  $start.UseShellExecute=$false
  $start.CreateNoWindow=$true
  $start.RedirectStandardOutput=$true
  $start.RedirectStandardError=$true
  $start.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
  $start.StandardErrorEncoding=[Text.UTF8Encoding]::new($false)
  $process=New-Object System.Diagnostics.Process
  $process.StartInfo=$start
  try {
    if(-not $process.Start()){throw 'Process start failed'}
    # Drain concurrently so either stream cannot fill its pipe and deadlock.
    $stdoutTask=$process.StandardOutput.ReadToEndAsync()
    $stderrTask=$process.StandardError.ReadToEndAsync()
    if(-not $process.WaitForExit(60000)) {
      try{$process.Kill()}catch{}
      throw 'Process timeout'
    }
    $result=[pscustomobject]@{ExitCode=$process.ExitCode;StdOut=$stdoutTask.GetAwaiter().GetResult();StdErr=$stderrTask.GetAwaiter().GetResult()}
  } catch {throw 'gcloud could not start or finish; no cloud settings changed'}
  finally {$process.Dispose()}
  if($result.ExitCode -ne 0){throw ('gcloud failed (exit code '+$result.ExitCode+'); no cloud settings changed')}
  return $result
}
function Read-GcloudJson([string[]]$Arguments) {
  $result=Invoke-GcloudCapture ($Arguments+@('--project=hucares-staging','--format=json','--quiet','--verbosity=error','--no-log-http'))
  try{return ($result.StdOut | ConvertFrom-Json -ErrorAction Stop)}
  catch{throw 'Staging metadata response was invalid; no cloud settings changed'}
}
# Local CLI metadata first, before token refresh/network. No credential dump.
$impResult=Invoke-GcloudCapture @('config','get-value','auth/impersonate_service_account')
$imp=$impResult.StdOut.Trim()
# gcloud may prepend a benign configuration banner on stderr. Ignore only this
# exact metadata format; blank/unknown output and actual impersonation fail shut.
$impErrors=@($impResult.StdErr -split '\r?\n' | ForEach-Object {$_.Trim()} | Where-Object {$_ -and $_ -cnotmatch '^Your active configuration is: \[[a-z][a-z0-9-]*\]$'})
if(-not ($imp -ceq '(unset)' -or (-not $imp -and $impErrors.Count -eq 1 -and $impErrors[0] -ceq '(unset)'))) {throw 'Implicit impersonation is not allowed or its absence could not be confirmed'}
$active=(Invoke-GcloudCapture @('auth','list','--filter=status:ACTIVE','--format=value(account)')).StdOut.Trim()
if(-not $active -or $active -match 'gserviceaccount.com$' -or $active -match '[\r\n]'){throw 'An authenticated operator user is required'}
$info=Read-GcloudJson @('projects','describe',$project)
if($info.projectId -ne $project){throw 'Project metadata mismatch'}
$database=Read-GcloudJson @('firestore','databases','describe','--database=(default)')
if($database.name -ne 'projects/hucares-staging/databases/(default)' -or $database.type -ne 'FIRESTORE_NATIVE'){throw 'Only the staging Native default database is allowed'}
foreach($account in @($reader,$writer)) {
  $sa=Read-GcloudJson @('iam','service-accounts','describe',$account)
  if($sa.email -ne $account -or $sa.disabled){throw 'Expected enabled staging service account missing'}
}
$policy=Read-GcloudJson @('projects','get-iam-policy',$project)
$readerRoles=@($policy.bindings | Where-Object {$_.members -contains "serviceAccount:$reader"} | ForEach-Object {$_.role})
$writerRoles=@($policy.bindings | Where-Object {$_.members -contains "serviceAccount:$writer"} | ForEach-Object {$_.role})
if($readerRoles -notcontains 'roles/datastore.viewer' -or @($readerRoles | Where-Object {$_ -notin @('roles/datastore.viewer','roles/serviceusage.serviceUsageConsumer')}).Count){throw 'Review reader direct IAM grants before the negative probe'}
$custom=@($writerRoles | Where-Object {$_.StartsWith('projects/hucares-staging/roles/')})
if($custom.Count -ne 1 -or @($writerRoles | Where-Object {$_ -ne $custom[0] -and $_ -ne 'roles/serviceusage.serviceUsageConsumer'}).Count){throw 'Expected one dedicated writer custom role; review additional grants'}
$role=Read-GcloudJson @('iam','roles','describe',($custom[0].Split('/')[-1]))
$missingPermissions=@(@('datastore.databases.get','datastore.entities.get','datastore.entities.list','datastore.entities.create','datastore.entities.update') | Where-Object {$role.includedPermissions -notcontains $_})
if($missingPermissions.Count){throw ('Writer custom role is missing transaction permissions: '+($missingPermissions -join ', '))}
$enabled=Read-GcloudJson @('services','list','--enabled')
$apiNames=@($enabled | ForEach-Object {$_.config.name})
$missingApis=@(@('firestore.googleapis.com','iamcredentials.googleapis.com','identitytoolkit.googleapis.com') | Where-Object {$apiNames -notcontains $_})
if($missingApis.Count){throw ('Required staging APIs are not enabled: '+($missingApis -join ', '))}
$indexes=@(Read-GcloudJson @('firestore','indexes','composite','list','--database=(default)') | Where-Object {$null -ne $_})
# OAuth remains in RAM; never print tokens, requests, raw responses or accounts.
$operatorResult=Invoke-GcloudCapture @('auth','print-access-token','--project=hucares-staging','--quiet','--verbosity=error','--no-log-http')
$operatorToken=$operatorResult.StdOut.Trim()
$operatorResult=$null
if(-not $operatorToken -or $operatorToken -match '[\r\n]'){throw 'Operator authentication failed'}
try {
  $auth=Invoke-RestMethod -Method Get -Uri 'https://identitytoolkit.googleapis.com/admin/v2/projects/hucares-staging/config' -Headers @{Authorization="Bearer $operatorToken";'x-goog-user-project'='hucares-staging'}
  if($auth.signIn.email.enabled -ne $true){throw 'Email/Password authentication is not enabled'}
  $keyVerified=$false
  $keyHash=$null
  if($env:STAGING_AUTH_API_KEY) {
    $lookup=Invoke-RestMethod -Method Get -Uri ('https://apikeys.googleapis.com/v2/keys:lookupKey?keyString='+[uri]::EscapeDataString($env:STAGING_AUTH_API_KEY)) -Headers @{Authorization="Bearer $operatorToken";'x-goog-user-project'='hucares-staging'}
    if($lookup.parent -ne "projects/$($info.projectNumber)/locations/global"){throw 'Firebase Auth API key belongs to another project'}
    $keyVerified=$true
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$keyHash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($env:STAGING_AUTH_API_KEY)))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
  }
} catch {throw 'Staging Auth/API-key metadata check failed; inspect Console permissions/settings without logging credentials'}
finally {$operatorToken=$null}
$report=@{
  project=$project;database='(default)';reader=$reader;writer=$writer;checkedAt=[DateTime]::UtcNow.ToString('o');
  iamChecked=$true;apisChecked=$true;indexesChecked=$true;authEmailPasswordEnabled=$true;
  authApiKeyProjectVerified=$keyVerified;authApiKeySha256=$keyHash;
  cleanupDeleteAllowed=($role.includedPermissions -contains 'datastore.entities.delete');
  compositeIndexCount=$indexes.Count;effectiveInheritedIamVerified=$false
}
$report | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
Write-Output 'STAGING_PREFLIGHT_PASSED (metadata only; no IAM, Rules, index or data writes)'
Write-Output ('Composite indexes listed: '+$indexes.Count+'; query coverage still requires actual queries')
