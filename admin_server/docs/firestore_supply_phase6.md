> STEP 9 更新：管理員確認收貨已核准並完成本機實作，請以 [捐贈收貨契約](supply_pledge_receipt_api.md) 取代下方歷史「僅查詢／尚未核准」描述。居民原 qty/status 仍唯讀，正式寫入仍停用。

# STEP 6：單一管理中心物資 Firestore 遷移

本文件是已完成契約盤點後的實作交付，不是正式資料 Migration。唯一中心為 OFFICE001，不增加倉庫、跨中心調度或庫存預留。
只在隔離分支實作；正式 Firebase 寫入在 bootstrap **明確拒絕**。SQLite 模式及歷史資料保留，不同步、不匯入、不覆蓋正式數量。

## 1. 已確認來源與不能直接映射的部分

居民端 main `d5083db0c5bec6531234a8a3d421ab7c89a23358`：

| 程式 | 確認結果 |
|---|---|
| `flutter_ui/lib/models/supply items.dart` SupplyItem | `supply_items/{itemId}`；name/unit/category、inventoryQty、totalRequestedQty、totalPledgedQty |
| `flutter_ui/lib/models/supply request.dart` SupplyRequest | `supply_requests/{requestId}`；數量為 **quantity**；pending / fulfilled / cancelled |
| `flutter_ui/lib/models/supply pledge.dart` SupplyPledge | `supply_pledges/{pledgeId}`；數量為 **qty**；pledged / delivered / cancelled |
| `flutter_ui/lib/screens/supply_screen.dart` _submitRequest / _submitPledge | 分別建立紀錄並 increment 對應累計數量；不是收貨入庫 |
| 同檔 _initSupplyItems | 空型錄時，居民 App 會寫入包含示範庫存的 Seed；正式盤點前不可將它當作已核實實際庫存 |
| `firestore.rules` | `pledges` 是保留舊路徑，quantity 與 active supply_pledges.qty 不同；本次不混讀、不搬移 |

可取得最新管理端 UI 為 `origin/integration/ui-polish-merge`：`9dc536a37b418a158c1b865eb0597742981fd504`；origin/main 為 `7394b2a`，未發現 ui-polish-wip 遠端 head。沒有假設未 Push 的修改存在。
`lib/admin_APP/screens/supply_page.dart` 只有庫存與居民需求兩個 Tab，既有新增／補貨／修改需求量／刪除及批次預留／出庫／完成。沒有查到完整捐贈收貨後端或管理端收貨操作。

因此：

- 管理員對外「徵求物資目標」沒有已確認的 Firestore 欄位。**不能覆蓋 totalRequestedQty**，updateNeeded 暫回 409。
- SQLite 的預留／審核與居民三種狀態不同；不直接映射。已在原物資模組增加獨立管理狀態 pending→processing→completed，出庫另外操作、不綁定處理狀態，詳見第 5.1 節。沒有義工身分、任務指派或線上配送追蹤。
- 居民 delivered 是原始登記狀態，不是管理中心驗收證據；沒有已確認的收貨冪等契約。本階段捐贈只讀，收貨入口明確回 409。
- 單中心 `issueInventory` 僅遷移既有實體出庫的庫存扣減能力，不自動完成居民需求或宣稱配送完成，不承接舊 allocate／dispatch 的跨區語意。

## 2. 認證、模式與功能開關

沿用 STEP 5 Firebase ID Token、帳號停用／撤銷驗證、`admin_roles/{uid}`，交易重試及寫入前重新驗證。前端 adminId 不能授權或成為操作人。

| 角色 permission | 用途 |
|---|---|
| supply.read | 型錄、需求、捐贈、庫存異動紀錄 |
| supply.requests.write | 代登居民需求、修改數量、取消需求、開始處理與完成 |
| inventory.write | 新物資、累加入庫、人工登記實際出庫 |

角色 enum 已擴充，沒有自動變更任何正式角色文件或帳號。一般居民登入仍拒絕。SQLite Session 不會被解讀為 Firebase UID。

