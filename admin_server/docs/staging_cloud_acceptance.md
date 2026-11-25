# STEP 8：hucares-staging 雲端驗收入口

後續集中檢查、PowerShell 5.1 分模式工具、完整設定需求與更新的安全登入流程，請優先依照 [staging_acceptance_runbook.md](staging_acceptance_runbook.md)。下列原始 CLI 仍保留相同安全限制；不得將舊逐項指令當成已完成雲端驗收。

日期：2026-11-23（Asia/Taipei）。本次只實作及本機測試，沒有執行雲端資料寫入／清理，沒有修改 IAM／Rules／索引。不得把本文件的預期結果當成已完成雲端驗收。

## 1. 入口與安全邊界

`bin/firebase_staging_acceptance.dart` 是獨立 CLI，直接沿用同一 SOS／Supply Service／Store／Firebase Admin Auth，不啟動正式 HttpServer、不初始化 SQLite、不開任何 Port，不操作 8085。沒有修改正式啟動流程，也沒有放寬 Supply 正式 Bootstrap 的 live-write 拒絕。

固定專案 hucares-staging、資料庫 `(default)`、Reader hucares-test-reader、Writer hucares-test-writer。兩份 ADC 必須是上述各自 impersonated_service_account，來源為 authorized_user，不接受私鑰、未知 SA、錯誤 quota project、delegation 或混用；在 OAuth／Firestore／Auth 網路操作前先檢查兩份憑證，使用記憶體快照避免檔案被中途替換。舊 GOOGLE_APPLICATION_CREDENTIALS／正式 reader ADC 不會被用作 fallback 或改寫。

共用 Factory 的 createWriter 原契約不變；新 staging 專用方法只接受固定測試 SA。Reader 平常仍在本機拒絕寫入；專用 reader-denial client **僅**允許一筆帶隨機前綴、exists=false 的 probe，才能實際驗證 IAM403。這不是授予 Reader Writer 身分。若錯誤獲准寫入，立即報失敗並記入清單，不假裝拒絕成功。

每次新計畫產生不可預測 `hucares_staging_<32hex>` 前綴，最多14個預定文件、單次commit最多16筆、每個client最多250請求／80次寫入嘗試。只允許該前綴的 sos_events（及actions）、supply_items、supply_requests、supply_request_handling、supply_operations。users/{核准測試UID} 與 admin_roles/{核准UID} 只能讀，不能由此入口建立或更新。禁止集合掃描、任意文件、其他主機／專案／資料庫與重新導向。

此為 CLI／業務儲存層驗收，不代表管理端 HTTP/CORS、居民 App 或手機端到端已驗收。

## 2. 實際唯讀檢查與阻礙

OAuth／IAM 的 quota project 在已驗證憑證的記憶體快照固定為 hucares-staging，不改ADC檔。操作者需具 staging 的 serviceusage.services.use（必要時人工核准 Service Usage Consumer），不能自動改用正式消費專案。管理面唯讀 HTTP 也明確附相同 quota project。

本次唯讀檢查 hucares-staging：

- Reader 直接角色：roles/datastore.viewer。
- Writer：projects/hucares-staging/roles/hucaresTestWriter，包含 datastore.databases.get、datastore.entities.get/list/create/update，**沒有 delete**。
- Firestore／Identity Toolkit API 已啟用。
- 已啟用清單未見 iamcredentials.googleapis.com、apikeys.googleapis.com。本次未啟用，請先人工核對／核准。此前 gcloud impersonation 成功不證明使用 staging quota project 的新 Client 也已成功。
- 複合索引0。列得出索引不等於 SOS 篩選／Dashboard／使用者查詢已通過正式索引驗收。
- Auth Email/Password 為操作者已確認；程式 preflight 仍會唯讀讀取 Auth config。Auth API Key 歸屬、測試帳號／角色／users 文件與 ADC 檔案路徑尚待操作者提供。

