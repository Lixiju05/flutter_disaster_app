# 共用 Firestore Reader／Writer 授權（第四階段）

> 第五階段：新增 Firebase 管理員模式會透過本 factory 建立獨立 reader，沿用既有 impersonated reader ADC；SQLite 模式下舊 Readers 的初始化保持原樣。Auth 公鑰／accounts:lookup 使用獨立 HTTP client，不將 writer 或 reader 的 OAuth Token 當成 Firebase ID Token。Writer 仍關閉；詳見 [第五階段](firebase_business_phase5.md)。

## 狀態與本次唯讀檢查

2026-11-22，本機隔離分支完成程式與 Mock 測試；**尚未執行真實 writer token 取得或雲端寫入驗收**。Emulator 不驗證 IAM。

- gcloud CLI 593.0.0 可用，但不在 PATH；位置是 `%LOCALAPPDATA%\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd`。
- gcloud 登入的是使用者，專案 IAM 中有直接 Owner 角色；gcloud impersonation 設定未設定。
- 現有 Windows 預設 ADC 為 `impersonated_service_account`，目標是 `hucares-firestore-reader@bitchat-android-disaster-app.iam.gserviceaccount.com`，來源是 authorized_user。未輸出或變更其內容。
- reader 有 `roles/datastore.viewer`；目前登入使用者在 reader 上有 `roles/iam.serviceAccountTokenCreator`。
- 可唯讀查看專案 IAM、service accounts 與複合索引。目前列出的三個 service accounts 中沒有專用管理端 writer；**不使用 Firebase Admin SDK agent 取代它**。
- 只查到 `(default)` 原生 Firestore database，複合索引清單為 0。IAM Credentials API 未出現在此專案已啟用清單，不能據此推定之前 reader 驗收失敗；API 消費／配額專案仍須核對。
- 可見其他專案不代表有核准的測試專案；本次沒有選用或變更它們。

上述是當次讀取結果，正式驗收前應重新確認；沒有建立 service account、調整 IAM／Rules／ADC，沒有查詢居民文件或操作正式 SQLite。

## 共用基礎與身分隔離

`lib/services/firebase/firestore_client_factory.dart` 提供 `FirestoreClientFactory.createWriter()`／`createReader()`，回傳可供 Store 使用的 `http.Client`。

Writer 流程：明確指定的**獨立使用者 ADC** → OAuth refresh → IAM Credentials `generateAccessToken` → 目標 writer service account → Firestore。
來源使用者 Token 只送 OAuth／IAM，Firestore 只收到 writer Token。Token 由 googleapis_auth 記憶體快取與更新，不寫檔、不輸出，不產生 service account key。

Writer 不會自動尋找 ADC、不會沿用 reader 的 impersonated ADC、不會從其巢狀來源憑證升權。僅接受 `authorized_user` 來源，拒絕 service account key、reader ADC、缺少欄位及錯誤配額專案。
這是目前本機開發支援範圍；正式部署的 attached service account／Workload Identity 尚未實作，不能將本機使用者 refresh token 當成長期正式部署方案。

可選的共用 reader 要求 ADC 的 impersonation 目標與設定一致。**既有 Reports、Firebase Users、通知及 SOS 唯讀 ADC 初始化流程未切換**，不影響已驗收的 reader。
Factory 只處理授權與傳輸，不取代各模組的 Session、案件授權、DTO、資料遮罩、交易或 API 契約。

- 固定 HTTPS Firestore host、Project、Database；拒絕其他目的地、路徑穿越及重新導向。
- reader transport 僅允許 GET 和唯讀 POST runQuery／batchGet；writer 為資料操作 client，不具備 IAM／索引／Rules 管理端點。
- 權限邊界仍是 IAM。程式端固定專案不等同 IAM 已限縮至 collection；不要以 Security Rules 代替伺服器 IAM。
- 預設 timeout 20 秒；錯誤採固定代碼，不包含上游回應或憑證。Store 仍負責資料請求逾時、交易回滾及未知 commit 結果的冪等重試。
- 呼叫端必須 close；SOS Store 關閉時釋放 writer 與 reader。

## 環境變數

| 名稱 | 預設／要求 |
|---|---|
| FIRESTORE_WRITER_ENABLED | `false`；停用時 createWriter 不讀取憑證也不連線 |
| FIRESTORE_PROJECT_ID | 啟用 writer 必填，須與 Store 及已設定的 FIREBASE_PROJECT_ID 一致 |
| FIRESTORE_DATABASE_ID | 啟用 writer 必填，例如 `(default)`，須與 Store／共用設定一致 |
| FIRESTORE_READER_SERVICE_ACCOUNT | 啟用 writer 必填，明確宣告 reader 以防身分混用；須屬相同專案 |
| FIRESTORE_WRITER_SERVICE_ACCOUNT | 啟用 writer 必填；不同於 reader，須屬相同專案 |
| FIRESTORE_WRITER_SOURCE_ADC | 啟用 writer 必填，獨立 authorized_user ADC 的絕對路徑，無隱含 fallback |
| FIRESTORE_READER_ADC_FILE | 僅供未來共用 createReader；省略時查 GOOGLE_APPLICATION_CREDENTIALS／Windows APPDATA 預設 ADC |