| 變數 | 規則 |
|---|---|
| SUPPLY_ENABLED | 預設 false；停用不建立 client／取得 ADC |
| SUPPLY_READS_ENABLED | 預設 false |
| SUPPLY_WRITES_ENABLED | 預設 false；本階段僅允許本機 Emulator，live=true 直接拒絕，代碼 SUPPLY_LIVE_WRITES_NOT_APPROVED |
| SUPPLY_SCOPE | 啟用時必須明確 project，代表已核准單一社區專案的物資資料 |

其餘沿用 ADMIN_AUTH_MODE=firebase、FIREBASE_ADMIN_ENABLED=true、相同 Project／Database、FIREBASE_ENABLED=true、FIREBASE_READ_ONLY=true、NOTIFICATIONS_ENABLED=false。
正式 reader 使用共用 Firestore Client Factory；本機 Emulator 使用獨立 loopback transport、無 ADC、無 Authorization OAuth header。沒有將 reader 授權冒充 writer，也沒有改全域 FIREBASE_READ_ONLY。

測試入口沿用 `bin/firebase_business_emulator_server.dart`（127.0.0.1:8086）。在 [STEP 5 本機環境](firebase_business_phase5.md) 的新 PowerShell 視窗額外設定：

```powershell
$env:SUPPLY_ENABLED='true'
$env:SUPPLY_READS_ENABLED='true'
$env:SUPPLY_WRITES_ENABLED='true'
$env:SUPPLY_SCOPE='project'
# 沿用 demo-hucares-sos、Auth 9098／Firestore 9099 與所有既有隔離旗標。
dart run bin/firebase_business_emulator_server.dart
```

本次未啟停 8085，也未替使用者啟動 8086。Mock 測試使用隨機 loopback Port；Emulator 測試只連 127.0.0.1:9099／demo-hucares-sos，Auth 為 Mock，不宣稱真實登入或 IAM 驗收。

## 3. API 共通契約

根路徑 POST，Content-Type: application/json，Authorization: Bearer `<管理員 Firebase ID Token>`。不接受前端 Project／Database／Collection。
查詢回應 `success/source/data` 保留原外形；source 固定 firestore。列表 data 是陣列，旁附 nextPageToken；詳情 data 是單筆物件。
寫入回應 data 是該次操作收據（semantics=operation_result），不是最新庫存快照。
所有讀寫 response 為 Cache-Control: no-store，不記錄 body、Token、UID、個資或游標。

所有 Document ID 使用字串，不能把 SQLite 數字 itemId 轉字串後假裝是相同物資。缺少資料為 null，不補假人名、假時間或舊 SQLite 庫存。
數量必須為真正整數，正數異動為 1–9007199254740991；不接受小數、字串數字、布林、0 或負的輸入。後端庫存不可為負數或超出安全整數範圍。
unit 不做換算；提供時必須與主檔完全一致。沒有傳 unit 的補貨／出庫使用主檔單位。

## 4. 查詢 API

| type | 參數 | data／資料來源 |
|---|---|---|
| getInventory | limit?、pageToken? | supply_items 列表 |
| getStationInventory | stationId?（提供時只能 OFFICE001）、limit?、pageToken? | 同一 supply_items，沒有其他據點 |
| getInventoryById | itemId | 單筆主檔 |
| getSupplyRequestDetails / getRequestsByAdmin | limit?、pageToken?、status?、itemId?、handlingStatus? | supply_requests 列表，加 handling 管理狀態；舊 receiverAdminId 不作授權，實際為 project scope |
| getSupplyRequestById | requestId | 單筆需求及 handling |
| getSupplyRequestActions | requestId、limit?、pageToken? | supply_operations 的開始／完成歷史，來源頁篩選 |
| getSupplyPledges | limit?、pageToken?、status?、itemId? | **supply_pledges** 列表 |
| getSupplyPledgeById | pledgeId | 單筆捐贈登記 |
| getInventoryMovements | limit?、pageToken?、itemId? | supply_operations 中 addInventory/updateStock/issueInventory；歷史舊出庫紀錄仍可讀 |

