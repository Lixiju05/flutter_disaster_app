# Windows PowerShell 5.1 only. Dot-source defines functions without cloud operations.
param([switch]$Run,[switch]$Resume)
function Assert-Step112BResetScope($Manifest) {
  if($Manifest.project -cne 'hucares-staging' -or $Manifest.database -cne '(default)' -or
    $Manifest.identities.adminUid -cne 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1' -or
    $Manifest.identities.residentUid -cne 'vF4DxoIpCTa1ih7nnRyz7iJyGOr2' -or
    $Manifest.runId -notmatch '^stg112b-\d{8}-[a-f0-9]{10}$'){throw 'STAGING_RESET_SCOPE_REJECTED'}
}
function Get-Step112BResetAccounts($Manifest) {
  Assert-Step112BResetScope $Manifest
  return @(
    [pscustomobject]@{Role='admin';Uid=$Manifest.identities.adminUid;Email='staging-admin@example.com'},
    [pscustomobject]@{Role='resident';Uid=$Manifest.identities.residentUid;Email='staging-resident@example.com'})
}
function New-Step112BPasswordBody($Manifest,[string]$Uid,[pscredential]$Credential) {
  $accounts=@(Get-Step112BResetAccounts $Manifest)
  $account=@($accounts | Where-Object {$_.Uid -ceq $Uid -and $_.Email -ceq $Credential.UserName})
  if($account.Count -ne 1 -or $Credential.Password.Length -lt 12 -or $Credential.Password.Length -gt 128){throw 'STAGING_RESET_ACCOUNT_OR_PASSWORD_POLICY_REJECTED'}
  # Plaintext exists only in the transient HTTPS request body, never in files/arguments/logs.
  return @{targetProjectId='hucares-staging';localId=$Uid;password=$Credential.GetNetworkCredential().Password;returnSecureToken=$false}
}
function Invoke-Step112BResetHttp([string]$Path,[string]$Method='GET',$Body=$null) {
  $base='projects/hucares-staging'
  $allowed=($Method -eq 'GET' -and ($Path -ceq ('firestore.googleapis.com/v1/'+$base+'/databases/(default)') -or
    $Path -match '^firestore\.googleapis\.com/v1/projects/hucares-staging/databases/\(default\)/documents/(admins|admin_roles|users)/(QYsLYnYy0kZKbkGGRVFVIUcyGxs1|vF4DxoIpCTa1ih7nnRyz7iJyGOr2)$')) -or
    ($Method -eq 'POST' -and $Path -ceq ('identitytoolkit.googleapis.com/v1/'+$base+'/accounts:lookup?fields=users(localId,email,disabled,customAttributes,providerUserInfo(providerId))')) -or
    ($Method -eq 'POST' -and $Path -ceq 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId')
  if(-not $allowed){throw 'STAGING_RESET_ENDPOINT_REJECTED'}
  if($Path -ceq 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId'){
    if(@($Body.Keys).Count -ne 4 -or @($Body.Keys | Where-Object {$_ -cnotin @('targetProjectId','localId','password','returnSecureToken')}).Count -ne 0 -or [string]::IsNullOrEmpty($Body.password) -or $Body.password.Length -lt 12 -or $Body.password.Length -gt 128 -or $Body.targetProjectId -cne 'hucares-staging' -or
      $Body.localId -cnotin @('QYsLYnYy0kZKbkGGRVFVIUcyGxs1','vF4DxoIpCTa1ih7nnRyz7iJyGOr2') -or
      $Body.Keys -ccontains 'email' -or $Body.Keys -ccontains 'customAttributes' -or $Body.returnSecureToken -ne $false){throw 'STAGING_RESET_FIELDS_REJECTED'}
  }
  $json=$null
  try {
    $args=@{Uri=('https://'+$Path);Method=$Method;Headers=@{Authorization=('Bearer '+$env:STEP112B_RESET_OPERATOR_TOKEN);'x-goog-user-project'='hucares-staging'};MaximumRedirection=0;TimeoutSec=30;ErrorAction='Stop'}
    if($null -ne $Body){$json=$Body | ConvertTo-Json -Depth 12 -Compress;$args.ContentType='application/json';$args.Body=[Text.Encoding]::UTF8.GetBytes($json)}
    return Invoke-RestMethod @args
  } catch {
    $status=0
    if($_.Exception.Response){try{$status=[int]$_.Exception.Response.StatusCode}catch{}}
    if($Method -eq 'GET' -and $Path -like 'firestore.googleapis.com/*/documents/*' -and $status -eq 404){return $null}
    throw ('STAGING_RESET_HTTP_'+$status+'_RAW_SUPPRESSED_NO_IAM_CHANGES')
  } finally {$json=$null;$args=$null}
}
function ConvertTo-Step112BCanonicalJson($Value) {
  if($null -eq $Value){return 'null'}
  if($Value -is [string] -or $Value -is [ValueType]){return (ConvertTo-Json -InputObject $Value -Compress)}
  if($Value -is [Collections.IDictionary] -or $Value -is [pscustomobject]){
    $names=[string[]]$(if($Value -is [Collections.IDictionary]){@($Value.Keys)}else{@($Value.PSObject.Properties.Name)})
    [Array]::Sort($names,[StringComparer]::Ordinal)
    $parts=@(foreach($name in $names){(ConvertTo-Json -InputObject $name -Compress)+':'+(ConvertTo-Step112BCanonicalJson $Value.$name)})
    return '{'+($parts -join ',')+'}'
  }
  if($Value -is [Collections.IEnumerable]){return '['+(@(foreach($item in $Value){ConvertTo-Step112BCanonicalJson $item}) -join ',')+']'}
  throw 'STAGING_RESET_CANONICAL_VALUE_REJECTED'
}
function Get-Step112BRoleDigest($Manifest) {
  $snapshots=@()
  foreach($account in @(Get-Step112BResetAccounts $Manifest)){
    foreach($collection in @('admins','admin_roles','users')){
      $path='firestore.googleapis.com/v1/projects/hucares-staging/databases/(default)/documents/'+$collection+'/'+$account.Uid
      $snapshots+=Invoke-Step112BResetHttp $path
    }
  }
  $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Step112BCanonicalJson $snapshots))
  $sha=[Security.Cryptography.SHA256]::Create()
  try{return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose();$bytes=$null;$snapshots=$null}
}
function Assert-Step112BExistingAccount($Account) {
  $lookup=Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/projects/hucares-staging/accounts:lookup?fields=users(localId,email,disabled,customAttributes,providerUserInfo(providerId))' 'POST' @{localId=@($Account.Uid)}
  $users=@($lookup.users)
  if($users.Count -ne 1 -or $users[0].localId -cne $Account.Uid -or $users[0].email -cne $Account.Email -or $users[0].disabled -eq $true -or
    @($users[0].providerUserInfo | Where-Object {$_.providerId -ceq 'password'}).Count -ne 1){throw 'STAGING_RESET_EXISTING_ACCOUNT_MISMATCH'}
  # Only non-password metadata is requested; preserve claims, providers and status.
  return ($users[0] | ConvertTo-Json -Depth 15 -Compress)
}
function New-Step112BPrivateDirectory([string]$Parent) {
  $null=Assert-StagingTokenDirectory $Parent
  $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
  $acl=New-Object Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true,$false);$acl.SetOwner($sid)
  $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,[Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit',[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
  $path=Join-Path $Parent ('passwords-dpapi-'+[guid]::NewGuid().ToString('N'))
  [void][IO.Directory]::CreateDirectory($path,$acl)
  return (Assert-StagingTokenDirectory $path)
}
function Invoke-Step112BPasswordReset([switch]$Resume) {
  $ErrorActionPreference='Stop';$credentials=@{};$receipt=$null;$body=$null
  try {
    if($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion.Major -ne 5){throw 'WINDOWS_POWERSHELL_51_REQUIRED_FOR_THIS_DPAPI_WORKFLOW'}
    if(-not $env:STEP112B_RESET_OPERATOR_TOKEN -or -not $env:STAGING_AUTH_API_KEY){throw 'USE_STEP112B_PASSWORD_RESET_PY_LAUNCHER'}
    $root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    $m=Get-Content -LiteralPath (Join-Path $root 'admin_server\docs\step112b_approved_manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Step112BResetScope $m
    . (Join-Path $PSScriptRoot 'staging_auth.ps1')
    $parent=Join-Path $env:USERPROFILE ('HuCARES_Local\step112b_'+$m.runId)
    $null=Assert-StagingTokenDirectory $parent
    $db=Invoke-Step112BResetHttp 'firestore.googleapis.com/v1/projects/hucares-staging/databases/(default)'
    if($db.name -cne 'projects/hucares-staging/databases/(default)' -or $db.type -cne 'FIRESTORE_NATIVE'){throw 'STAGING_RESET_DATABASE_MISMATCH'}
    $accounts=@(Get-Step112BResetAccounts $m);$before=@{}
    foreach($a in $accounts){$before[$a.Role]=Assert-Step112BExistingAccount $a}
    $rolesBefore=Get-Step112BRoleDigest $m
    if($Resume){
      $receipts=@(Get-ChildItem -LiteralPath $parent -Filter 'passwords-dpapi-*' -Directory | ForEach-Object {Join-Path $_.FullName 'reset_receipt.json'} | Where-Object {Test-Path -LiteralPath $_})
      if($receipts.Count -ne 1){throw 'STAGING_RESET_RESUME_REQUIRES_ONE_EXACT_RECEIPT'}
      $receiptPath=$receipts[0];$directory=Split-Path -Parent $receiptPath
      $null=Assert-StagingTokenDirectory $directory
      if(([IO.File]::GetAttributes($receiptPath) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'STAGING_RESET_RECEIPT_LINK_REJECTED'}
      $receipt=Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if($receipt.project -cne 'hucares-staging' -or $receipt.database -cne '(default)' -or $receipt.runId -cne $m.runId -or @($receipt.accounts).Count -ne 2){throw 'STAGING_RESET_RECEIPT_SCOPE_REJECTED'}
      foreach($a in $accounts){
        $row=@($receipt.accounts | Where-Object {$_.role -ceq $a.Role -and $_.uid -ceq $a.Uid -and $_.status -ceq 'reset_verified'})
        if($row.Count -ne 1){throw 'STAGING_RESET_RESUME_ACCOUNT_NOT_VERIFIED'}
        $path=[IO.Path]::GetFullPath($row[0].credentialFile)
        if($path -cne (Join-Path $directory ($a.Role+'.credential.clixml')) -or ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'STAGING_RESET_CREDENTIAL_PATH_REJECTED'}
        $c=Import-Clixml -LiteralPath $path
        if($c -isnot [pscredential] -or $c.UserName -cne $a.Email -or $c.Password.Length -lt 12){throw 'STAGING_RESET_DPAPI_CREDENTIAL_REJECTED'}
        $credentials[$a.Role]=$c;$c=$null
      }
      if($rolesBefore -cne (Get-Step112BRoleDigest $m)){throw 'STAGING_RESET_ROLES_CHANGED_DURING_RESUME'}
      $receipt | Add-Member -NotePropertyName canonicalRoleDigest -NotePropertyValue $rolesBefore -Force
      $receipt | Add-Member -NotePropertyName resumePasswordUpdates -NotePropertyValue 0 -Force
      $receipt.status='passwords_reset_verified_resume_no_password_changes'
      $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding UTF8
      $env:STEP112B_RESET_OPERATOR_TOKEN=$null
      Write-Host 'STAGING_PASSWORD_RESET_RESUMED: 0 password updates; DPAPI restored locally; roles read-only checked.'
      & (Join-Path $PSScriptRoot 'step112b_auth.ps1') -Credentials $credentials
      if(-not $?){throw 'STAGING_RESET_SUCCEEDED_AUTH_SETUP_INCOMPLETE'}
      return
    }
    if(@(Get-ChildItem -LiteralPath $parent -Filter 'passwords-dpapi-*' -Directory | Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName 'reset_receipt.json')}).Count){throw 'STAGING_RESET_PRIOR_RECEIPT_EXISTS_USE_RESUME_NO_RESET'}
    $directory=New-Step112BPrivateDirectory $parent
    $receiptPath=Join-Path $directory 'reset_receipt.json'
    $receipt=[ordered]@{project='hucares-staging';database='(default)';runId=$m.runId;passwordsPrinted=$false;storage='Windows DPAPI CurrentUser';accounts=@();status='prepared';roleDigestBefore=$rolesBefore}
    foreach($a in $accounts){
      Write-Host ('New password for '+$a.Email+' (12-128 characters; only hucares-staging).')
      $first=Read-Host 'New password' -AsSecureString
      $second=Read-Host 'Confirm new password' -AsSecureString
      try {
        $credential=[pscredential]::new($a.Email,$first)
        if($first.Length -lt 12 -or $first.Length -gt 128 -or $credential.GetNetworkCredential().Password -cne ([pscredential]::new($a.Email,$second)).GetNetworkCredential().Password){throw 'STAGING_RESET_PASSWORD_CONFIRMATION_REJECTED_NO_ACCOUNT_CHANGED'}
        $path=Join-Path $directory ($a.Role+'.credential.clixml')
        if(Test-Path -LiteralPath $path){throw 'STAGING_RESET_STORAGE_ALREADY_EXISTS'}
        $credential | Export-Clixml -LiteralPath $path -Encoding UTF8
        $readback=Import-Clixml -LiteralPath $path
        if($readback -isnot [pscredential] -or $readback.UserName -cne $a.Email -or $readback.GetNetworkCredential().Password -cne $credential.GetNetworkCredential().Password){throw 'STAGING_RESET_DPAPI_ROUNDTRIP_FAILED'}
        $readback=$null;$credentials[$a.Role]=$credential
        $receipt.accounts+=@{role=$a.Role;uid=$a.Uid;credentialFile=$path;status='saved_not_reset'}
      } finally {$second.Dispose();$second=$null;$first=$null;$credential=$null}
    }
    $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding UTF8
    # Both credentials are saved/readable before the first update. Cloud Auth has no cross-user transaction.
    foreach($a in $accounts){
      $null=Assert-Step112BExistingAccount $a
      $body=New-Step112BPasswordBody $m $a.Uid $credentials[$a.Role]
      $reply=Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId' 'POST' $body
      $body=$null
      if($reply.localId -cne $a.Uid){throw 'STAGING_RESET_RESPONSE_UID_MISMATCH'}
      if((Assert-Step112BExistingAccount $a) -cne $before[$a.Role]){throw 'STAGING_RESET_ACCOUNT_METADATA_CHANGED_STOP'}
      ($receipt.accounts | Where-Object {$_.role -ceq $a.Role}).status='reset_verified'
      $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding UTF8
    }
    $rolesAfter=Get-Step112BRoleDigest $m
    if($rolesBefore -cne $rolesAfter){throw 'STAGING_RESET_ROLE_OR_PROFILE_CHANGED_STOP'}
    $receipt.status='passwords_reset_roles_preserved';$receipt.roleDigestAfter=$rolesAfter
    $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding UTF8
    $env:STEP112B_RESET_OPERATOR_TOKEN=$null
    Write-Host 'STAGING_PASSWORDS_RESET: 2 existing accounts; UIDs and roles preserved. No plaintext password printed.'
    Write-Host ('DPAPI receipt (outside Repository): '+$receiptPath)
    # Reuse the secure credentials for fresh ID Tokens; do not ask for the passwords again.
    & (Join-Path $PSScriptRoot 'step112b_auth.ps1') -Credentials $credentials
    if(-not $?){throw 'STAGING_RESET_SUCCEEDED_AUTH_SETUP_INCOMPLETE'}
  } catch {
    $safe=if($_.Exception.Message -match '^[A-Z0-9_]+$'){$_.Exception.Message}else{'STAGING_PASSWORD_RESET_STOPPED_RAW_SUPPRESSED'}
    if($receipt){$receipt.status='stopped_check_per_account_receipt';$receipt | Add-Member -NotePropertyName lastErrorCode -NotePropertyValue $safe -Force;$receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding UTF8}
    Write-Host $safe;exit 1
  } finally {
    $body=$null;$env:STEP112B_RESET_OPERATOR_TOKEN=$null
    foreach($c in $credentials.Values){$c.Password.Dispose()};$credentials.Clear()
  }
}
if($Run){Invoke-Step112BPasswordReset -Resume:$Resume}
