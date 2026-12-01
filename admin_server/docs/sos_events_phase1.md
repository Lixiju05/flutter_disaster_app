# Firestore SOS Event Store：第一階段

> 第四階段更新：正式入口已透過 SOS bootstrap 接入獨立 writer factory；寫入仍預設關閉。下文「尚未接入 writer」為第一階段歷史狀態，現行設定與授權以 [共用 Firestore 授權](firestore_authentication.md) 及 [五支 API 契約](sos_events_api.md) 為準。尚未執行真實 writer IAM／寫入驗收。

本階段為後端實作與離線測試，尚未完成正式 Firebase 寫入、居民端事件發布、Rules 或手機端到端驗收。
第二階段已補齊讀取 API 與獨立 `SOS_READS_ENABLED`；五支 API 的最新設定、型別及 UI Mock 請以 [統一契約](sos_events_api.md) 為準。以下第一階段結果保留作紀錄。
SOS 案件及操作紀錄唯一正式來源為 Firestore，不新增 SQLite SOS 表。SQLite 目前僅沿用管理員帳號／Session 驗證。

## 安全預設

| 設定 | 預設／要求 |
|---|---|
| `SOS_ENABLED` | `false`；停用時不建立 client、不探索 ADC、不連線 |
| `SOS_WRITES_ENABLED` | `false`；不得在 SOS 停用時單獨設 true |
| `SOS_FIREBASE_PROJECT_ID` | 啟用時明確指定；未來核准目標為 `bitchat-android-disaster-app` |
| `SOS_FIREBASE_DATABASE_ID` | 啟用時明確指定，例如 `(default)` |
| `SOS_SCOPE` | 啟用時必須為 `project`；代表明確核准全專案案件處理範圍 |
| `SOS_ADMIN_IDS` | 啟用時明確列出允許操作的 SQLite 數字 admins.id，逗號分隔 |

若共用 `FIREBASE_PROJECT_ID`／`FIREBASE_DATABASE_ID` 已設定，SOS 必須一致。**不修改全域 `FIREBASE_READ_ONLY`**，通知保持原設定；SOS 不會初始化通知。

正式啟動入口目前刻意不提供 `approvedWriterClientFactory`。即使手動打開 SOS 開關，仍以 `SOS_APPROVED_WRITER_REQUIRED` 拒絕啟動，且不讀取 reader ADC。後續需另外審查、實作專用 IAM／ADC／impersonation client 的綁定；不是只設定環境變數就能正式寫入。不得把唯讀服務帳號當成寫入身分，不需下載私鑰。

## 文件契約

`sos_events/{sosEventId}` 必須預先由未來居民發布流程建立；管理員操作不會自動建立不存在的事件，也不把 health_reports 的 id 或文件 UID 當案件 ID。

```json
{
  "schemaVersion": 1,
  "sosEventId": "穩定事件ID",
  "reporterUid": "Firebase UID",
  "resident": {"state": "active"},
  "handling": {
    "status": "pending", "version": 0,
    "startedAt": null, "completedAt": null
  }
}
```

事件 ID／clientRequestId 目前接受 1–128 個 ASCII 英數、底線、連字號，首字須英數；UUID 可用。拒絕斜線、點路徑、控制字元，不接受前端指定 Project／Collection／adminId。

正式 App 應持久化 UUID；補 GPS、健康更新、重送沿用同一 SOS ID。撤回後再求救必須另建新事件。目前居民 main 尚未符合此契約，需協作修改。

`resident.state` 與管理員進度獨立。為保守起見，已撤回且 pending 的案件目前拒絕開始處理；撤回後若已 processing，可以完成，不會改成 active 或改健康狀態。其他撤回案件結束政策待共同確認，本階段不加入新狀態。

## POST API

兩支新 API 都沿用根路徑 POST，`Content-Type: application/json` 與 `Authorization: Bearer <管理員Token>`。

```json
{"type":"startSosEventProcessing","sosEventId":"事件UUID","expectedVersion":0,"clientRequestId":"操作UUID-1"}
```

```json
{"type":"completeSosEventProcessing","sosEventId":"事件UUID","expectedVersion":1,"clientRequestId":"操作UUID-2"}
```

成功：

```json
{"success":true,"source":"firestore","data":{"sosEventId":"事件UUID","operationId":"操作UUID-1","handlingStatus":"processing","version":1,"replayed":false,"semantics":"operation_result"}}
```

相同事件內，相同 clientRequestId、管理員、操作及 expectedVersion 重試會回傳原操作結果，`replayed=true`。**這是原操作收據，不一定是案件最新狀態**；之後完成案件再重試原開始操作仍回原 version=1，UI 不可用它覆蓋已取得的新版本。

錯誤使用 `success:false, source:firestore, code, message`：

