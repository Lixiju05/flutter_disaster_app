# STEP 8.18：Firebase Auth 設定與 Writer 準備

固定專案 `hucares-staging`、資料庫 `(default)`，沿用既有 manifest。這次只新增工具與本機測試，沒有代操作者登入真實帳號、建立角色/profile、執行 Writer、Rules 或 cleanup。

## 最短操作（Windows PowerShell 5.1）

在 `admin_server`，沿用目前已成功的 `$manifest` 與 ADC 環境變數：

```powershell
# 保留同一個 PowerShell 視窗。會詢問尚未設定的 staging API Key，
# 並以 Get-Credential 安全詢問兩個合成測試帳號的 Email/Password。
& .\tool\staging_acceptance.ps1 -Mode auth -Manifest $manifest -AuthScope both
if (-not $?) { throw 'Auth 設定未完成；停止，勿執行 Writer' }

# 工具會在需要時自動重新執行「唯讀 preflight」，驗證 Key 歸屬。
# 不改舊 preflight，不取得/修改正式 ADC，不建立任何 Firestore 文件。
$preflight = $env:STAGING_PREFLIGHT_FILE
& .\tool\staging_acceptance.ps1 -Mode check -CheckFor writer -Manifest $manifest -Preflight $preflight
```

成功訊息包含 `STAGING_AUTH_READY`、accounts verified: 2、Firestore writes: 0。接著 `locally_ready` 只代表本機設定齊備，**不代表角色/profile 已存在，也不代表 Writer 已成功**。

若環境中的 Key 需要更換，先自行輸入新 Key，再重做 Auth；不要將 Key 值寫入指令歷史：

```powershell
$env:STAGING_AUTH_API_KEY = Read-Host 'hucares-staging Firebase Web API Key'
& .\tool\staging_acceptance.ps1 -Mode auth -Manifest $manifest -AuthScope both
```

工具驗證 Key 綁定、固定 Project/Database/Reader/Writer、預檢有效期限，再呼叫固定的 Firebase `accounts:signInWithPassword`。禁止重新導向，每次 HTTP 20 秒逾時。登入後檢查 RS256、kid、aud、iss、UID、iat、exp、auth_time，並呼叫 Firebase `accounts:lookup`，讓 Firebase 驗證 Token、帳號、停用與撤銷狀態；不是僅解碼 JWT 就宣稱驗證成功。

兩次登入的 UID 必須不同。既有服務帳號 OAuth access token 不可替代 ID Token。正常 Firebase Auth 登入可能更新 Auth 的最後登入 metadata，但不建立/修改 Firestore 業務文件。

## Token 存放

- 預設使用 manifest 所在目錄作為存放基底；也可傳 `-TokenDirectory <既有外部目錄>`。
- 拒絕 Git Repository/工作樹內路徑，以及路徑任何一層的 symlink/junction/reparse point。
- 每次建立新的 `staging-auth-{GUID}` 目錄，ACL 僅目前 Windows 使用者 FullControl，Token 檔繼承此限制；不放在 Git，不覆寫舊 Token，不儲存 refreshToken/密碼/完整 Auth 回應。
- 兩個指定登入與儲存均成功後，才更新本視窗的 `STAGING_ADMIN_UID`、`STAGING_RESIDENT_UID`、`STAGING_ADMIN_TOKEN_FILE`、`STAGING_RESIDENT_TOKEN_FILE`、`STAGING_PREFLIGHT_FILE`。不要列印環境變數或 Token 檔內容。
- 本工具未設計成 credential vault；電腦管理員仍可取得檔案所有權。檔案只供本機短期驗收，過期後重新登入，不將其同步或提交。

## 前置條件分流

| 驗收 | 需要的 Firebase Auth 資料 | 說明 |
|---|---|---|
| Reader probe / IAM denial | 不需要管理員或居民 ID Token | 使用獨立 Reader impersonation；IAM denial 仍需獨立明確核准 |
| Writer 業務交易 runner | **管理員 ID Token + 居民 UID**；不需要居民 Token | 管理員 Token 驗證 API 業務權限；真正 Firestore 交易由獨立 Writer SA 執行。居民 UID 用於合成案件/申請的擁有者 |
| Rules | **居民 ID Token** + 兩個 UID；不需要管理員 Token | 另外核准，且 manifest 必須 Writer passed；不可使用服務帳號 OAuth 來假裝 Rules 驗證 |
| Cleanup | 不需要上述 ID Token | Writer IAM delete、有效 preflight、manifest 清單與精確 runId 的獨立核准 |

`check` 預設 `-CheckFor writer`，不再因未設定居民 Token 阻擋 Writer；`-CheckFor all` 才集中檢查兩個 Token；`-CheckFor rules` 對應 Rules 所需條件。三者都不發網路請求。

只準備 Writer 的進階用法：`-Mode auth -AuthScope writer` 僅登入管理員；若尚無 `STAGING_RESIDENT_UID`，會請操作者從 staging Auth Console 提供已核准合成居民 UID。此模式不宣稱驗證了居民登入，也不產生居民 Token。

