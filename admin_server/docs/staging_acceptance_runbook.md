# STEP 8 完整驗收工具：Windows PowerShell 5.1

STEP 8.18 的安全 Auth 設定、Token 儲存與角色/profile 待核准內容，請優先使用 [staging_auth_setup.md](staging_auth_setup.md) 的 `-Mode auth`。`check` 現在預設 `-CheckFor writer`；需要同時檢查後續 Rules Token 時加 `-CheckFor all`。既有模式均不自動執行 Writer、Rules 或 cleanup。

固定 `hucares-staging` / `(default)`；絕不使用正式 `bitchat-android-disaster-app`。不啟動 HttpServer、不開啟 SQLite、不改 ADC。工具不建立帳號、角色、IAM、索引或 Rules。

## 全部入口需求表

| 入口 | 必要本機資料 | 雲端／人工前置條件 | 成功條件及限制 |
|---|---|---|---|
| `check` | 兩份 ADC、固定 scope、manifest、有效 preflight；依目標檢查 Auth 資料：Writer 只需管理員 Token，Rules 只需居民 Token | 不連網；雲端項目列為待驗證 | `locally_ready`、networkRequests=0、cloudSuccessClaimed=false；集中回傳 issues[].setting/code。PowerShell 預設 CheckFor writer；原始 Dart CLI 未指定 --for 時仍檢查 all |
| `plan` | scope、兩份 ADC、尚不存在的絕對 .json 路徑、既有父目錄 | 無 | 本機清單 14 個預定路徑，0 網路；不覆蓋舊清單 |
| `preflight` | scope、gcloud 操作者、沒有隱含 impersonation、新報告路徑 | Project、Native database、SA、直接 IAM、自訂 role、API、索引、Auth config；有 Key 時驗證歸屬 | 管理面唯讀，1 小時有效；不證明繼承 IAM、實際查詢索引覆蓋率或 Rules |
| `probe` | manifest、有效 preflight、Reader ADC | Reader 可讀 database metadata 與指定文件 | read_ok / HTTP200；文件尚未建立時 documentsRead=0 正常 |
| `reader-denial` | 同上及 --confirm-write hucares-staging | Reader 寫入必須遭 IAM 拒絕 | 上游 HTTP403/PERMISSION_DENIED；若權限過大可能真的寫入一筆，立即失敗並記錄，不自動清理 |
| `writer-test` | API Key、兩個不同 UID、管理員 ID Token、planned manifest、有效 preflight、獨立 Writer ADC、明確 write 核准 | 有效管理員 Auth/role/permissions，預先建立的合成居民 users 文件 | SOS、物資 A 模式、獨立出庫、冪等、版本衝突、交易回滾；passed、stockQty=6。正常建立11筆；14是路徑上限 |
| `rules-test` | 居民 ID Token、API Key、兩 UID、writer passed manifest、有效 preflight、獨立 write 核准 | 居民不得有 admin role；測試 Rules 允許讀自己的 SOS，禁止改管理欄位 | ownerRead=true、protectedWritesDenied=3；用居民 ID Token，不用 OAuth。可能意外改測試資料，不能自動執行 |
| `cleanup` | 有效 preflight 且 cleanupDeleteAllowed=true、精確 --confirm-cleanup runId | delete 權限需另外人工核准 | 只刪 manifest.created 內文件，updateTime 前置條件與原子 commit；不刪 Auth/users/admin_roles |

`check` 是**本機設定檢查**，不是宣稱上述雲端條件已通過。Writer、Rules、Cleanup 每次仍重新檢查授權及狀態；不因先前 check 通過就跳過驗證。

## 環境變數及手動準備