limit 預設 25，1–100。使用 Firestore ListDocuments 上游游標、Document ID ASC，不一次載入全庫。status／itemId 目前是有限原始頁篩選，filterScope=source_page；空頁仍可能有下一頁，不代表全庫無資料。
nextPageToken 必須原樣傳入、不可列印；延續時維持相同篩選。404 不改查 SQLite。

```json
{"type":"getInventory","limit":25}
```
```json
{"success":true,"source":"firestore","collection":"supply_items","data":[
  {"itemId":"water","id":"water","name":"合成飲水","unit":"瓶","category":"食品飲水",
   "inventoryQty":5,"stockQty":5,"reservedQty":0,"availableQty":5,
   "totalRequestedQty":2,"totalPledgedQty":10,"neededQty":null,
   "dataQuality":[],"reservationMode":"none","stationId":"OFFICE001"}],
 "nextPageToken":null,"pagination":"source_page","scannedCount":1}
```

stockQty/availableQty 是 inventoryQty 的相容別名；reservedQty=0 明示本方案沒有預留，不讀取舊 inventory.stockQty 或 station_inventory。
inventoryQty 缺少／無效時，stockQty/availableQty=null 且有 dataQuality，寫入拒絕，不偷偷當成 0。
neededQty=null：管理中心目標尚無核准契約，不能用居民累計量偽裝。

```json
{"type":"getSupplyRequestById","requestId":"synthetic-request"}
```
```json
{"success":true,"source":"firestore","collection":"supply_requests","data":{
 "requestId":"synthetic-request","userId":"synthetic-resident","userName":"合成居民",
 "itemId":"water","itemName":"合成飲水","unit":"瓶","qty":2,"quantity":2,
 "status":"pending","createdAt":"2026-11-22T00:00:00.000Z","updatedAt":null,
 "handling":{"schemaVersion":2,"mode":"status_only","status":"pending","version":0,"startedAt":null,
 "startedByAdminUid":null,"completedAt":null,"completedByAdminUid":null}}}
```

捐贈 DTO：pledgeId/userId/userName/itemId/itemName/unit/qty/status/pledgedAt/updatedAt，以及 warehouseReceiptVerified=null。此 null 表示**沒有管理中心收貨證據**，不是已收貨或確定尚未收貨。
userName 是原始登記顯示資訊，不是額外驗證過的身分。不得依 delivered 自動增加庫存。

## 5. 已完成的寫入 API

每次寫入**必填 clientRequestId**（1–128 個英數、底線或連字號，建議 UUID）。同一操作／重試保留相同 ID 與完整 payload；換數量、type 或管理員卻沿用 ID 回 409，不重複異動。
新操作才使用新 ID。不同 ID 無法自動判定為同一筆實體捐贈；捐贈收貨關聯另待核准，不能宣稱已解決實體收貨重複登記。

| type | 必要參數（另加 clientRequestId） | 行為 |
|---|---|---|
| addInventory | name、category、unit、stockQty | 新主檔或同名同單位累加；neededQty 僅允許省略／0 |
| updateStock | itemId、qty | 本次實際入庫，加法 |
| issueInventory | itemId、qty | 管理員登記實際出庫，減法；不是跨中心調度，也不代表配送完成 |
| addSupplyRequest | userId、itemId、qty 或 quantity | 代登居民需求；requestId 可指定，否則從操作 ID 穩定產生；status 固定 pending |
| updateSupplyRequest | requestId、qty 或 quantity | 僅 pending 可改數量；可附 expectedQuantity 防止覆蓋其他人的新數量 |
| updateSupplyRequestStatus | requestId、status=cancelled | 僅 pending 可取消；fulfilled 尚未核准映射，回 409 |

