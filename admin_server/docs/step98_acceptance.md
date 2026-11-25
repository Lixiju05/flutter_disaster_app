# STEP 9.8 安全設定與本機 Checkpoint

## 完成範圍

保留 STEP 1–9.7 的後端、UI、測試及契約。本輪只處理設定安全、驗證、備份及一次本機提交；不進入 STEP 10。

- `DatabaseService` 不再內嵌示範管理員密碼。只有空管理員表且明確啟用 bootstrap 時，才接受 `SQLITE_BOOTSTRAP_ADMIN_USERNAME` 與至少 12 字元的 `SQLITE_BOOTSTRAP_ADMIN_PASSWORD`；缺少設定拋出 `SQLITE_BOOTSTRAP_CREDENTIALS_REQUIRED`。已有任何管理員即保留原帳號，不重設密碼。
- 正式入口仍為既有絕對路徑、存在性及 Schema 檢查，`seedDemo:false`、`createDefaultAdmin:false`；本輪不開啟正式 SQLite。
- 氣象資料由後端代理。Flutter 不含 CWA 私密 Key、供應商網址或 Key 參數。後端只允許三個固定公開資料集，Key 放 Authorization header，不放 URL。
- 後端 `CWA_WEATHER_ENABLED` 預設關閉，`CWA_API_KEY` 只由後端程序環境取得。未設定回傳 503 `WEATHER_NOT_CONFIGURED`，畫面明確提示，不補假氣象資料。
- 代理包含獨立請求池、逾時、大小限制、快取、同請求合併及失敗冷卻，不阻塞 SOS；原 UI 設計保留。
- 公開憑證壓縮包與二進位 SQLite 範例不納入新 Checkpoint；只解除版本追蹤，磁碟原檔不刪除。保留文字 `.example` 範例。

CWA 為會員授權碼，不當作公開前端識別碼使用：[官方 API 說明](https://opendata.cwa.gov.tw/devManual/description)。Firebase API Key 原則上為公開專案識別資訊，仍需正確 Rules / IAM 與限制設定：[官方說明](https://firebase.google.com/docs/projects/api-keys)。本輪未查核雲端 Key 限制，未修改既有 Firebase 公開設定。

## API

`POST /`，`Authorization: Bearer <管理員憑證>`：

```json
{"type":"getWeatherData","dataset":"W-C0033-001"}
```

可用 dataset：`E-A0015-001`（地震）、`W-C0033-001`（特報）、`W-C0034-005`（颱風）。成功 `data` 為 `dataset`、`source:"cwa"`、`records` 與 UTC `fetchedAt`；不包含 Key。未登入 401、權限不足 403、非法資料集 400、未設定 503、上游錯誤 502、逾時 504。Firebase 模式與 SQLite 模式各自驗證既有有效管理員，無認證 fallback。

## 驗證結果

- 相關後端：30 + 35 = **65 項通過**（合成 SQLite、Mock、Auth Emulator）。
- 相關 Flutter：**30 項通過**，最後氣象微調另重跑 2 項、格式化後後端安全測試另重跑 6 項通過（不重複計入總數）。
- 後端 analyze：0 error、0 warning、63 info。
- Flutter analyze：0 error、23 warning、249 info。保留既有非阻斷問題，未為清理警告刪除功能。
- Web release build 成功，產物未檢出 CWA 憑證字串。後續 ViewModel 失敗清除舊資料微調另由測試與本機 Web 編譯驗證。
- 瀏覽器：本機登入、Dashboard 讀取、氣象未設定提示通過，當次 console error 為 0。未啟用 CWA 外部連線，真實供應商成功回應尚未驗收。
- 完整結果見 `step98_validation_summary.json`。本輪沒有宣稱全套歷史測試重跑，也未重新執行雲端驗收。

## 安全檢查及已知限制

目前原始碼候選與 Web 產物未檢出私密 CWA 字串、私鑰、OAuth / Firebase ID Token。既有 Git 歷史包含已移除的氣象授權碼、示範帳密及敏感類型檔名，詳見 `step98_history_security_review.json`；本輪不改寫歷史。歷史中的 `.pem` / archive 名稱不等於已證實私鑰外洩；本次 cert.zip 的標頭檢查為公開憑證，未輸出內容。舊 Key 曾在本輪初始搜尋輸出中意外出現；已停止明碼輸出，建議持有人後續評估撤銷／輪替及存取限制，本輪不擅自處理。

SQLite 舊密碼儲存格式、正式 Schema Migration、正式初始化策略及雲端權限仍需獨立審查；本輪不升級密碼、不搬資料、不碰正式資料。手機通知送達、居民端 SOS 全流程仍非本輪驗收範圍。

## 安全設定與操作

現有本機展示不需要 SQLite bootstrap 或 CWA Key：

```powershell
Set-Location '<本工作樹根目錄>'
# 先確認 9098/9099 Emulator 已執行；8086/8091 若已執行不需重開。
.\tool\start_step91_local.ps1 -Mode Backend
# 另一視窗：
.\tool\start_step91_local.ps1 -Mode Flutter
```

開啟 http://127.0.0.1:8091 。合成帳號 `puli.admin@example.invalid`；沿用原 DPAPI 保護的本機密碼，不寫進文件。需要自行設定展示密碼時使用既有 Seed 的 `-AskPassword` 流程，僅限已確認本機 Emulator。

開發用空 SQLite（非正式資料）如需 bootstrap：用 `Read-Host -AsSecureString` / `PSCredential` 取得密碼，僅在啟動子程序時暫放環境，`finally` 移除環境變數。CWA Key 同樣只在後端程序安全輸入，不使用前端 `dart-define`、瀏覽器設定檔或原始碼。設定範例在 `examples/step98_backend.env.example`。

## 備份及還原

新備份位置：`C:\Users\User\HuCARES_Backups\step98_checkpoint_20261125_143600_f3337348`。保留 STEP 9.7 的兩份既有備份。

備份為安全來源快照、還原檢查副本、檔案 SHA-256 及 Git 版本／狀態資訊；不含 Git 物件歷史、正式 DB、ADC、DPAPI、建置產物、二進位 DB 範例或憑證 archive。Firebase 公開識別設定在一般備份中遮罩，還原時須自行補入既有公開專案設定。先驗證 `SHA256SUMS.txt`，在新的空目錄還原 `snapshot`，再以已記錄基準 commit 與提交清單核對；不得覆蓋目前工作樹或正式 DB。來源快照及 `restore_check` 逐檔比對，結果存於備份 `metadata/verification.json`。

## Git Checkpoint

完整明確清單在 `step98_commit_plan.json`。沿用 STEP 9.7 的 276 個候選，加入本輪必要程式、測試及文件，排除本機資料；提交前檢查 staged diff 與 blob，不輸出刪除行內舊秘密。

訊息：`feat(admin): finalize management console integration and secure local configuration`。

為避免同一 commit 的 hash 自我引用，實際提交 hash 及提交後狀態寫入新備份 `metadata/commit_receipt.json`（獨立 SHA-256），並於最終回報提供；不因此再建立第二筆 commit。不得 Push 或改寫歷史。

## STEP 10 準備

沿用 `step97_step10_handoff.md`、STEP 9.6 契約與驗收文件。已完成管理端本機功能不等於居民 App、通知手機接收、DTN、正式 IAM / Rules / 索引、正式服務可用性已驗證。完成本機 Checkpoint 後停止新增功能。