Writer 開關與 `SOS_ENABLED`、`SOS_WRITES_ENABLED` 都必須經核准後明確開啟。SOS reads／writes 可獨立設定。
`sos_bootstrap.dart` 已接入共用 factory；未提供完整授權設定時拒絕啟動寫入。原有注入介面保留給 Mock／Emulator。
不修改全域 `FIREBASE_READ_ONLY=true`；它繼續約束原有 reader／通知。通知仍應保持 `NOTIFICATIONS_ENABLED=false`。

**目前安全設定（不是寫入啟用指令）：**

```powershell
$env:FIRESTORE_WRITER_ENABLED = 'false'
$env:SOS_WRITES_ENABLED = 'false'
$env:NOTIFICATIONS_ENABLED = 'false'
```

在新測試專案驗收時，SOS、共用 Firebase 與 Firestore factory 的 Project／Database 必須一起改成已核准的測試目標，不能一半指向居民專案。該測試專案也須有自己的 reader／writer 設定。

## 待確認的最小雲端授權

建議先建立獨立測試 Firebase／Google Cloud 專案，再建立 `hucares-firestore-writer`。同專案的第二個 database 仍共用專案 IAM、費用與管理面；若採此方案，須另行驗證 database IAM condition，不能當成與正式資料完全隔離。
以下只是提供操作者審查的命令，**本次未執行**。先確認測試 Project／Database、測試資料、呼叫者，以及費用。不可直接對居民專案執行。

```powershell
$ErrorActionPreference = 'Stop'
$gcloud = Join-Path $env:LOCALAPPDATA 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
$testProject = Read-Host '輸入已核准的獨立測試 Project ID'
if ([string]::IsNullOrWhiteSpace($testProject) -or $testProject -eq 'bitchat-android-disaster-app') {
  throw '此範例只允許另行核准的獨立測試專案'
}
$caller = Read-Host '輸入獲核准的操作使用者 Email（只用於 IAM 綁定）'
$writer = "hucares-firestore-writer@$testProject.iam.gserviceaccount.com"

# 以下都會變更雲端設定，必須先人工確認，逐行執行並檢查 $LASTEXITCODE。
& $gcloud services enable firestore.googleapis.com iamcredentials.googleapis.com --project=$testProject --format=none
if ($LASTEXITCODE -ne 0) { throw 'API 啟用失敗' }
& $gcloud iam service-accounts create hucares-firestore-writer --project=$testProject --display-name='HuCARES backend writer' --format=none
if ($LASTEXITCODE -ne 0) { throw 'Writer 建立失敗；若已存在，請先人工核對，不要重建' }
& $gcloud iam roles create hucaresSosWriter --project=$testProject --title='HuCARES SOS data writer' --stage=GA --permissions=datastore.databases.get,datastore.entities.get,datastore.entities.list,datastore.entities.create,datastore.entities.update --format=none
if ($LASTEXITCODE -ne 0) { throw '角色建立失敗' }
& $gcloud projects add-iam-policy-binding $testProject --member="serviceAccount:$writer" --role="projects/$testProject/roles/hucaresSosWriter" --condition=None --format=none
if ($LASTEXITCODE -ne 0) { throw 'Writer 資料權限綁定失敗' }
& $gcloud iam service-accounts add-iam-policy-binding $writer --project=$testProject --member="user:$caller" --role=roles/iam.serviceAccountTokenCreator --condition=None --format=none
if ($LASTEXITCODE -ne 0) { throw 'Impersonation 權限綁定失敗' }
```

`datastore.databases.get` 用於開始／回滾交易；entities get/list/create/update 支援本階段案件與操作紀錄，不包含 delete、索引或 IAM 管理。後續物資等模組再按必要操作審查擴權，不預先給 Owner。
TokenCreator 應綁在**單一 writer service account**，不在專案層級授予。其預定義角色還有簽章等權限；若組織要求更嚴格，可另核准僅 `iam.serviceAccounts.getAccessToken` 的自訂角色。
`roles/datastore.user` 是較寬的預定義替代角色，包含刪除等能力，不是上述最小權限方案。
若出現 serviceusage.services.use／quota 錯誤，先確認真正消費專案，再審核是否需授予該專案的 Service Usage Consumer；不可直接全專案加 Owner。

Console 操作位置：Google Cloud → APIs & Services（API）、IAM & Admin → Service Accounts（writer 與 impersonation）、IAM → Roles（自訂角色）。Firebase Console 用於確認測試專案與 database；本階段不部署 Rules 或索引。
伺服器 OAuth／IAM 不透過居民端 Security Rules 授權；居民端 sos_events 讀寫 Rules 仍是另一項待驗收工作。

## 獨立來源 ADC：不覆蓋 reader

只有核准後，由操作者在新 PowerShell 視窗執行。這會進行使用者 OAuth 登入，**不會產生 service account 私鑰**，但產生的使用者 ADC 含敏感 refresh token，須位於 Repository 外並限制 NTFS 存取。