```json
{"type":"updateStock","itemId":"water","qty":3,"clientRequestId":"synthetic-intake-001"}
```
```json
{"success":true,"source":"firestore","message":"操作已確認，請重新查詢最新庫存","data":{
 "itemId":"water","unit":"瓶","stockQty":5,"inventoryQty":5,"reservedQty":0,
 "availableQty":5,"stationId":"OFFICE001","replayed":false,"semantics":"operation_result"}}
```
```json
{"type":"issueInventory","itemId":"water","qty":2,"unit":"瓶","clientRequestId":"synthetic-issue-001"}
```
```json
{"type":"addSupplyRequest","requestId":"synthetic-request","userId":"synthetic-resident",
 "itemId":"water","quantity":2,"unit":"瓶","clientRequestId":"synthetic-request-create-001"}
```
```json
{"type":"updateSupplyRequest","requestId":"synthetic-request","quantity":4,
 "expectedQuantity":2,"clientRequestId":"synthetic-request-edit-001"}
```

新增需求只從 users/{uid} 核對使用者存在及姓名，不以姓名／電話配對 SQLite。itemName/unit 來自主檔；不從前端採用管理員身分或庫存總數。
需求新增／修改與 totalRequestedQty 增量同一交易；不改庫存。取消保留原需求、累計數量與歷史，不擅自把累計欄位改成「待處理需求量」。這項聚合政策仍需切換前核准。
不寫入 resident schema 未定義的 address/GPS/station/volunteer 欄位。

addInventory 在既有型錄以 name+unit 做最多兩筆精確查詢；多筆同名同單位回 409 SUPPLY_ITEM_AMBIGUOUS，不亂合併。新 ID 由 name/unit 的 SHA-256 穩定產生，後續以相同文件交易序列化。
同名不同單位建立獨立品項，不換算數量。指定 itemId 時只允許既有主檔；不能任意創造另一個 ID 來繞過新建去重。若分類／姓名／單位與指定物資不符，拒絕。
未知既有主檔欄位透過 updateMask 保留，不整份覆寫。

### 5.1 STEP 6.1 A 模式：純管理狀態，出庫獨立

沿用 supply_requests/{requestId}，以相同 ID 關聯 supply_request_handling/{requestId}。居民原文件有欄位白名單及獨立所有權，不直接新增管理欄位。沒有管理紀錄時 DTO 衍生 pending/version=0，並非已寫入假紀錄。

| type | 參數 | 結果 |
|---|---|---|
| startSupplyRequestProcessing | requestId、expectedVersion=0、clientRequestId | pending→processing/version=1，只更新管理狀態 |
| completeSupplyRequestProcessing | requestId、expectedVersion=1、clientRequestId | processing→completed/version=2，不需要先出庫，只更新管理狀態 |
| getSupplyRequestActions | requestId、limit?、pageToken? | 關聯申請的開始／完成操作歷史 |
| getSupplyRequestById | requestId | 原居民欄位加獨立 handling，頂層 status 仍是居民狀態 |

兩個寫入 API 要求 supply.requests.write；查詢要求 supply.read。沿用管理員 Firebase ID Token／admin_roles；不信任前端 adminId，不會降級 SQLite。所有寫入需要不同操作使用不同 clientRequestId，同次重試保留原 ID、payload 及 expectedVersion。版本為整數，不可省略。

```json
{"type":"startSupplyRequestProcessing","requestId":"synthetic-request","expectedVersion":0,"clientRequestId":"synthetic-start-001"}
```
```json
{"success":true,"source":"firestore","message":"操作已確認，請重新查詢最新庫存","data":{"requestId":"synthetic-request","handlingStatus":"processing","version":1,"residentStatus":"pending","replayed":false,"semantics":"operation_result"}}
```
```json
{"type":"completeSupplyRequestProcessing","requestId":"synthetic-request","expectedVersion":1,"clientRequestId":"synthetic-complete-001"}
```
```json
{"success":true,"source":"firestore","message":"操作已確認，請重新查詢最新庫存","data":{"requestId":"synthetic-request","handlingStatus":"completed","version":2,"residentStatus":"pending","replayed":false,"semantics":"operation_result"}}
```

成功訊息沿用原寫入回應；UI 應按 type 重新讀取需求詳情，不因該訊息呼叫出庫。回應是原操作收據，不保證是最新狀態。