`tool/staging_preflight.ps1` 只用已登入操作者的 gcloud，明確拒絕隱含 SA impersonation，固定測試 project，查詢 IAM、API、SA、Native database、索引及 Auth config。API Keys lookup 用於確認 Auth API Key 的 project number。沒有任何 enable/create/add-iam/deploy 動作。
報告有效一小時；直接 IAM 不包含所有群組／祖先繼承，因此 Reader IAM 負向測試仍不可省略。查詢失敗不產生通過報告。

## 3. 人工準備（本輪未執行）

1. Google Cloud APIs & Services：核對／核准啟用 **IAM Service Account Credentials API** 及 **API Keys API**；不動正式專案。
2. 測試 Reader／Writer impersonation 已成功，但仍需兩份獨立 ADC 檔；若僅測過 gcloud print-access-token，不代表已建立 ADC。需要時在各自全新 CLOUDSDK_CONFIG 目錄執行 application-default login --impersonate-service-account，**不要在預設正式 reader profile 執行 login/revoke/set-quota-project**。ADC 是含 refresh token 的敏感檔，不是 SA 私鑰；放 Repository 外、限制 NTFS 存取。
3. Firebase Console → Authentication：建立專用合成 admin、resident 帳號。管理員與一般居民 UID 必須不同，不用正式帳號。
4. Firestore Console：人工建立 admin_roles/{測試admin UID}，schemaVersion=1、role="admin"、enabled=true、permissions 為下列陣列。建立 users/{測試resident UID}，至少 name="Staging synthetic resident"；此文件不得從正式資料複製。不要為 resident 建立 admin_roles。

```json
["users.read","health.read","sos.read","sos.write","dashboard.read","supply.read","supply.requests.write","inventory.write"]
```

5. 由 Firebase Console 取得測試專案的 Web API Key。這不是管理員授權；仍需簽章、帳號與角色驗證。
6. Rules 必須在測試專案人工審查合併：居民可讀自己的測試 SOS，不能寫 handling／管理紀錄／實際庫存，也不能取得管理員權限。不得直接把測試 Rules 複製部署至正式環境。本入口不部署 Rules。
7. Writer 自訂角色不含 delete，清理預設拒絕。可由操作者按清單在 Console 處理；若要使用 cleanup 命令，需**另行核准**同一測試 Writer 的 delete 能力、重做 preflight。不要為方便清理直接改成 Owner，程式不自動調 IAM。

## 4. 可複製 PowerShell：設定與離線計畫

在**新 PowerShell 視窗**操作；下方命令供下一次人工核准後使用，本輪未執行。所有秘密只進入記憶體／受限本機檔案，不印 Token 或密碼。

```powershell
$ErrorActionPreference='Stop'
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117\admin_server'
$dart=Join-Path $env:USERPROFILE 'Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'
$env:STAGING_APPROVED_PROJECT='hucares-staging'
$env:STAGING_DATABASE_ID='(default)'
$env:STAGING_READER_SERVICE_ACCOUNT='hucares-test-reader@hucares-staging.iam.gserviceaccount.com'
$env:STAGING_WRITER_SERVICE_ACCOUNT='hucares-test-writer@hucares-staging.iam.gserviceaccount.com'
$env:STAGING_READER_ADC=Read-Host '測試 Reader impersonated ADC 絕對路徑'
$env:STAGING_WRITER_ADC=Read-Host '測試 Writer impersonated ADC 絕對路徑'
$env:STAGING_AUTH_API_KEY=Read-Host 'hucares-staging Web API Key（不是服務帳號私鑰）'
# 僅此視窗，避免既有設定誤指正式；全域 READ_ONLY 不改為 false。
foreach($k in @('FIREBASE_PROJECT_ID','FIRESTORE_PROJECT_ID','FIREBASE_ADMIN_PROJECT_ID','SOS_FIREBASE_PROJECT_ID')) {Set-Item "Env:$k" 'hucares-staging'}
foreach($k in @('FIREBASE_DATABASE_ID','FIRESTORE_DATABASE_ID','SOS_FIREBASE_DATABASE_ID')) {Set-Item "Env:$k" '(default)'}
$env:FIRESTORE_READER_SERVICE_ACCOUNT=$env:STAGING_READER_SERVICE_ACCOUNT
$env:FIRESTORE_WRITER_SERVICE_ACCOUNT=$env:STAGING_WRITER_SERVICE_ACCOUNT
$env:FIREBASE_READ_ONLY='true'
$env:NOTIFICATIONS_ENABLED='false'
$env:FIRESTORE_WRITER_ENABLED='false'
$env:SOS_WRITES_ENABLED='false'
$env:SUPPLY_WRITES_ENABLED='false'
Remove-Item Env:FIRESTORE_EMULATOR_HOST,Env:FIREBASE_AUTH_EMULATOR_HOST -ErrorAction SilentlyContinue
$work=Join-Path $env:LOCALAPPDATA ('hucares-staging-acceptance-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$identity=[Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls.exe $work /inheritance:r /grant:r ('{0}:(OI)(CI)F' -f $identity) | Out-Null
if($LASTEXITCODE -ne 0){throw '測試秘密目錄 ACL 設定失敗'}
$manifest=Join-Path $work 'manifest.json'
$preflight=Join-Path $work 'preflight.json'
$env:STAGING_ADMIN_TOKEN_FILE=Join-Path $work 'admin-token.txt'
$env:STAGING_RESIDENT_TOKEN_FILE=Join-Path $work 'resident-token.txt'
function Invoke-Staging([string]$Command,[string[]]$Extra=@()) {
  & $dart run bin/firebase_staging_acceptance.dart $Command --manifest $manifest --preflight $preflight @Extra
  if($LASTEXITCODE -ne 0){throw '驗收失敗，請停止；不要更換操作ID或自動重跑寫入'}
}
Invoke-Staging 'plan'
```