```powershell
$ErrorActionPreference = 'Stop'
$gcloud = Join-Path $env:LOCALAPPDATA 'Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd'
$testProject = Read-Host '已核准的測試 Project ID'
$writerProfile = Join-Path $env:LOCALAPPDATA ('hucares-writer-source-' + [guid]::NewGuid().ToString('N'))
$previousCloudSdkConfig = $env:CLOUDSDK_CONFIG
try {
  New-Item -ItemType Directory -Path $writerProfile -ErrorAction Stop | Out-Null
  $env:CLOUDSDK_CONFIG = $writerProfile
  & $gcloud auth application-default login --project=$testProject --scopes=https://www.googleapis.com/auth/cloud-platform --quiet
  if ($LASTEXITCODE -ne 0) { throw '獨立使用者 ADC 登入失敗' }
  $sourceAdc = Join-Path $writerProfile 'application_default_credentials.json'
  if (-not (Test-Path -LiteralPath $sourceAdc -PathType Leaf)) { throw '獨立來源 ADC 未建立' }
  $sourceMetadata = Get-Content -LiteralPath $sourceAdc -Raw | ConvertFrom-Json
  if ($sourceMetadata.type -ne 'authorized_user' -or $sourceMetadata.private_key) { throw '來源類型不符' }
  $sourceMetadata = $null
  $env:FIRESTORE_WRITER_SOURCE_ADC = $sourceAdc
  Write-Host '獨立來源 ADC 已建立；未顯示其內容，writer 仍未啟用。'
} finally {
  $env:CLOUDSDK_CONFIG = $previousCloudSdkConfig
}
```

本機 gcloud 實作會將 ADC 寫在 CLOUDSDK_CONFIG 指定目錄；本程式以明確檔案路徑讀取，不依賴其他 SDK 是否遵循此變數。不要在預設 reader profile 執行 ADC login／revoke／set-quota-project，也不要設定 GOOGLE_APPLICATION_CREDENTIALS 指向 writer 來源。
source ADC 的 quota_project_id 若存在必須等於目標專案；不符時 factory 拒絕，先審查配額設定，不要修改既有 reader ADC。

## 錯誤與後續驗收

| 代碼 | 判讀 |
|---|---|
| FIRESTORE_WRITER_DISABLED | 寫入開關未開，零憑證讀取／網路 |
| FIRESTORE_WRITER_SCOPE_REQUIRED | 缺少明確專案／database |
| FIRESTORE_AUTH_PROJECT_MISMATCH / DATABASE_MISMATCH | 設定或來源配額專案不一致 |
| FIRESTORE_READER_WRITER_MIXED | reader／writer 身分混用 |
| FIRESTORE_CREDENTIAL_SOURCE_UNAVAILABLE | 獨立來源不存在／不可讀／不是 JSON |
| FIRESTORE_SOURCE_IDENTITY_FORBIDDEN | 試圖使用私鑰或 impersonated reader 作為來源 |
| FIRESTORE_IMPERSONATION_DENIED | 授權請求收到 403；需查 API／IAM／組織政策，不代表缺少 JSON 私鑰 |
| FIRESTORE_AUTH_TIMEOUT / NETWORK_ERROR / FAILED | 認證逾時、網路或其他安全化認證錯誤；不輸出原始回應 |
| FIRESTORE_RESOURCE_SCOPE_REJECTED | 傳輸目標超出核准 Project／Database |

目前可驗證：Mock OAuth→IAM→Firestore 身分隔離、更新 token、目的地限制、錯誤遮罩、SOS 接線；本機 Emulator 可驗證案件交易與冪等性。

本次實際結果：完整後端 **371 項通過、0 略過**（包含本機 127.0.0.1:9099 Emulator）；新增 factory Mock 測試 13 項。`dart analyze` 無 error／warning，僅既有 `healthReport.dart` 檔名 info；`git diff --check` 通過。沒有執行正式 Firebase 寫入或 writer impersonation。這些測試不代表雲端 writer IAM 已驗收。
仍須核准後真實驗證：writer IAM token、最小資料權限、配額／API、複合索引、真實 transaction／並行／逾時復原。Emulator 成功不等同這些項目通過。
真實驗收應先在隔離測試入口與測試專案，以合成 sos_events 驗證五支 API，不啟動正式 admin_server.dart、不開啟通知、不使用居民資料；本次不自動啟用任何寫入設定。

## 官方依據

- [Firestore IAM、各 REST 方法權限及伺服器授權](https://firebase.google.com/docs/firestore/security/iam)
- [Service account impersonation](https://docs.cloud.google.com/docs/authentication/use-service-account-impersonation)
- [ADC 與 gcloud 身分不同、預設路徑](https://docs.cloud.google.com/docs/authentication/application-default-credentials)
- [IAM Credentials generateAccessToken](https://docs.cloud.google.com/iam/docs/reference/credentials/rest/v1/projects.serviceAccounts/generateAccessToken)