```json
{"schemaVersion":2,"mode":"status_only","status":"completed","version":2,"startedAt":"2026-11-22T01:00:00.000Z","startedByAdminUid":"synthetic-admin","completedAt":"2026-11-22T02:00:00.000Z","completedByAdminUid":"synthetic-admin"}
```

上述為詳情的 handling 物件。未發生的時間／管理員為 null；時間使用伺服器 Timestamp，API 正規化成 UTC ISO 8601。列表同樣回傳 handling；handlingStatus=pending/processing/completed 來源頁篩選，使用一次 masked batchGet 取得該頁關聯紀錄。居民 fulfilled 不會推定為管理 completed。

庫存 5、申請 2：開始後仍 5，完成後仍 5；另以 issueInventory 出庫 2 才變 3。兩個處理 API 不讀寫 inventoryQty，不新增預留，不改 totalRequestedQty，也不改居民 status/taskStatus。不論出庫在處理前或處理後，都不自動完成申請；管理 completed 不代表系統已追蹤配送或居民已收到。

新操作只允許居民 status=pending。cancelled、fulfilled 或未知狀態一律 409；管理 completed 禁止再開始／完成，不提供重開。完成不能跳過 processing。已成功操作用相同 ID／payload 重試可回原收據，即使之後居民取消，亦只是查證舊操作，不產生新處理。

居民申請與管理紀錄均在同一 Firestore Transaction 讀取，管理狀態及 supply_operations 歷史在同一 commit 寫入。取消先提交時，管理交易衝突並重讀，看到取消即拒絕；管理交易先提交時，歷史保留該時點合法操作，之後居民取消不會被覆寫，後續管理操作拒絕。兩個狀態可同時顯示，不假裝它們始終一致。

```json
{"type":"getSupplyRequestActions","requestId":"synthetic-request","limit":25}
```
```json
{"success":true,"source":"firestore","collection":"supply_operations","data":[{"operationId":"synthetic-start-001","type":"startSupplyRequestProcessing","actorFirebaseUid":"synthetic-admin","requestId":"synthetic-request","itemId":null,"qty":null,"beforeQty":null,"afterQty":null,"createdAt":"2026-11-22T01:00:00.000Z"}],"nextPageToken":null,"pagination":"source_page","scannedCount":1,"filterScope":"source_page"}
```

歷史固定 Document ID ASC 分頁，依 requestId 及兩種處理動作篩選來源頁，不是時間排序或全庫查詢；空頁有 nextPageToken 仍須繼續。只回欄位白名單，不回 fingerprint／原始 result。原申請不存在回 404，不自動重建或改查 SQLite；操作收據仍保留。

舊 adminDispatchSupplyRequest、adminCompleteSupplyRequest、allocate、dispatch 在 Firebase 模式明確 409，不把舊配送或調度語意改成純管理處理。SQLite 模式保持舊 API。updateSupplyRequestStatus 仍只支援原取消語意，fulfilled 不能由管理完成自動寫入。

先前 schemaVersion=1 的出庫關聯管理紀錄可讀為 mode=legacy_dispatch，但純狀態寫入回 SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED，不轉換、不補庫、不重做舊操作。

## 6. 交易、稽核及失敗語意

`supply_operations/{clientRequestId}` 是必要的技術收據／庫存異動紀錄，不是重複的物資、捐贈或多倉庫集合。
案件／主檔異動與操作收據同一 Firestore Transaction，所有讀取先於寫入；條件更新帶 updateTime，新建帶 exists=false。
收據綁定 type、完整 payload fingerprint、已驗證 actorFirebaseUid；不保存密碼、Token、原始個資 payload 或冗餘使用者姓名。
ABORTED 以 retryTransaction 保留重試優先權，加上有限退避重試；未確認 commit 不自動假設成功。403、無網路、timeout、無效資料及失敗回滾均不產生成功回應。