plan 為零網路，只驗證設定／ADC並建立唯一清單。既有 manifest 不覆蓋，未知／正式憑證在取得 Token 前拒絕。

## 5. 人工執行唯讀 preflight、測試登入與 probe

```powershell
# 此步只讀 staging 管理面；不寫任何 Firestore 文件。
& .\tool\staging_preflight.ps1 -ReportPath $preflight
function Save-StagingLogin([string]$TokenPath,[string]$Label) {
  $credential=Get-Credential -Message ('只輸入 hucares-staging '+$Label+' 測試帳密')
  $body=@{email=$credential.UserName;password=$credential.GetNetworkCredential().Password;returnSecureToken=$true} | ConvertTo-Json
  try {
    $reply=Invoke-RestMethod -Method Post -ContentType 'application/json' -Uri ('https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key='+[uri]::EscapeDataString($env:STAGING_AUTH_API_KEY)) -Body $body
    [IO.File]::WriteAllText($TokenPath,[string]$reply.idToken,[Text.UTF8Encoding]::new($false))
    return [string]$reply.localId
  } catch {throw '測試登入失敗；請核對測試帳號、API Key及Provider，不輸出回應或密碼'}
  finally {$credential=$null;$body=$null;$reply=$null}
}
# API Key 歸屬必須先由 preflight 確認；不使用正式 Auth。
$checked=Get-Content -LiteralPath $preflight -Raw | ConvertFrom-Json
if($checked.project -ne 'hucares-staging' -or !$checked.authApiKeyProjectVerified){throw 'API Key 尚未通過測試專案驗證'}
$env:STAGING_ADMIN_UID=Save-StagingLogin $env:STAGING_ADMIN_TOKEN_FILE 'admin'
$env:STAGING_RESIDENT_UID=Save-StagingLogin $env:STAGING_RESIDENT_TOKEN_FILE 'resident'
Invoke-Staging 'probe'
```

probe 預期 read_ok／HTTP200／identity=reader；剛建計畫可能 documentsRead=0，Writer 測試後應為1。0不是讀到一筆資料，也不代表手機端到端成功。沒有 Mock 位址或自動 fallback。
preflight 超過一小時時，把 `$preflight` 改成 `$work` 下**新的** .json 路徑，再執行 script；不要改報告時間或跳過失敗。

## 6. 分開核准的寫入／Rules／清理命令

以下不是本輪允許自動執行的步驟。請先檢查測試 manifest，逐項人工核准。