| 名稱 | 值 |
|---|---|
| STAGING_APPROVED_PROJECT | hucares-staging |
| STAGING_DATABASE_ID | (default) |
| STAGING_READER_SERVICE_ACCOUNT | hucares-test-reader@hucares-staging.iam.gserviceaccount.com |
| STAGING_WRITER_SERVICE_ACCOUNT | hucares-test-writer@hucares-staging.iam.gserviceaccount.com |
| STAGING_READER_ADC / STAGING_WRITER_ADC | Repository 外兩份不同的絕對路徑，分別 impersonated_service_account；source authorized_user；不接受私鑰、未知或互換 SA、delegates、錯誤 quota project |
| STAGING_AUTH_API_KEY | Console 提供的 staging Web API Key；新增／更換 Key 必須重做 preflight，綁定其 project 與 hash |
| STAGING_ADMIN_UID / STAGING_RESIDENT_UID | 人工核准的兩個不同合成 Firebase Auth 帳號 UID，不是 SQLite ID |
| STAGING_ADMIN_TOKEN_FILE / STAGING_RESIDENT_TOKEN_FILE | Repository 外 ID Token 檔，不是 OAuth access token。檢查 RS256、aud、iss、sub、iat、exp，至少剩60秒；真正簽章、停用／撤銷及角色由既有 Auth Service 驗證 |
| FIREBASE_READ_ONLY | 保持 true |
| FIRESTORE_WRITER_ENABLED / SOS_WRITES_ENABLED / SUPPLY_WRITES_ENABLED / NOTIFICATIONS_ENABLED | false 或未設定；局部 staging factory 能力不等於正式開關 |
| 其他 Project/Database/SA 變數 | 如果已設定，必須與 staging 相符；不自動改動 |
| FIRESTORE_EMULATOR_HOST / FIREBASE_AUTH_EMULATOR_HOST | 雲端 shell 不得存在；Emulator 測試使用另一個 shell |

不依 GOOGLE_APPLICATION_CREDENTIALS 選 Reader/Writer，不改正式 ADC。缺少設定會一次列出名稱，不顯示憑證、Token、UID 或個資。

操作者還需確認：

1. Firebase Auth Email/Password 啟用、兩個合成測試帳號、staging API Key。
2. `admin_roles/{管理員FirebaseUID}`：schemaVersion=1、role="admin"、enabled=true；permissions 陣列至少 `sos.read`, `sos.write`, `supply.read`, `supply.requests.write`, `inventory.write`，不要填入未定義權限。居民不得有啟用的管理員角色。
3. `users/{居民FirebaseUID}` 先由操作者核准建立合成資料；runner 只讀 name，不建立／清除此共用身分。
4. Reader：datastore.viewer；Writer 自訂角色至少 databases.get、entities.get/list/create/update；delete 非 Writer 必要。直接 grants 不代表所有繼承權限已確認。
5. API：Firestore、IAM Credentials、Identity Toolkit；Key lookup 需要 API Keys 管理面與操作者相應唯讀權限，及 staging service usage 配額權限。工具不自動啟用 API。
6. 索引：preflight 只列清單。bounded Writer runner 用文件 GET／交易，**不能證明 Dashboard 聚合及使用者搜尋的雲端索引可用**；依 STEP 7 查詢計畫另外驗收，不得改成全庫掃描。
7. 居民 Rules 必須審核 ownership（測試 SOS 使用 reporterUid），允許讀自己的事件、拒絕修改 handling、申請 handling 文件、inventoryQty；服務帳號 IAM 測試無法證明 Rules 正確。不部署 allow-all。

## 目前 PowerShell 可直接執行

工作目錄 admin_server，沿用已成功的 `$manifest` 與 `$preflight`：