庫存異動紀錄包含 operationId、type、actorFirebaseUid、itemId、qty（有正負號的異動量）、beforeQty、afterQty、createdAt（伺服器時間）。
重送收據是原操作結果，後續其他入／出庫可能已改變實際庫存；UI 收到成功或 replay 後都應重新 getInventory，不能以收據舊數量覆蓋畫面最新資料。

| HTTP／code | 處理 |
|---|---|
| 400 CLIENT_REQUEST_ID_REQUIRED / SUPPLY_QUANTITY_INVALID / SINGLE_CENTER_ONLY | 修正參數，不重送錯誤資料 |
| 401／403 Firebase Admin 驗證錯誤 | 重新登入或確認角色權限，不降級 SQLite |
| 404 SUPPLY_*_NOT_FOUND / SUPPLY_NOT_FOUND | 文件不存在，不補 Seed |
| 409 INSUFFICIENT_STOCK / SUPPLY_REQUEST_CONFLICT | 重新查詢庫存／需求，未部分更新 |
| 409 SUPPLY_IDEMPOTENCY_CONFLICT | 原 ID 與操作不一致，先核對已完成紀錄 |
| 503／504 SUPPLY_COMMIT_UNCONFIRMED | 結果不明，保留原 ID／payload 重試並重新查詢，不建立第二筆 ID |
| 409 MANAGEMENT_DEMAND_CONTRACT_REQUIRED | 未映射管理中心徵求目標 |
| 409 PLEDGE_RECEIPT_CONTRACT_REQUIRED | 未核准捐贈收貨／入庫關聯 |
| 409 SUPPLY_WORKFLOW_CONTRACT_REQUIRED / SUPPLY_FULFILLMENT_CONTRACT_REQUIRED | 舊批次／預留／審核流程或直接寫居民 fulfilled 尚未核准；不影響新的兩支純狀態 API；舊 adminDispatchSupplyRequest/adminCompleteSupplyRequest 也維持 409 |
| 409 SUPPLY_HANDLING_CONFLICT | 版本／步驟衝突，已完成案件不可重開 |
| 409 SUPPLY_RESIDENT_STATE_CONFLICT | 居民已取消、結案或狀態無效，拒絕新操作 |
| 409 SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED | 歷史出庫關聯管理紀錄只讀，需人工審查 |
| 409 SUPPLY_HANDLING_SCHEMA_INVALID | 管理紀錄不相容或不完整，拒絕更新並交人工核對 |
| 409 SUPPLY_REFERENCE_RETENTION_REQUIRED | 主檔有引用／歷史保留疑慮，deleteInventory 本階段不刪除 |

## 7. Firestore Schema 與索引

沿用根文件：

- supply_items：name/string、unit/string、category/string、inventoryQty/int、totalRequestedQty/int、totalPledgedQty/int。
- supply_requests：userId/userName/itemId/itemName/unit/string、quantity/int、status/string、createdAt/Timestamp；修改時 updatedAt/Timestamp。
- supply_pledges：userId/userName/itemId/itemName/unit/string、qty/int、status/string、pledgedAt/Timestamp；原資料不改動。
- supply_operations：type/string、actorFirebaseUid/string、fingerprint/string、result/map、requestId/string?、itemId/string?、qty/int?、beforeQty/int?、afterQty/int?、createdAt/Timestamp。
- supply_request_handling/{原 requestId}：schemaVersion/int=2、requestId/string、status/string(processing/completed)、version/int(1/2)、startedAt/Timestamp、startedByAdminUid/string；完成後加 completedAt/Timestamp、completedByAdminUid/string。無出庫欄位；沒有紀錄時 DTO 衍生 pending/version=0。

文件路徑才是 ID；不新增 station_inventory、warehouses、transfers 或任何跨中心預留結構。server Timestamp 對 API 正規化成 UTC ISO 8601；缺漏／錯誤時間維持 null。

