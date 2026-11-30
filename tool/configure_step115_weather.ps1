[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
if($env:OS -ne 'Windows_NT'){throw 'WINDOWS_DPAPI_REQUIRED'}
$folder=Join-Path ([Environment]::GetFolderPath('UserProfile')) 'HuCARES_LocalSecrets'
$file=Join-Path $folder 'cwa-step115-final.dpapi.xml'
$cursor=[IO.Path]::GetFullPath($folder)
while($cursor){
 if(Test-Path -LiteralPath $cursor){
  $item=Get-Item -LiteralPath $cursor -Force
  if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'SECRET_PATH_REPARSE_REJECTED'}
 }
 $parent=Split-Path -Parent $cursor
 if($parent -eq $cursor){break};$cursor=$parent
}
if(Test-Path -LiteralPath $file){throw 'CWA_PROTECTED_CONFIG_ALREADY_EXISTS_NO_OVERWRITE'}
$secret=Read-Host '輸入新的 CWA API 授權碼（隱藏輸入，不要貼到對話）' -AsSecureString
if($secret.Length -lt 10 -or $secret.Length -gt 256){throw 'CWA_KEY_LENGTH_INVALID'}
$credential=New-Object Management.Automation.PSCredential('local-cwa-weather',$secret)
try {
 if(-not(Test-Path -LiteralPath $folder)){$null=New-Item -ItemType Directory -Path $folder}
 $credential | Export-Clixml -LiteralPath $file -NoClobber
 Write-Host 'CWA_DPAPI_READY'
 Write-Host '授權碼已由目前 Windows 使用者的 DPAPI 加密，未啟動或停止任何服務。'
} finally {$credential=$null;$secret=$null}