```powershell
# 零網路，先一次列出全部本機缺漏；不會發起任何 Writer/Rules/Cleanup。
& .\tool\staging_acceptance.ps1 -Mode check -Manifest $manifest -Preflight $preflight

# 補上人工核准資料，勿輸出或提交 Git。
$env:STAGING_AUTH_API_KEY = Read-Host 'hucares-staging Web API Key'
$env:STAGING_ADMIN_UID = Read-Host 'staging 合成管理員 Firebase UID'
$env:STAGING_RESIDENT_UID = Read-Host 'staging 合成居民 Firebase UID'
$env:STAGING_ADMIN_TOKEN_FILE = Join-Path (Split-Path -Parent $manifest) 'admin-token.txt'
$env:STAGING_RESIDENT_TOKEN_FILE = Join-Path (Split-Path -Parent $manifest) 'resident-token.txt'

# Key 改變或報告逾時，產生新報告；不要改舊報告或重建既有 manifest。
$preflight = Join-Path (Split-Path -Parent $manifest) ('preflight-' + [guid]::NewGuid().ToString('N') + '.json')
& .\tool\staging_preflight.ps1 -ReportPath $preflight
if (-not $?) { throw 'Preflight 失敗；停止' }
```

安全取得測試 ID Token（只在上述 metadata check 通過後呼叫）：

```powershell
function Save-StagingTestToken([string]$TokenPath,[string]$ExpectedUid,[string]$Label) {
  $report = Get-Content -LiteralPath $preflight -Raw | ConvertFrom-Json
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($env:STAGING_AUTH_API_KEY)))).Replace('-','').ToLowerInvariant() }
  finally { $sha.Dispose() }
  $checked = [DateTime]::Parse($report.checkedAt).ToUniversalTime()
  if ($report.project -cne 'hucares-staging' -or $report.database -cne '(default)' -or
      -not $report.authApiKeyProjectVerified -or $report.authApiKeySha256 -cne $hash -or
      [DateTime]::UtcNow -gt $checked.AddHours(1) -or $checked -gt [DateTime]::UtcNow.AddMinutes(1)) {
    throw '有效 staging API Key preflight 必須先完成'
  }
  if (-not [IO.Path]::IsPathRooted($TokenPath) -or -not $ExpectedUid) { throw 'Token 路徑及測試 UID 必填' }
  $credential = Get-Credential -Message ('只輸入 hucares-staging '+$Label+' 合成測試帳密')
  try {
    $body = @{email=$credential.UserName;password=$credential.GetNetworkCredential().Password;returnSecureToken=$true} | ConvertTo-Json
    $reply = Invoke-RestMethod -Method Post -ContentType 'application/json' -Uri ('https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key='+[uri]::EscapeDataString($env:STAGING_AUTH_API_KEY)) -Body $body
    if ($reply.localId -cne $ExpectedUid -or -not $reply.idToken) { throw '測試身分不符合' }
    [IO.File]::WriteAllText($TokenPath,[string]$reply.idToken,[Text.UTF8Encoding]::new($false))
  } catch { throw 'staging 登入失敗或身分不符；請核對 Console，不輸出原始回應' }
  finally { $credential=$null; $body=$null; $reply=$null }
}
Save-StagingTestToken $env:STAGING_ADMIN_TOKEN_FILE $env:STAGING_ADMIN_UID 'admin'
Save-StagingTestToken $env:STAGING_RESIDENT_TOKEN_FILE $env:STAGING_RESIDENT_UID 'resident'
& .\tool\staging_acceptance.ps1 -Mode check -Manifest $manifest -Preflight $preflight
```

分開選擇模式，不可串成「自動全部寫入」：

```powershell
# 唯讀：沿用既有 manifest，或不存在時 plan；建立新 preflight，再 probe。
$preflight = Join-Path (Split-Path -Parent $manifest) ('preflight-' + [guid]::NewGuid().ToString('N') + '.json')
& .\tool\staging_acceptance.ps1 -Mode readonly -Manifest $manifest -Preflight $preflight

# 另行人工核准 Writer 小量交易後才執行：
& .\tool\staging_acceptance.ps1 -Mode writer -Manifest $manifest -Preflight $preflight -ApproveWriterProject hucares-staging

# Writer passed 且另外核准居民 Rules PATCH 後才執行：
& .\tool\staging_acceptance.ps1 -Mode rules -Manifest $manifest -Preflight $preflight -ApproveRulesProject hucares-staging

# 另外核准 delete 並重做 preflight 後，手動輸入 runId：
$confirmRun = Read-Host '核對 manifest 後輸入本次 runId 確認清理'
& .\tool\staging_acceptance.ps1 -Mode cleanup -Manifest $manifest -Preflight $preflight -ApproveCleanupRunId $confirmRun
```

