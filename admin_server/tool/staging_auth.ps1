# Function library for the explicit staging Auth mode; dot-sourcing does no IO.
function Assert-StagingTokenDirectory([string]$Path) {
  try {
    if(-not [IO.Path]::IsPathRooted($Path)){throw 'invalid'}
    $full=[IO.Path]::GetFullPath($Path)
    if(-not [IO.Directory]::Exists($full)){throw 'invalid'}
    $current=New-Object IO.DirectoryInfo($full)
    while($null -ne $current) {
      if(($current.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'invalid'}
      if([IO.File]::Exists((Join-Path $current.FullName '.git')) -or [IO.Directory]::Exists((Join-Path $current.FullName '.git'))){throw 'invalid'}
      $current=$current.Parent
    }
    return $full
  } catch {throw 'STAGING_TOKEN_STORAGE_REJECTED (existing absolute directory outside Git repositories; no reparse points)'}
}

function Assert-StagingAuthPreflight([string]$Path) {
  try {
    if(-not [IO.Path]::IsPathRooted($Path) -or -not $env:STAGING_AUTH_API_KEY){throw 'invalid'}
    $r=Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $checked=[DateTime]::Parse($r.checkedAt).ToUniversalTime()
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$hash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($env:STAGING_AUTH_API_KEY)))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
    if($r.project -cne 'hucares-staging' -or $r.database -cne '(default)' -or
      $r.reader -cne 'hucares-test-reader@hucares-staging.iam.gserviceaccount.com' -or
      $r.writer -cne 'hucares-test-writer@hucares-staging.iam.gserviceaccount.com' -or
      $r.iamChecked -ne $true -or $r.apisChecked -ne $true -or $r.indexesChecked -ne $true -or
      $r.authEmailPasswordEnabled -ne $true -or $r.authApiKeyProjectVerified -ne $true -or
      $r.authApiKeySha256 -cne $hash -or $checked -gt [DateTime]::UtcNow.AddMinutes(1) -or
      [DateTime]::UtcNow -gt $checked.AddHours(1)){throw 'invalid'}
  } catch {throw 'STAGING_AUTH_PREFLIGHT_REQUIRED (fresh staging report bound to this API Key)'}
}

function Test-StagingAuthUid([object]$Uid) {
  return ($Uid -is [string] -and $Uid.Length -ge 1 -and $Uid.Length -le 128 -and
    $Uid -ceq $Uid.Trim() -and $Uid -notin @('.','..') -and $Uid -notmatch '[/\\\x00-\x1f\x7f-\x9f]')
}

function Read-StagingJwt([string]$Token) {
  try {
    if($Token.Length -gt 16384){throw 'invalid'}
    $parts=$Token.Split('.')
    if($parts.Count -ne 3 -or @($parts | Where-Object {$_ -notmatch '^[A-Za-z0-9_-]+$'}).Count){throw 'invalid'}
    $json=@()
    foreach($part in $parts[0..1]) {
      $value=$part.Replace('-','+').Replace('_','/')
      while(($value.Length % 4) -ne 0){$value+='='}
      $json+=([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($value)) | ConvertFrom-Json -ErrorAction Stop)
    }
    $header=$json[0];$claims=$json[1]
    $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if($header.alg -cne 'RS256' -or -not ($header.kid -is [string]) -or -not $header.kid -or
      $claims.aud -cne 'hucares-staging' -or $claims.iss -cne 'https://securetoken.google.com/hucares-staging' -or
      -not (Test-StagingAuthUid $claims.sub) -or
      @('exp','iat','auth_time' | Where-Object {$claims.$_ -isnot [ValueType] -or [string]$claims.$_ -notmatch '^\d+$'}).Count -gt 0 -or
      [long]$claims.exp -le ($now+60) -or [long]$claims.iat -gt ($now+60) -or
      [long]$claims.exp -le [long]$claims.iat -or [long]$claims.auth_time -gt [long]$claims.iat -or
      ($claims.PSObject.Properties.Name -contains 'user_id' -and $claims.user_id -cne $claims.sub) -or
      $null -ne $claims.firebase.tenant) {throw 'invalid'}
    return $claims
  } catch {throw 'STAGING_AUTH_ID_TOKEN_REJECTED (Firebase ID Token required; not service-account OAuth)'}
}