- 400 `SOS_INVALID_ARGUMENT`：欄位、版本、ID 不合法。
- 401 `ADMIN_SESSION_REQUIRED`：未登入、過期或無效 Token。
- 403 `ADMIN_DISABLED`／`SOS_ADMIN_FORBIDDEN`：帳號不存在或不在明確允許清單。
- 404 `SOS_NOT_FOUND`：案件不存在；不改查 SQLite。
- 409 `SOS_VERSION_CONFLICT`／`SOS_STATE_CONFLICT`／`SOS_IDEMPOTENCY_CONFLICT`／`SOS_WITHDRAWN`／`SOS_EVENT_SCHEMA_INVALID`。
- 409 `SOS_RETRY_REQUIRED`：Firestore 競爭重試耗盡，使用相同 clientRequestId 重試。
- 429 `SOS_BUSY`：獨立請求池已滿。
- 503 `SOS_DISABLED`／`SOS_WRITES_DISABLED`：功能未啟用。
- 503 `SOS_COMMIT_UNCONFIRMED`：逾時、提交錯誤或回應不完整；**不可斷言未寫入**。用相同 clientRequestId 重試，不可換 ID 重新操作。
- 503 `SOS_FIRESTORE_AUTHORIZATION_FAILED`／`SOS_STORE_UNAVAILABLE`：伺服器授權／上游失敗。不回傳上游原始錯誤或個資。

## 交易與權限

每次 API 先驗證既有 Session 及 SQLite 管理員存在，再由 SOS Service 驗證允許清單；交易重試及寫入前再次確認 Session／帳號。操作者來自 Session，不信任 request adminId。Session 最長仍沿用現有機制，重新啟動失效，未新增正式 RBAC。

REST transaction：beginTransaction → 先讀操作紀錄及案件 → 合法狀態／版本／冪等檢查 → 同一次 commit 寫兩份文件。

1. 只更新案件 `handling.status`、`handling.version`，使用文件 updateTime 前置條件；其他居民及未知欄位保留。
2. 使用 server timestamp transform 更新 startedAt 或 completedAt 及 updatedAt。
3. 建立 `sos_events/{id}/actions/{clientRequestId}`，使用 exists=false 前置條件。
4. 操作紀錄包含 action、actorAdminId、fromStatus／toStatus、fromVersion／toVersion，actedAt 使用 server timestamp。
5. ABORTED／409 最多重試 3 次；失敗嘗試 rollback。不把一般逾時當成可盲目自動重試的明確失敗。
6. 僅確認 commitTime 與對應數量 writeResults 後回報成功。Firestore 交易結果未知時保留明確錯誤。

SOS API 使用獨立、最多 4 個進行中請求的 pool，慢速雲端寫入不佔住 SQLite 逐筆處理流程。服務結束會等待 pool 排空再關閉資源。沒有變更既有 Reports、使用者及 SQLite API 契約。

## 測試

離線測試：

```powershell
dart test test/sos_event_service_test.dart test/sos_firestore_store_test.dart test/sos_http_test.dart
dart analyze
```

Mock 明確測試合法轉換、同請求重放、不同操作者／內容衝突、多人競爭、版本、授權撤銷／過期、交易失敗回滾、欄位遮罩、server timestamps、HTTP 錯誤／逾時、停用零連線與 HTTP 隔離。不能當成真實 Firebase 驗收。

本次實際結果：新增 26 項 Mock／隔離 HTTP 測試通過；完整後端 322 項通過、1 項 Emulator 測試略過。`dart analyze` 無 error／warning，僅既有 `healthReport.dart` 檔名 info。既有正式啟動／Schema／8085 隔離回歸一併通過；沒有啟動或重啟實際 8085，也沒有連線正式 Firebase。

可選的**本機 Emulator**測試，須自行先啟動空白的 Firestore Emulator：

```powershell
$env:SOS_TEST_EMULATOR_HOST = '127.0.0.1:9099' # 必須對應你實際啟動的 Emulator Port
dart test test/sos_emulator_test.dart
Remove-Item Env:SOS_TEST_EMULATOR_HOST
```

測試固定使用 `demo-hucares-sos`，僅允許 loopback，無 ADC，不會用正式 Firebase；建立並清理自己的唯一合成事件。未設定時測試明確 skip，不宣稱通過。Emulator 測試不代表正式 IAM／Rules 已驗收；本階段未部署 Rules，也未提供居民端安全規則。

## 尚待完成

- 核准與實作獨立寫入授權 client；正式 IAM／Rules／測試專案驗收。
- 居民端穩定 SOS ID、案件建立、更新／撤回歷史、離線佇列。
- 案件列表、詳情及歷史讀取 API 已於第二階段補齊，尚待 Emulator／真實測試專案驗收。
- 居民端本人案件監聽及管理端最新 UI 串接；不沿用互助 taskStatus。
- 權限範圍、撤回後結束政策、敏感資料與保存期限共同審查。
- 手機新送／更新／撤回／開始／完成／重新登入端到端。

不得將本模組解讀為已完成跨端整合或已啟用正式 Firestore 寫入。
