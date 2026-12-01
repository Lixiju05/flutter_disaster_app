# 捐贈確認收貨（STEP 9，本機驗收）

本次新增契約取代 STEP 6「收貨尚未核准」限制。僅完成本機 Mock／Emulator；不表示已核准雲端寫入、Rules 或 IAM。

## API

根路徑 POST，`Authorization: Bearer <Firebase ID Token>`，需有效 Firebase 管理員、啟用角色及 `inventory.write`。前端不得傳入操作管理員身分。沿用 `SUPPLY_WRITES_ENABLED`；live bootstrap 仍拒絕未核准寫入，不改全域 FIREBASE_READ_ONLY。

```json
{"type":"confirmSupplyPledgeReceipt","pledgeId":"synthetic-pledge-1","receivedQty":3,"expectedVersion":0,"clientRequestId":"receipt-unique-uuid"}
```

所有 ID 為 string；receivedQty 為 1–9007199254740991 的整數，不能字串／浮點。expectedVersion 為整數；未驗收 0，已驗收 1。

```json
{"success":true,"source":"firestore","data":{"pledgeId":"synthetic-pledge-1","itemId":"synthetic-item-1","unit":"瓶","pledgedQty":5,"receivedQty":3,"receiptStatus":"received","version":1,"stockQty":5,"inventoryQty":5,"reservedQty":0,"availableQty":5,"stationId":"OFFICE001","residentStatus":"delivered","replayed":false,"semantics":"operation_result"}}
```

相同管理員／clientRequestId／完整 payload 重試回 200，replayed=true，沒有第二次入庫。這是操作收據，成功後重查捐贈詳情、庫存及異動紀錄。逾時／503 不換 ID 重送；改數量或改管理員卻重用 ID 回409。

## STEP 11.5 A Final 合法收貨來源

明確允許 resident status 為 pledged 或 delivered 的新實收；不要求 Android 新增送達按鈕。居民取消或未知狀態仍拒絕，既有 received 收據不得重複建立。管理端實收與居民 status 分開，不能把確認實收描述為居民自行送達。UI 必須輸入實收量並確認現場收到實物；既有 API payload、認證、交易、nonce、版本契約不變，沒有新增可繞過權限的旗標。未驗證離線 offer 不可直接入庫。

## 資料及原子性

- `supply_pledges/{pledgeId}`：居民資料唯讀，原 qty、status、userId、pledgedAt 不覆寫；pledged 或 delivered 均不自動入庫，cancelled/未知狀態拒絕新收貨。
- `supply_pledge_receipts/{pledgeId}`：管理端一次驗收記錄，欄位 schemaVersion:int=1、pledgeId:string、itemId:string、unit:string、pledgedQty:int（驗收時承諾快照）、receivedQty:int、status:string=received、version:int=1、receivedAt:Firestore Timestamp、receivedByAdminUid:string、operationId:string。
- `supply_items/{itemId}.inventoryQty`：原庫存 + receivedQty；驗證既有庫存合法、物資存在、居民捐贈單位與主檔一致，不做單位換算、不建立新物資、不更新 totalRequestedQty／totalPledgedQty。
- `supply_operations/{clientRequestId}`：與既有異動紀錄共用，type=confirmSupplyPledgeReceipt、pledgeId、itemId、qty（正入庫量）、beforeQty、afterQty、actorFirebaseUid、fingerprint、result、createdAt。

三份管理端寫入在同一 Firestore Transaction 提交。交易同時讀原捐贈，居民取消或改動與確認競爭時會衝突重讀，不覆蓋居民資料。第二次新操作／新 ID 即使 expectedVersion=1 也拒絕，避免重複實收。

本版每筆捐贈**一次最終驗收**，實收可小於或大於承諾；不另建分批收貨、退貨、撤銷或補償流程。若後續另收到差額，需另行確認受控業務契約。不能把同一物資先手動補貨，再按收貨重複入庫；系統無法靠姓名猜測兩次實體入庫相同。

## 查詢相容性

沿用 getSupplyPledges / getSupplyPledgeById；保留原欄位，新增 `receipt` 與明確的 `warehouseReceiptVerified:bool`。

```json
{"pledgeId":"synthetic-pledge-1","qty":5,"unit":"瓶","status":"delivered","warehouseReceiptVerified":false,"receipt":{"status":"pending","version":0,"receivedQty":null,"receivedAt":null,"receivedByAdminUid":null}}
```

驗收後 receipt 包含快照數量、實收數量、時間（UTC ISO8601）、管理員 UID、operationId、itemId、unit；warehouseReceiptVerified=true。false 只表示沒有本系統的已驗證收貨紀錄，**不推斷過去是否曾人工入庫**。歷史資料不得自動補收貨。

沿用 getInventoryMovements，可用 itemId 篩選，data 陣列新增 pledgeId:string?。來源頁篩選可能出現空頁但有 nextPageToken，仍可續頁；不假稱全庫搜尋。

## 錯誤

| HTTP | code | UI 行為 |
|---|---|---|
|401/403|管理員認證／角色／inventory.write 拒絕|重新登入或提示權限，不假成功|
|400|SUPPLY_QUANTITY_INVALID / CLIENT_REQUEST_ID_REQUIRED|修正輸入，不寫入|
|404|SUPPLY_NOT_FOUND / SUPPLY_ITEM_NOT_FOUND|重新整理，不自動改查 SQLite|
|409|PLEDGE_RECEIPT_CONFLICT|已收貨或版本不符；重讀，不再新增入庫|
|409|PLEDGE_RESIDENT_STATE_CONFLICT|已取消／狀態不合法，不收貨|
|409|SUPPLY_ITEM_METADATA_MISMATCH|單位契約不符，人工核對，不猜測換算|
|409|SUPPLY_IDEMPOTENCY_CONFLICT|識別碼已用於不同操作，不換 ID 盲目重試|
|409|PLEDGE_RECEIPT_SCHEMA_INVALID / SUPPLY_QUANTITY_OVERFLOW|資料契約或數量錯誤，停止操作|
|503/504|SUPPLY_COMMIT_UNCONFIRMED / SUPPLY_TIMEOUT|保留原 ID、數量及版本重試，再查詳情|

## UI 與部署界線

物資管理 → 捐贈登記 → 確認實收 → 輸入實際收到數量 → 勾選已實際送達管理中心 → 確認實收並入庫。成功後該筆不再顯示收貨按鈕；詳情保留承諾／實收、時間、管理員。單純點開始／完成物資需求不入庫，也不出庫。

居民不得寫 supply_pledge_receipts / supply_operations 或管理庫存。IAM 伺服器存取與居民 Rules 不同；本輪不部署 Rules、不擴大 IAM。正式上線前必須審查居民既有 supply_items 寫入權限，不能只靠 UI 隱藏；需另行在測試專案核准收貨與 Rules 驗收。本次不重用先前 staging manifest 授權。


## STEP 11.5 A Final Patch 顯示契約

中心列表統一待收貨（pledged/delivered 且無合法收據）、已收貨、已取消；收據優先，不能因原 status 後改 cancelled 抹除實際入庫。receiptStatus 聯接篩選、分頁與選擇性通知見 [最終流程](step115a_final_donation_workflow.md)。確認收貨成功後允許另開個別通知，但不自動發送、不把通知失敗納入已提交的入庫交易，也不更改此 API payload。