| 查詢 | 索引需求 |
|---|---|
| ListDocuments Document ID ASC | 內建文件 ID 索引；不宣稱 Emulator 驗證過正式索引 |
| name EQUAL + unit EQUAL，limit 2 | 通常可用單欄位索引合併；正式環境仍須驗收，若要求複合索引才人工審核 |
| status／itemId 篩選 | 目前來源頁篩選，不增加索引；未來全庫篩選另行設計 |
| 管理狀態關聯 | 該頁 requestId masked batchGet，handlingStatus 在來源頁篩選，不需要複合索引 |

可供人工審核的候選範例位於 [索引範例](examples/firestore_supply_indexes.json.example)。不是部署設定；本次不部署索引。

正式 IAM 仍使用獨立 writer 最小資料權限，不能把 reader 加成 writer。**本階段即使配置 writer，也會拒絕 live writes**。
現行居民 Rules 允許登入使用者修改 supply_items.inventoryQty／累計數量，也允許本人修改／刪除其需求及捐贈；這是正式庫存可信性與收貨證據的阻礙。
正式啟用前需共同審查 Rules、Seed 策略、資料盤點及唯一管理中心權責；不得直接將目前本機測試成功視為正式安全可用。本次未修改任何 Rules。

## 8. UI 修改對照（本次未修改 UI）

| 目前 UI | 交付要求 |
|---|---|
| supply_page.dart 的 _post 沒帶 Authorization | 加 Firebase Bearer；不要列印含人名、UID 或 Token 的 body |
| SupplyItem／SupplyRequest itemId 為 int | Firestore 模式改獨立字串 ID DTO；來源明確區分，不能數字猜測配對 |
| 新增／補貨按鈕 | 產生一次 clientRequestId；送出中禁重按，重試保留 ID，成功後重新查詢 |
| 查詢一次載入全部 | 接 nextPageToken、載入更多及空頁仍有游標狀態 |
| 修改需求量 updateNeeded | 暫停此操作，不將 totalRequestedQty 當可編輯目標 |
| 刪除物資 | 暫停硬刪；需先決定歷史保留／停用方式 |
| 批次預留／出庫／完成／審核 | Firestore 模式暫停；使用原狀態顯示，不以 SQLite enum 填回居民文件 |
| 單筆需求處理 | 增加「開始處理」「完成處理」，依 handling.status/version 控制，附 expectedVersion/clientRequestId；成功重新查詳情。另設實際出庫按鈕呼叫 issueInventory，不能自動連動 |
| 義工／配送追蹤 | 移除新流程中的義工身分、媒合、指派與線上配送預期；實際安排與聯繫線下進行；居民狀態與管理狀態分別顯示 |
| 捐贈 | 後端已有列表／詳情，尚無管理端收貨寫入功能；不以 delivered 顯示「倉庫已收貨」 |
| issueInventory | 只有已實際出庫時才能呼叫；獨立庫存記錄，不自動完成需求或配送 |
| 失敗時 _isOfflineDemo + 本機狀態轉換 | 正式模式不得自動轉 Seed 或只更新畫面假成功；顯示錯誤／最後資料時間 |
| createdAt 等目前可能補 DateTime.now | 改 nullable／未知，不捏造歷史時間 |

## 9. 舊調度依賴與移除條件

保留、未擴充：

- 後端 `allocation_service.dart`、`dispatch_service.dart`、`station_transfer_service.dart`，DatabaseService 對應方法與 allocations／dispatches／station_transfers／stations／station_inventory 歷史表。
- API allocate／dispatch／cancelAllocation、getAllocations／getDispatches、createStationTransfer／shipStationTransfer／receiveStationTransfer／getStationTransfers。
- 最新可取得 UI 仍有 `allocation_page.dart` → `allocation_viewmodel.dart` → `AdminRepository.allocate/dispatch` 及 getAllocations/getDispatches 呼叫。
- 該版本未找到 AllocationPage 被其他畫面實際導覽呼叫的證據，但保留頁面／ViewModel／Repository 即代表不能直接認定可刪除。Station Transfer types 沒找到 Flutter 呼叫，不等於沒有其他外部 API 使用者。