function Get-StagingLogin([string]$Label,[pscredential]$CredentialOverride=$null) {
  $credential=$null;$body=$null;$reply=$null;$lookup=$null;$token=$null;$claims=$null
  $phase='credential_prompt'
  try {
    $credential=if($null -ne $CredentialOverride){$CredentialOverride}else{Get-Credential -Message ('hucares-staging synthetic '+$Label+' Email/Password (no production account)')}
    if($null -eq $credential -or -not $credential.UserName){throw 'invalid'}
    $phase='request_body'
    $body=@{email=$credential.UserName;password=$credential.GetNetworkCredential().Password;returnSecureToken=$true} | ConvertTo-Json -Compress
    # Fixed HTTPS endpoint, verified Key, no redirects, no response logging.
    $root='https://identitytoolkit.googleapis.com/v1/accounts:'
    $key=[uri]::EscapeDataString($env:STAGING_AUTH_API_KEY)
    $phase='sign_in'
    $reply=Invoke-RestMethod -Method Post -ContentType 'application/json' -Uri ($root+'signInWithPassword?key='+$key) -Body $body -MaximumRedirection 0 -TimeoutSec 20 -ErrorAction Stop
    $token=[string]$reply.idToken
    $phase='id_token'
    $claims=Read-StagingJwt $token
    if($reply.localId -cne $claims.sub){throw 'invalid'}
    # Firebase verifies the ID Token server-side. This is not just JWT decoding.
    $phase='account_lookup'
    $lookup=Invoke-RestMethod -Method Post -ContentType 'application/json' -Uri ($root+'lookup?key='+$key) -Body (@{idToken=$token} | ConvertTo-Json -Compress) -MaximumRedirection 0 -TimeoutSec 20 -ErrorAction Stop
    $users=@($lookup.users)
    if($users.Count -ne 1 -or $users[0].localId -cne $claims.sub -or $users[0].disabled -eq $true -or
      [string]$users[0].validSince -notmatch '^\d+$' -or [long]$claims.auth_time -lt [long]$users[0].validSince){throw 'invalid'}
    # Kept only in calling function memory. Never write the refreshToken.
    return [pscustomobject]@{Uid=[string]$claims.sub;Token=$token;Expires=[long]$claims.exp}
  } catch {
    throw ('STAGING_AUTH_LOGIN_FAILED_'+$Label.ToUpperInvariant()+'_'+$phase.ToUpperInvariant()+' (check staging account, provider, token or network; raw response suppressed)')
  } finally {$credential=$null;$body=$null;$reply=$null;$lookup=$null;$token=$null;$claims=$null}
}

function Initialize-StagingAuth([string]$Preflight,[string]$TokenDirectory,[ValidateSet('both','writer')][string]$Scope='both',[hashtable]$Credentials=@{}) {
  $directory=Assert-StagingTokenDirectory $TokenDirectory
  Assert-StagingAuthPreflight $Preflight
  $admin=$null;$resident=$null;$session=$null;$created=@()
  try {
    $admin=Get-StagingLogin 'admin' $Credentials['admin']
    if($Scope -eq 'both') {
      $resident=Get-StagingLogin 'resident' $Credentials['resident']
      $residentUid=$resident.Uid
    } else {
      $residentUid=$env:STAGING_RESIDENT_UID
      if(-not $residentUid){$residentUid=Read-Host 'staging synthetic resident UID from Console (Writer needs UID, not resident Token)'}
    }
    if(-not (Test-StagingAuthUid $residentUid) -or $admin.Uid -ceq $residentUid){throw 'STAGING_AUTH_IDENTITIES_REJECTED'}
    # Create a NEW private directory; never weaken ACLs or overwrite token files.
    $session=Join-Path $directory ('staging-auth-'+[guid]::NewGuid().ToString('N'))
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner($sid)
    $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::FullControl,
      [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit',[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
    $acl.AddAccessRule($rule)
    [void][IO.Directory]::CreateDirectory($session,$acl)
    $paths=@{}
    foreach($role in @('ADMIN','RESIDENT')) {
      $account=if($role -eq 'ADMIN'){$admin}else{$resident}
      if($null -eq $account){continue}
      $path=Join-Path $session ($role.ToLowerInvariant()+'-id-token.txt')
      $file=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
      $created+=$path
      try{$bytes=[Text.Encoding]::UTF8.GetBytes($account.Token);$file.Write($bytes,0,$bytes.Length)}finally{$file.Dispose();$bytes=$null}
      $paths[$role]=$path
    }
    # Publish state only once both requested logins and local storage succeed.
    $env:STAGING_ADMIN_UID=$admin.Uid
    $env:STAGING_RESIDENT_UID=$residentUid
    $env:STAGING_ADMIN_TOKEN_FILE=$paths['ADMIN']
    if($Scope -eq 'both'){$env:STAGING_RESIDENT_TOKEN_FILE=$paths['RESIDENT']}
    $env:STAGING_PREFLIGHT_FILE=$Preflight
    Write-Host ('STAGING_AUTH_READY (accounts verified: '+$(if($Scope -eq 'both'){2}else{1})+'; Firestore writes: 0; tokens stored privately outside Repository)')
    Write-Host 'Admin authorization is NOT granted by login; admin_roles/profile require separate approval.'
  } catch {
    # Only files created by this call; never existing credentials or cloud data.
    foreach($path in $created){[IO.File]::Delete($path)}
    if($session -and [IO.Directory]::Exists($session)){[IO.Directory]::Delete($session,$false)}
    if($_.Exception.Message -match '^STAGING_'){throw $_.Exception.Message}
    throw 'STAGING_AUTH_SETUP_FAILED (no secrets disclosed; no role/profile writes)'
  } finally {$admin=$null;$resident=$null}
}