Reader denial 刻意不包含在 readonly；錯誤 IAM 下可能成功寫入。既有已通過結果不必重跑。日後另行核准時保留原 CLI：`reader-denial --manifest $manifest --preflight $preflight --confirm-write hucares-staging`。

## 失敗處理

- 集中檢查只顯示設定名稱／代碼，沒有設定值或原始上游回應。`locally_ready` 不表示雲端 IAM、帳號角色、索引或 Rules 成功。
- Token 過期／不足60秒：重新安全登入再 check。Key 改變、preflight 過期：新報告路徑重做 preflight。不必重建 planned manifest。
- Writer 失敗／逾時／斷線：不自動重試、不自動 cleanup。先對照 manifest.state/created 與該 run 精確路徑；不能手改回 planned。服務交易可能合法回傳 RETRY_REQUIRED，這不是提交成功；保留 clientRequestId，人工判定後再操作。
- Rules 意外獲准：立即失敗、停止其他 PATCH，只保存本請求可確認的版本供人工處理。未解釋403或API-disabled不算Rules通過。
- Cleanup 無 delete：停止，保留資料。不擴大 IAM、不改成 Owner、不刪除未列入清單的文件。
- Preflight 的 compositeIndexCount 不是索引覆蓋證明；本機 Emulator 無法驗證真實 IAM／Rules 部署／索引與連線權限。

本輪只執行 Mock／本機 Emulator，不執行新的 staging Writer、Rules 或 cleanup。先前使用者回報的雲端 probe 與 Reader403，與本輪本機測試證據分開記錄。

## 本輪實際本機驗證紀錄（2026-11-23）

- Factory、staging scope、集中缺漏檢查、居民 Rules 流程 Mock、PowerShell 工具／preflight：67項通過。
- 本機 Firestore `127.0.0.1:9099` 與 Auth `127.0.0.1:9098`；全後端逐檔回歸 **539項通過、0失敗、0略過**。保留檔內真實並行操作；staging runner 的 Auth 使用 Mock，另有獨立 Auth Emulator 測試，不宣稱等同雲端 Auth。
- 執行命令：`dart test --concurrency 1 --reporter expanded`，僅在測試子程序設定 `SOS_TEST_EMULATOR_HOST=127.0.0.1:9099`、`FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9098`。
- 首次預設跨檔並行回歸曾在既有 `firebase_auth_live_emulator_test.dart` 產生一筆 `SOS_RETRY_REQUIRED`，位置為 SOS store 三次重試耗盡。該次不列為通過；後續採逐檔執行以降低共享 Emulator 負載，並保留同一測試內的六個並行操作。這不能證明正式雲端高負載穩定性；本輪沒有修改 SOS 業務重試策略或吞掉錯誤。
- 沙箱首次完整測試因合成資料庫路徑解析權限失敗，未修改安全驗證來繞過；經工具核准於沙箱外重跑，仍只使用合成 SQLite 與 loopback Emulator。
- `dart analyze`：無 error/warning，只有既有 `healthReport.dart` 檔名 info。七個本次 Dart 檔案格式檢查通過；`git diff --check` 通過，十一個本輪檔案無尾端空白。
- 沒有執行新的真實 Writer、居民 Rules PATCH 或 cleanup；沒有驗證雲端 Writer IAM、實際部署 Rules、真實索引查詢覆蓋率。沒有修改正式資料、8085、UI 或 Git 提交狀態。
