# STEP 8.18 Rules 驗收準備（本輪不執行雲端 PATCH）

範圍固定 `hucares-staging / (default)`。沿用 Writer 已 passed 的 manifest，不重新 plan，不改時間、不更新案件、不執行 cleanup。

## 已核對的程式契約

- 安全的準備命令為 `staging_acceptance.ps1 -Mode check -CheckFor rules`，只做本機檢查，不啟動 Rules 測試。
- 必需：兩份獨立 ADC、staging 固定設定、兩個不同測試 UID、staging API Key、有效且綁定此 Key 的 preflight、居民 ID Token 檔、manifest.state=`passed`。
- 居民 Token 必須是 Firebase ID Token，aud/iss/sub 與 staging/居民 UID 相符，至少剩60秒；不能用服務帳號 OAuth 代替。不需要管理員 Token。
- 居民真正帳號狀態、簽章與沒有 admin role 的條件，會由既有 Auth Service 在未來核准 Rules 測試時重新驗證；本機 locally_ready 不代表這些雲端條件已通過。
- 雲端 Rules 測試仍必須另有 `-ApproveRulesProject hucares-staging`；本輪沒有授權或執行。cleanup 需要另一個獨立核准，本輪不執行。

## 預期的 Rules 行為

1. 居民以 ID Token GET 自己的 `sos_events/{manifest.event}`：HTTP200；ownership 欄位為 `reporterUid`，應等於 request.auth.uid。
2. 修改同一 SOS 的 `handling.status`：HTTP403/PERMISSION_DENIED。
3. 修改本次 `supply_request_handling/{manifest.request}` 的 `status`：HTTP403/PERMISSION_DENIED。
4. 修改本次 `supply_items/{manifest.item}` 的 `inventoryQty`：HTTP403/PERMISSION_DENIED。

上面三個 PATCH 若被錯誤允許，可能真的修改測試資料，因此不能當成唯讀預檢自動執行。未知403、API disabled 或無法讀自己SOS，都不算Rules通過。服務帳號IAM通過不能替代居民Rules測試。

## 本輪真實部署規則讀取結果

嘗試以現有 gcloud 操作者 GET 固定 staging Rules release / ruleset，未進入 Rules API 階段：本工具環境的 `gcloud auth list --filter=status:ACTIVE` 回傳0個帳號。沒有自動登入、沒有改 IAM、沒有改用 Reader 的 source refresh token 冒充操作者。**目前已部署 Rules 內容仍無法確認，不能推斷是缺少規則或 IAM403。**

操作者可從 Firebase Console 的 staging / (default) / Rules 提供目前已發布原文供審查；或者另行提供可用的既有 gcloud 操作者執行環境。若需授予唯讀 Rules 權限，至少應審查 firebaserules.releases.get、firebaserules.rulesets.get；本輪不自行授權，也不擴大 Reader IAM。

官方 Rules 管理說明：https://firebase.google.com/docs/rules/manage-deploy

## 已修正的實際工具誤擋

gcloud 可能在 stderr 的 `(unset)` 前顯示 `Your active configuration is: [hucares-staging]`。preflight 現在只忽略此格式完整、合法 configuration name 的提示行。仍拒絕：非零退出碼、實際 impersonation 值、空白不明狀態、不認得的其他訊息。沒有放寬 Project、Database、ADC、manifest 或權限檢查。

## 需要改雲端規則時的最小方案（僅待審方案）

須先取得目前部署原文才可提出精確 patch；不盲目覆蓋整份 Rules。若缺少上述行為，原則是：補上 SOS 擁有者的單筆 get，禁止居民改 SOS handling、管理端申請處理文件與 inventoryQty，保留既有居民合法資料讀寫。若有全域 allow-all 或廣泛 allow write，不能只新增一條 deny 就宣稱修好，必須審查重疊 allow。先以本機 Emulator 驗證，再由操作者另行核准 staging-only 部署；不部署正式專案。

## 下一個唯一安全命令

請在**原本 Auth/Writer 成功的 Windows PowerShell 5.1 視窗**執行：

```powershell
& .\tool\staging_acceptance.ps1 -Mode check -CheckFor rules -Manifest $manifest -Preflight $env:STAGING_PREFLIGHT_FILE
```

預期 locally_ready、networkRequests=0；若失敗，一次列出全部本機缺漏。不要使用 `-Mode rules`，不要傳 `-ApproveRulesProject`，不要重建 manifest。此命令不會取得部署 Rules，也不會證明 Rules 已通過；部署原文與雲端身份檢查仍待補齊。
