# Local tests only: mock HTTP; DPAPI uses generated synthetic memory-only credentials.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'staging_auth.ps1')
. (Join-Path $PSScriptRoot 'step112b_password_reset.ps1')
$script:passed=0;$script:requests=0
function Check([bool]$Condition,[string]$Code){if(-not $Condition){throw $Code};$script:passed++}
function Reject([scriptblock]$Block,[string]$Code){$rejected=$false;try{& $Block | Out-Null}catch{$rejected=$true};Check $rejected $Code}
function Invoke-RestMethod {
  param($Uri,$Method,$Headers,$Body,$ContentType,$MaximumRedirection,$TimeoutSec,$ErrorAction)
  $script:requests++
  if($script:mockStatus){throw 'SYNTHETIC_HTTP_FAILURE_NO_SECRET'}
  return [pscustomobject]@{localId='QYsLYnYy0kZKbkGGRVFVIUcyGxs1'}
}
Check ((ConvertTo-Step112BCanonicalJson ([pscustomobject]@{z=2;a=[pscustomobject]@{b=1;a='x'}})) -ceq (ConvertTo-Step112BCanonicalJson ([pscustomobject]@{a=[pscustomobject]@{a='x';b=1};z=2}))) 'ROLE_DIGEST_FIELD_ORDER_INDEPENDENT'
$m=[pscustomobject]@{project='hucares-staging';database='(default)';runId='stg112b-20261126-1234567890';identities=[pscustomobject]@{adminUid='QYsLYnYy0kZKbkGGRVFVIUcyGxs1';residentUid='vF4DxoIpCTa1ih7nnRyz7iJyGOr2'}}
Assert-Step112BResetScope $m;Check $true 'VALID_SCOPE'
$m.project='bitchat-android-disaster-app';Reject {Assert-Step112BResetScope $m} 'PRODUCTION_MUST_REJECT';$m.project='hucares-staging'
$m.database='unknown';Reject {Assert-Step112BResetScope $m} 'DATABASE_MUST_REJECT';$m.database='(default)'
$m.identities.adminUid='unapproved';Reject {Assert-Step112BResetScope $m} 'UID_MUST_REJECT';$m.identities.adminUid='QYsLYnYy0kZKbkGGRVFVIUcyGxs1'
$secret=ConvertTo-SecureString ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
$c=[pscredential]::new('staging-admin@example.com',$secret)
$b=New-Step112BPasswordBody $m $m.identities.adminUid $c
Check ($b.targetProjectId -ceq 'hucares-staging' -and $b.localId -ceq $m.identities.adminUid -and $b.Keys.Count -eq 4 -and -not $b.returnSecureToken) 'BODY_CONTRACT'
Reject {New-Step112BPasswordBody $m $m.identities.residentUid $c} 'EMAIL_UID_BINDING'
$wrong=[pscredential]::new('unapproved@example.com',$secret);Reject {New-Step112BPasswordBody $m $m.identities.adminUid $wrong} 'UNAPPROVED_ACCOUNT'
$env:STEP112B_RESET_OPERATOR_TOKEN='synthetic-local-only-not-a-token'
$null=Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId' 'POST' $b
Check ($script:requests -eq 1) 'MOCK_ONLY_ONE_AUTH_UPDATE'
Reject {Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/projects/bitchat-android-disaster-app/accounts:lookup' 'POST' $b} 'NO_FORMAL_ENDPOINT'
Reject {Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:signUp' 'POST' $b} 'NO_ACCOUNT_CREATE'
Reject {Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:delete' 'POST' $b} 'NO_ACCOUNT_DELETE'
$b.customAttributes='{}';Reject {Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId' 'POST' $b} 'NO_ROLE_UPDATE';$b.Remove('customAttributes')
$b.targetProjectId='unknown';Reject {Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId' 'POST' $b} 'NO_OTHER_PROJECT';$b.targetProjectId='hucares-staging'
Check ($script:requests -eq 1) 'INVALID_REQUESTS_ZERO_NETWORK'
$script:mockStatus=$true
try{Invoke-Step112BResetHttp 'identitytoolkit.googleapis.com/v1/accounts:update?fields=localId' 'POST' $b | Out-Null;throw 'EXPECTED_ERROR'}catch{Check ($_.Exception.Message -ceq 'STAGING_RESET_HTTP_0_RAW_SUPPRESSED_NO_IAM_CHANGES') 'ERROR_SANITIZED'}
$directory=New-Step112BPrivateDirectory $env:TEMP
$file=Join-Path $directory 'synthetic.credential.clixml'
try {
  $c | Export-Clixml -LiteralPath $file -Encoding UTF8
  $roundtrip=Import-Clixml -LiteralPath $file
  Check ($roundtrip -is [pscredential] -and $roundtrip.UserName -ceq $c.UserName -and $roundtrip.GetNetworkCredential().Password -ceq $c.GetNetworkCredential().Password) 'DPAPI_RESTORE'
  Check (-not [IO.File]::ReadAllText($file).Contains($c.GetNetworkCredential().Password)) 'NO_PLAINTEXT_FILE'
  $acl=Get-Acl -LiteralPath $directory
  Check ($acl.AreAccessRulesProtected -and @($acl.Access).Count -eq 1) 'PRIVATE_ACL'
} finally {
  $roundtrip=$null;$b=$null;$c=$null;$secret.Dispose();$env:STEP112B_RESET_OPERATOR_TOKEN=$null
  # Only the fresh file created by this test; no recursive delete, credentials or user files touched.
  [IO.File]::Delete($file);[IO.Directory]::Delete($directory,$false)
}
Write-Host ('STEP112B_RESET_LOCAL_TESTS_PASSED: '+$script:passed+'; real cloud requests: 0')