```powershell
# A. 可能實際建立一筆 probe：若 Reader IAM 配錯竟獲准，報失敗並記錄該筆。
Invoke-Staging 'reader-denial' @('--confirm-write','hucares-staging')
# B. 小量 Writer 交易；只能對這一份 plan 執行一次，不自動恢復失敗／中斷計畫。
Invoke-Staging 'writer-test' @('--confirm-write','hucares-staging')
Invoke-Staging 'probe'
# C. 以居民 Firebase ID Token 測 Rules；與 OAuth/IAM 是不同驗收。
# 會嘗試3項應被拒絕的欄位更新；若 Rules 錯誤允許，測試資料可能改變，立即報失敗。
Invoke-Staging 'rules-test' @('--confirm-write','hucares-staging')
```

Writer 驗證：SOS pending→processing→completed、同 ID replay、版本409；物資新增申請、A模式開始／完成不變庫存／居民狀態／累計量；獨立入庫與出庫只扣／加一次；SOS及庫存第二筆寫入故意碰撞既有紀錄，確認交易未部分更新。基準庫存5→A模式仍5→入庫3→出庫2=6。完成只是管理員記錄，不表示線上配送驗證。

Rules 命令只驗證自己的 SOS 可讀、不能寫 SOS handling／管理端申請 handling／庫存，不宣稱已涵蓋跨居民讀取、所有居民提交欄位或藍牙手機流程。若保護寫入意外成功，更新該筆清單版本並失敗，不自行修 Rules 或默默復原。

```powershell
# D. 必須另行人工確認；目前 Writer無delete，所以預設會拒絕，沒有自動提權。
$run=(Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).runId
$confirm=Read-Host '若已另行核准delete，請逐字輸入本次manifest的runId確認清理'
if($confirm -cne $run){throw '未確認清理'}
Invoke-Staging 'cleanup' @('--confirm-cleanup',$confirm)
```

cleanup 只處理 manifest.created（正常成功11筆），拒絕不在預定14路徑中的資料，先逐筆核對 updateTime，再用一個帶版本前置條件的 commit 刪除，之後確認不存在。資料被他人改變／已消失、權限不足或提交結果未確認都停止，不部分假報清理成功，不刪測試 Auth帳號、users或admin_roles。清單保留，不自動刪檔。清理權限或中斷後無法核實的文件需人工按清單處理，禁止清空集合。

## 7. 尚待真實驗收的項目與紀錄

- 本輪只有讀取 IAM／API／索引 metadata；沒有執行上述 cloud reader-denial、writer-test、rules-test、cleanup，也沒有取得真實 Writer client。
- 實際完整雲端 preflight（含Auth config與API Key）、Token/角色、各資料交易、Rules、索引覆蓋與HTTP整合均仍需操作者驗收。
- 此入口嚴格限制文件範圍，不提供全庫 Dashboard／users搜尋命令；本次只列索引 metadata。既有查詢的真實索引覆蓋仍須下一個核准的唯讀查詢驗收，不能把索引0當成所有查詢可用。
- 每次保留安全摘要、preflight、manifest及執行結果；不要保存 Token／密碼／姓名／GPS 或原始文件到驗收日誌。Token過期重新登入同測試帳號，不能把新的操作ID當成未知commit的解決方法。
- 若程序在提交後意外中斷，manifest.running 或未記錄文件可能需要人工對帳；程式不猜測成功、不自動重跑或清理未記錄文件。

本機新測試：14項Mock／安全防護，1項真正本機 Firestore交易（Auth為Mock，測試專用bridge只連127.0.0.1:9099的demo專案）；PowerShell僅做語法解析。完整後端499項通過、0略過；analyze無error／warning，僅既有healthReport.dart檔名info；格式與git diff --check通過。它們不代表 staging IAM、Rules或手機端到端成功。

本階段新增：bin/firebase_staging_acceptance.dart、lib/services/firebase/staging_acceptance.dart、staging_business_check.dart、tool/staging_preflight.ps1、test/staging_acceptance_test.dart、staging_acceptance_emulator_test.dart、本文件；另修改共用 firestore_client_factory.dart，僅增加固定staging的opt-in能力，保留原Reader／Writer方法行為。沒有修改正式後端啟動流程、UI或既有業務狀態機。
