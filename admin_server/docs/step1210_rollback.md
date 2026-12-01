# STEP12.10｜正式業務回滾（保留，未執行）

固定範圍：bitchat-android-disaster-app/(default)、hucares-admin站台、hucares-admin-production-business服務。先停gate，再恢復Reader Hosting，再移除單一服務的allUsers。不要反轉庫存、刪稽核或清資料。Reader服務既有revision00003-h4m不變，不需建置。一般回滾不還原較寬鬆的舊Rules。

## PowerShell 5.1精確操作

以下是未執行的回滾指令；只於本人決定回滾時使用。沿用現有有權限的gcloud設定，不重新登入、不輸出Token。若gate身份、approval或Hosting版本不是本輪，停止，避免覆寫別人的新變更。

```powershell
$ErrorActionPreference = 'Stop'
$env:CLOUDSDK_CONFIG = Join-Path $HOME '.config\gcloud-hucares-staging'
$project = 'bitchat-android-disaster-app'
$gcloud = Join-Path $env:LOCALAPPDATA 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
$access = & $gcloud auth print-access-token --project=$project --quiet
if ($LASTEXITCODE -ne 0 -or -not $access) { throw 'ROLLBACK_AUTH_REQUIRED' }
$headers = @{ Authorization = ('Bearer ' + $access.Trim()); 'X-Goog-User-Project' = $project }
$gateName = "projects/$project/databases/(default)/documents/admin_deployment_policies/production-writer"
$gateUrl = 'https://firestore.googleapis.com/v1/' + $gateName
try {
    $gate = Invoke-RestMethod -Method Get -Uri $gateUrl -Headers $headers
    if ($gate.name -ne $gateName -or
        $gate.fields.approvalId.stringValue -ne 'prod-20261201-evening' -or
        $gate.fields.writerServiceAccount.stringValue -ne "hucares-production-writer@$project.iam.gserviceaccount.com" -or
        $gate.fields.runtimeServiceAccount.stringValue -ne "hucares-prod-business-runtime@$project.iam.gserviceaccount.com") {
        throw 'ROLLBACK_GATE_CHANGED'
    }
    $current = Invoke-RestMethod -Method Get -Uri 'https://firebasehosting.googleapis.com/v1beta1/sites/hucares-admin/releases?pageSize=1' -Headers $headers
    $allowed = @('sites/hucares-admin/versions/1c1f610ae792cc03','sites/hucares-admin/versions/9ca3891a8f443259')
    if ($allowed -notcontains $current.releases[0].version.name) { throw 'ROLLBACK_HOSTING_CHANGED' }
    $body = @{ writes = @(@{
        update = @{ name = $gateName; fields = @{ enabled = @{ booleanValue = $false } } }
        updateMask = @{ fieldPaths = @('enabled') }
        currentDocument = @{ updateTime = $gate.updateTime }
    }) } | ConvertTo-Json -Depth 10
    $null = Invoke-RestMethod -Method Post -Uri "https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:commit" -Headers $headers -ContentType 'application/json' -Body $body
    $check = Invoke-RestMethod -Method Get -Uri $gateUrl -Headers $headers
    if ($check.fields.enabled.booleanValue -ne $false) { throw 'ROLLBACK_GATE_NOT_CLOSED' }
    $oldVersion = 'sites/hucares-admin/versions/9ca3891a8f443259'
    if ($current.releases[0].version.name -ne $oldVersion) {
        $url = 'https://firebasehosting.googleapis.com/v1beta1/sites/hucares-admin/releases?versionName=' + [Uri]::EscapeDataString($oldVersion)
        $null = Invoke-RestMethod -Method Post -Uri $url -Headers $headers -ContentType 'application/json' -Body '{"message":"STEP12.10 rollback to verified Reader"}'
    }
    $verify = Invoke-RestMethod -Method Get -Uri 'https://firebasehosting.googleapis.com/v1beta1/sites/hucares-admin/releases?pageSize=1' -Headers $headers
    if ($verify.releases[0].version.name -ne $oldVersion) { throw 'ROLLBACK_HOSTING_VERIFY_FAILED' }
} finally {
    $access = $null
    $headers = $null
}
& $gcloud run services remove-iam-policy-binding hucares-admin-production-business --region=asia-east1 --project=$project --member=allUsers --role=roles/run.invoker --quiet | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'ROLLBACK_PRIVATE_VERIFY_REQUIRED' }
Write-Output 'READER_RESTORED_BUSINESS_GATE_CLOSED'
```

此步恢復Reader主站及API，並移除新公開入口；不會刪Writer、Secret、版本、型錄或交易。既有單一Secret accessor可保留以利重新驗證，不授新權限。回滾後核對正式與備援站台、未登入API401、StagingReader、8091～8094；不要操作8085。

[Firebase官方release建立API](https://firebase.google.com/docs/reference/hosting/rest/v1beta1/sites.releases/create)以既有FINALIZED versionName建立新的live release；回滾不是重新上傳舊憑證或資料。

## 到期/事故

到期不自動展延，也不保證冷啟動仍可服務；先用備援Reader。若未授權存取出現，先安全關閉gate/移除公開binding，再恢復Reader Hosting；不要等本人執行正式交易來證明故障。若出現他組新release，保留變更、不直接覆蓋，改採獨立關gate並回報。

本輪未修改Rules。若Android相容性事故另需退Rules，仍依step129原備份/差異審查；舊Rules會恢復居民庫存寫權，不能在公開Writer啟用時直接降級。公告Rules/gate不包含在本回滾範圍。