## 待另外核准的兩份 Firestore 文件（目前不寫入）

這兩份文件**不在既有 manifest 的14條文件白名單中**。不得透過放寬 manifest、Writer SA 或既有 runner 自動建立。建議經操作者核准後，於 Firebase Console 確認左上專案為 **hucares-staging**、Firestore database 為 **(default)**，手動建立下列文件；若已存在，先比對，不盲目覆蓋或刪除。

| Collection | 精確 Document ID 來源 | 必要欄位與型別 |
|---|---|---|
| `admin_roles` | Auth Console 的測試管理員 UID，必須與工具驗證後的 `STAGING_ADMIN_UID` 相同 | `schemaVersion` integer **1**；`role` string **admin**；`enabled` boolean **true**；`permissions` array of strings，見下方 |
| `users` | Auth Console 的測試居民 UID，必須與工具驗證後的 `STAGING_RESIDENT_UID` 相同 | 最小必需 `name` string **Staging synthetic resident**（非空白、最多120字）；Document ID 才是 Firebase UID |

`admin_roles/{adminUid}` 內容：

```json
{
  "schemaVersion": 1,
  "role": "admin",
  "enabled": true,
  "permissions": [
    "sos.read",
    "sos.write",
    "supply.read",
    "supply.requests.write",
    "inventory.write"
  ]
}
```

`users/{residentUid}` 最小內容：

```json
{"name": "Staging synthetic resident"}
```

此 minimal profile 僅支援本次既有 runner 的需求，不聲稱等同居民 App 完整 AppUser。若要用既有完整合成 profile，也可以保留其他欄位，不需更改 email/phone/area，不用姓名或 Email 猜測 SQLite 使用者。請勿替居民建立啟用的 `admin_roles`；一般居民登入不會自動升為管理員。

角色/profile 需**另行核准**：本輪只提出上述兩條路徑與 Console 寫入方式。Writer 既有 manifest 的核准不涵蓋這兩個身分文件。工具不會建立 Auth 帳號、profile 或 role，不會替兩個帳號設定密碼。

## 確認文件存在後才繼續 Writer

```powershell
# 先等操作者另外確認角色/profile 已按上述核准完成，再執行。
& .\tool\staging_acceptance.ps1 -Mode check -CheckFor writer -Manifest $manifest -Preflight $env:STAGING_PREFLIGHT_FILE
if (-not $?) { throw 'Writer 本機設定未通過，停止' }
& .\tool\staging_acceptance.ps1 -Mode writer -Manifest $manifest -Preflight $env:STAGING_PREFLIGHT_FILE -ApproveWriterProject hucares-staging
```

預期 `passed`、SOS completed、handling completed、stockQty=6、冪等/版本衝突/回滾成功。工具不接著執行 Rules 或 cleanup。若 manifest 已是 running/failed/passed，保留現況並人工核對，不能改成 planned 或建立新清單掩蓋未知寫入。

Token 至少剩60秒；超時重新 Auth 登入。API Key 更換或 preflight 超過一小時時重新唯讀 preflight；不能改舊報告時間。不需要開啟全域 Writer/SOS/Supply 開關或更改 FIREBASE_READ_ONLY。

## 本輪驗證與修改紀錄

- 最終完整後端回歸：`dart test --concurrency 1 --reporter expanded`，**562項通過、0失敗、0略過**。僅使用 Mock、合成 SQLite、Firestore `127.0.0.1:9099`、Auth `127.0.0.1:9098`。
- 其中15項 Windows PowerShell 5.1 Auth 測試包含兩帳號、Writer-only、不同UID、錯誤專案、過期Token、OAuth拒絕、帳號停用/撤銷、lookup失敗、過期/錯誤preflight、Git內目錄/reparse拒絕、重新preflight、ACL及敏感輸出檢查。
- 新增7項 Writer前置檢查測試：缺少profile、name缺漏/空白/過長/控制字元、管理員缺權限、帳號停用，全部在任何Writer寫入前拒絕，manifest仍planned。
- 初次完整回歸曾出現3個Auth測試環境失敗：PowerShell 5.1子程序錯誤繼承PowerShell 7模組路徑，Security模組無法載入。只在測試子程序固定原生5.1模組路徑，沒有修改使用者PowerShell或模組設定；修正後以相同環境重跑15項及完整562項通過。不是反覆重跑碰運氣，也沒有放寬驗證。
- `dart analyze` 無error/warning，只有既有 `healthReport.dart` 檔名info；本次Dart格式檢查與 `git diff --check` 通過。
- 沒有執行真實Firebase Auth登入、Writer、Rules或cleanup；真實雲端帳號/Key/授權仍由操作者依前述流程驗收。

本輪八個檔案：`tool/staging_auth.ps1`、`tool/staging_acceptance.ps1`、`lib/services/firebase/staging_business_check.dart`、`test/staging_auth_powershell_test.dart`、`test/staging_auth_prerequisites_test.dart`、`test/staging_readiness_test.dart`、本文件、`docs/staging_acceptance_runbook.md`。未修改正式資料、UI、IAM/Rules或8085，也未提交Git。
