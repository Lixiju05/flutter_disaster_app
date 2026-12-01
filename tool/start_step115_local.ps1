[CmdletBinding()]
param([ValidateSet('Backend','Flutter')][string]$Mode='Backend',[switch]$ConfigureWeather,[switch]$UseSavedWeather)
$ErrorActionPreference='Stop'
if(($ConfigureWeather -or $UseSavedWeather) -and $Mode -ne 'Backend'){throw 'WEATHER_BACKEND_ONLY'}
if($ConfigureWeather -and $UseSavedWeather){throw 'WEATHER_INPUT_MODE_CONFLICT'}
if($UseSavedWeather){
 $file=Join-Path ([Environment]::GetFolderPath('UserProfile')) 'HuCARES_LocalSecrets\cwa-step115-final.dpapi.xml'
 $cursor=$file
 while($cursor){
  if(Test-Path -LiteralPath $cursor){if(((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'SECRET_PATH_REPARSE_REJECTED'}}
  $parent=Split-Path -Parent $cursor;if($parent -eq $cursor){break};$cursor=$parent
 }
 try{$credential=Import-Clixml -LiteralPath $file;if($credential.UserName -ne 'local-cwa-weather'){throw 'wrong type'};$env:CWA_API_KEY=$credential.GetNetworkCredential().Password}
 catch{throw 'LOCAL_WEATHER_CREDENTIAL_UNAVAILABLE'}
}
# This wrapper only affects its own process. Never reads ADC or cloud credentials.
Remove-Item Env:GOOGLE_APPLICATION_CREDENTIALS -ErrorAction SilentlyContinue
if($ConfigureWeather -and $Mode -eq 'Backend') {
 $secret=Read-Host 'CWA backend API key (not echoed or saved)' -AsSecureString
 $credential=New-Object Management.Automation.PSCredential('local-weather',$secret)
 $env:CWA_API_KEY=$credential.GetNetworkCredential().Password
 $env:CWA_WEATHER_ENABLED='true'
}
try {
 if($UseSavedWeather){ & python (Join-Path $PSScriptRoot 'start_step115_local.py') backend --weather-from-environment }
 elseif($Mode -eq 'Flutter'){ & python (Join-Path $PSScriptRoot 'start_step115_local.py') flutter }
 else{ & (Join-Path $PSScriptRoot 'start_step91_local.ps1') -Mode $Mode -BackendPort 8089 -WebPort 8094 -SnapshotHandling }
} finally { if($ConfigureWeather -or $UseSavedWeather){Remove-Item Env:CWA_API_KEY -ErrorAction SilentlyContinue;$credential=$null;$secret=$null} }
