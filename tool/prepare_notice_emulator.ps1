[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$credential=Import-Clixml -LiteralPath (Join-Path $env:TEMP 'hucares-puli-demo\credential.dpapi.xml')
try {
 $auth=Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=synthetic-local-only' -ContentType 'application/json' -Body (@{email=$credential.UserName;password=$credential.GetNetworkCredential().Password;returnSecureToken=$true}|ConvertTo-Json -Compress)
 $login=Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:8086' -ContentType 'application/json' -Body (@{type='login';idToken=$auth.idToken}|ConvertTo-Json -Compress)
 if(!$login.success -or $login.adminUid -ne $auth.localId){throw 'Local administrator verification failed'}
 $claimsPart=$auth.idToken.Split('.')[1].Replace('-','+').Replace('_','/');while($claimsPart.Length % 4){$claimsPart+='='}
 $claims=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($claimsPart))|ConvertFrom-Json
 if($claims.aud -ne 'demo-hucares-sos'){throw 'Local Auth project mismatch'}
 $db='projects/demo-hucares-sos/databases/puli-demo/documents'
 $uri='http://127.0.0.1:9099/v1/'+$db+'/admins/'+[Uri]::EscapeDataString($auth.localId)
 try{$null=Invoke-RestMethod -Method Get -Uri $uri -Headers @{Authorization='Bearer owner'}}catch{
  if([int]$_.Exception.Response.StatusCode -ne 404){throw}
  $write=@{update=@{name=$db+'/admins/'+$auth.localId;fields=@{}};currentDocument=@{exists=$false}}
  $null=Invoke-RestMethod -Method Post -Uri ('http://127.0.0.1:9099/v1/'+$db+':commit') -Headers @{Authorization='Bearer owner'} -ContentType 'application/json' -Body (@{writes=@($write)}|ConvertTo-Json -Depth 10 -Compress)
 }
 # Public test-vector seed ONLY. Never reads or creates the official private key.
 $fixture=Get-Content -LiteralPath (Join-Path $root 'test\fixtures\admin_notice_vectors.json') -Raw -Encoding UTF8|ConvertFrom-Json
 $seed=$fixture[0].fields.'admin Ed25519 seed'
 $folder=Join-Path $env:TEMP 'hucares-notice-emulator';$null=New-Item -ItemType Directory -Path $folder -Force
 $keyFile=Join-Path $folder 'public-vector-test-only.key'
 if(!(Test-Path -LiteralPath $keyFile)){[IO.File]::WriteAllText($keyFile,$seed+[Environment]::NewLine,(New-Object Text.UTF8Encoding($false)))}
 Write-Host 'Local puli-demo notice role ready; official Firebase unchanged.'
 Write-Host ('Public TEST-ONLY key file (select in 8091): '+$keyFile)
}finally{Remove-Variable credential,auth,login,claims,claimsPart,fixture,seed -ErrorAction SilentlyContinue}