SQLite 模式原防護保留；Firebase 模式上述舊調度 API 不遷移、不接新庫存，維持 API_NOT_MIGRATED 安全拒絕。
同樣列入最終停用清單：claimSupplyRequest、cancelSupplyRequestClaim、assignSupplyRequestVolunteer、dispatchSupplyRequest、completeSupplyRequest、getVolunteerClaims/getVolunteerHistory 與舊 volunteer_page.dart／volunteer_viewmodel.dart、SQLite 義工欄位及歷史。此處 dispatchSupplyRequest 是舊義工流程，也不同於舊管理出庫 adminDispatchSupplyRequest；後者在 Firestore A 模式同樣 409。本次不刪除、不開發替代義工模組。
通知只保留既有 getNotificationRecipients/sendNotification/getSentNotifications 的必要遷移，未新增配送通知、自動觸發、FCM 或另一套通知系統；不安排獨立義工／配送開發階段。
未來移除順序：組員確認停用導覽與呼叫 → 移除 UI／Repository 依賴 → 回歸測試與確認外部使用者 → 決定舊 API 退役／唯讀歷史策略 → 另案審核 Schema 移除。不能先刪歷史表。

## 10. 待確認的業務規則與檔案範圍

1. 管理中心「對外徵求目標」是否需要獨立欄位；由誰發布、與居民申請總量的關係？
2. 是否新增真正的管理中心收貨操作；一張捐贈可否分批收貨、怎麼核實、來源 pledgeId 如何保證只入庫一次？目前無此 API，不擅自新增業務。
3. 基本線下處理已按本次決策獨立保存；部分出庫、退貨、出庫後居民改單／刪單及歷史結案如需支援，須另行確認補償規則，本次不增加此類流程。
4. 取消／fulfilled 後，累計申請與承諾量是否保留歷史累計，或要另設未滿足量？目前不將它們改為待辦計數。
5. 型錄空白時居民 Seed 及登入使用者可改庫存的 Rules，正式切換前如何收斂？

新增後端：`lib/services/supply_firestore/{supply_store,firestore_supply_store,supply_service,supply_bootstrap}.dart`。
接線修改：`bin/admin_server.dart`、`bin/firebase_business_emulator_server.dart`、`lib/services/firebase/firebase_admin_auth.dart`（新增 permissions，未自動改任何角色資料）。
新增測試：`firestore_supply_service_test.dart`、`firestore_supply_handling_test.dart`、`firestore_supply_rest_test.dart`、`firestore_supply_emulator_test.dart`、`firestore_supply_http_test.dart`、`test/support/memory_supply_store.dart`。
文件與 Mock：本文件、[UI JSON](examples/firestore_supply_phase6.json)、索引候選 .example，以及 demo_to_production_roadmap.md 的最新範圍覆蓋說明。
沒有改既有業務 Service／SQLite Schema、UI、居民端或拍攝工作樹；前五階段未提交修改保留。

## 11. STEP 6.1 驗證紀錄

物資相關 59 項：核心 Mock 21、A 模式 Mock 14、REST／設定防護 10、實際本機 Firestore Emulator 9、loopback HTTP 5，均通過。Mock Firebase Auth，不宣稱正式身分／IAM／Rules 或手機端到端驗收。
完整後端回歸 **468 項通過、0 略過**；dart analyze 無 error／warning，僅既有 healthReport.dart 檔名 info。git diff --check 及 JSON 範例解析通過。本次不對正式資料操作。
前一階段 SOS 的 ABORTED retryTransaction 最小修正保留，不重複建立交易引擎。

## 12. 正式啟用前的權限條件

本次不部署 Rules。正式開啟前必須在居民完整 Rules 中確認 supply_request_handling 與 supply_operations 不允許一般客戶端讀寫（需查看進度時另行核准唯讀欄位），且沒有更寬鬆 wildcard 規則繞過；後端走獨立 writer IAM。不能以一般居民被後端 API 拒絕，宣稱已驗證正式 Rules。現有供應項目可由居民修改庫存／Seed 的問題同樣仍待審查；正式 writer 仍被 SUPPLY_LIVE_WRITES_NOT_APPROVED 拒絕。
