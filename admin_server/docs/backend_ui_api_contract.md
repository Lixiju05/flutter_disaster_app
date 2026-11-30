# 管理端後端統一交付契約

本文件索引目前實際路由；細部欄位、nullable、範例與 Mock 以各模組文件為準，不新增平行 API。只完成本機後端與部分 staging 驗收，不能作為正式切換授權。

## 通用格式與驗證

- 根路徑 POST，Content-Type: application/json；JSON 頂層必須為 object，type 為非空 string。無效格式 400/INVALID_REQUEST，不回傳原始輸入。
- Firebase 模式登入支援 `{"type":"login","idToken":"<Firebase ID Token>"}` 或 `username/password`（username 是 Auth Email）。成功保留 success/token/username/zoneId，新增 authSource/adminUid/permissions/tokenType；zoneId=null。密碼與 Token 不得記錄。此 token 是 Firebase ID Token，不能使用服務帳號 OAuth Token。
- 後續 `Authorization: Bearer <ID Token>`。每次查帳號狀態與 admin_roles；角色必須 admin、enabled=true、具備下表 permission。users 文件不是角色授權。
- 401：過期/無效/撤銷登入，交由 Firebase SDK 刷新或重新登入；403：角色/權限拒絕。失敗不得降級 SQLite。SQLite 模式仍是獨立舊 Session，不接受 UID/整數 ID 自動轉換。
- 成功通常 `{success:true,source:"firestore",data:...}`；Firebase 登入及服務健康檢查例外。不要強制所有 data 都解析成陣列。
- 錯誤 `{success:false,code:string,message?:string,source?:"firestore"}`；按 HTTP 與 code 判斷，不依 message 文案判斷成功。
- 輸入 ID/游標均 string；ID 格式依模組驗證，禁止 SQLite ID/姓名/電話配對。時間 UTC ISO 8601 或 null，未知 GPS 是 null，不補 0,0。數量整數，不能傳字串/布林/浮點；寫入 qty>0，最高安全整數 9007199254740991。
- 所有新寫入有 clientRequestId:string；相同操作重送保留同一 ID、payload、expectedVersion。200/replayed 都是操作收據，不是最新快照；成功後重新查詳情/庫存/歷史。409 版本衝突先讀詳情；commit 結果不明時保留 ID 重試，不能換 ID 重扣庫存。
- 查詢 limit 預設25，1–100；pageToken? 是不透明字串，禁止列印/拼接/自行解析。首次不帶 Token，後續原樣帶回並維持 limit/篩選。空頁仍可能有 nextPageToken，不能停止整個搜尋。

## STEP 9 收貨補充

`confirmSupplyPledgeReceipt` 已實作，需 inventory.write；pledgeId、receivedQty、expectedVersion、clientRequestId。一次驗收與庫存／異動同交易；允許 pledged 或 delivered 由管理員確認實物及實收量，兩種居民狀態都不會自動入庫，原 status 不覆寫。詳見 [完整契約](supply_pledge_receipt_api.md)。此前「收貨未核准／409」描述由本節取代；正式雲端寫入仍未啟用。

## 路由與資料形狀

| type | 主要 request（所有欄位型別見下文） | data/權限 |
|---|---|---|
| getServiceStatus | type | 非敏感能力旗標；不是雲端可用性的證明，不需要 Token |
| getFirebaseUsers | limit?,pageToken? | object:{users:User[],nextPageToken:string?}；users.read |
| getFirebaseUserById | uid | User；users.read；email/phone 僅另具 users.contact.read 時回傳，無 includeContact 參數 |
| searchFirebaseUsers | keyword,searchField?=name/area,limit?,pageToken? | object:{users,nextPageToken,searchScope:"collection",searchMode:"exact",caseSensitive:true,readTime}；users.read |
| getFirebaseHealthReports | limit?,pageToken?,status?,keyword? | object:{reports:Health[],nextPageToken,scannedCount,...}；health.read |
| getFirebaseSosReports | 同健康查詢 | 同一 health_reports 來源頁的 sos=true；不是獨立案件表；health.read |
| getFirebaseHealthReportById | uid | Health；health.read |
| getSosEvents | limit?,pageToken?,handlingStatus?,residentState? | object:{events:Sos[],nextPageToken,readTime}；sos.read |
| getSosEventById | sosEventId | object:{event:Sos}；sos.read |
| getSosEventActions | sosEventId,limit?,pageToken? | object:{sosEventId,actions:Action[],nextPageToken,readTime}；sos.read |
| startSosEventProcessing / completeSosEventProcessing | sosEventId,expectedVersion,clientRequestId | object:{sosEventId,operationId,handlingStatus,version,replayed,semantics:"operation_result"}；sos.write |
| getFirestoreDashboard | SOS 列表參數 | object:{events,markers,counts,pageCounts,countsScope,total,statisticsStatus,statisticsError,...}；dashboard.read+sos.read |
| getInventory / getStationInventory | limit?,pageToken?；後者 stationId?只能 OFFICE001 | Inventory[]；supply.read |
| getInventoryById | itemId | Inventory；supply.read |
| getSupplyRequestDetails / getRequestsByAdmin | limit?,pageToken?,status?,itemId?,handlingStatus? | Request[]；supply.read |
| getSupplyRequestById | requestId | Request；supply.read |
| getSupplyRequestActions | requestId,limit?,pageToken? | 管理操作陣列；supply.read |
| getSupplyPledges / getSupplyPledgeById | 列表 limit?,pageToken?,status?,itemId?；詳情 pledgeId | Pledge[] / Pledge；supply.read |
| getInventoryMovements | limit?,pageToken?,itemId? | 異動陣列；supply.read |
| addInventory | name,category,unit,stockQty,clientRequestId | 庫存操作收據；inventory.write |
| updateStock / issueInventory | itemId,qty,unit?,clientRequestId | 入庫/獨立出庫操作收據；inventory.write |
| addSupplyRequest | userId,itemId,qty或quantity,requestId?,unit?,clientRequestId | 代登居民申請收據；supply.requests.write |
| updateSupplyRequest | requestId,qty或quantity,expectedQuantity?,clientRequestId | 數量變更收據；supply.requests.write |
| updateSupplyRequestStatus | requestId,status="cancelled",clientRequestId | 取消收據；supply.requests.write；不接受 fulfilled 映射 |
| startSupplyRequestProcessing / completeSupplyRequestProcessing | requestId,expectedVersion,clientRequestId | 純 handling 操作收據；supply.requests.write；不扣庫存 |

完整物資列表是 `data:[]`，nextPageToken/collection/scannedCount/filterScope 在頂層；不能沿用 users 的 `data.users` 解析。物資詳情 data 是 object。舊 getAllUsers/getUser/searchUsers 與健康 alias 仍保留相容形狀，但新 UI 優先使用明確命名 API，避免來源混淆。

## DTO 與狀態

| DTO | 穩定 ID／欄位型別／nullable |
|---|---|
| User | uid:string（文件路徑）；name/area/registeredAt:string?；詳情額外 email/phone:string? 受權限控制。area 是居住地，不是災時位置 |
| Health | uid:string；eventId/name/status/description/reportTime:string?；sos:bool?；latitude/longitude:number?；location:{source,precision,freshness,capturedAt:null,isRealtime:false}；dataQuality:string[]。status 可為安全/輕傷/重傷/未宣告，未知不當成安全 |
| Sos | sosEventId/reporterUid:string、schemaVersion:int、name:string?；resident:{state:active/withdrawn,healthStatus/description/reportedAt/withdrawnAt:string?,location:{latitude/longitude/accuracyMeters:number?,capturedAt/source:string?}}；handling:{status:pending/processing/completed,version:int,startedAt/completedAt/updatedAt:string?} |
| Action | sosEventId/operationId/action:string；actorSource=firebase、actorFirebaseUid:string、actorAdminId:null（舊紀錄可能是 int）；fromStatus/toStatus:string、fromVersion/toVersion:int、actedAt:string? |
| Inventory | itemId/id/name/unit/category:string 或缺資料時 nullable（詳見原 DTO）；inventoryQty/stockQty/availableQty:int?；reservedQty=0、stationId="OFFICE001"、reservationMode="none"；totalRequestedQty/totalPledgedQty:int?、neededQty:null、dataQuality:string[]。無效庫存不能當0 |
| Request | requestId:string；userId/userName/itemId/itemName/unit:string?；qty/quantity:int?；status:pending/fulfilled/cancelled或原始未知；createdAt/updatedAt:string?；handling:{schemaVersion:2,mode:"status_only",status:pending/processing/completed,version:int,startedAt/completedAt/startedByAdminUid/completedByAdminUid:string?} |
| Pledge | pledgeId:string、userId/userName/itemId/itemName/unit:string?、qty:int?、status:pledged/delivered/cancelled或原始未知、pledgedAt/updatedAt:string?、warehouseReceiptVerified:null。delivered 不代表中心入庫 |

SOS handling 與 resident.state 分離；撤回後重新求救需要居民端新事件 ID，不從 health_reports 自行生成案件。A 模式 handling 與居民 status 分離；completed 不代表已配送/已出庫/居民 fulfilled。issueInventory 不自動完成申請、不改 totalRequestedQty。

## 分頁與統計限制

- SOS 依 resident.reportedAt DESC、__name__ DESC；actions 依 actedAt DESC、__name__ DESC。有簽章/期限/篩選綁定的快照游標，失效回首頁並清空舊列表。
- users 一般列表用上游游標、ID ASC；精確搜尋用固定快照游標。name/area 是大小寫相符的全值匹配，不是 contains/模糊搜尋。
- 健康 status/keyword/sos、物資 status/itemId/handlingStatus 與歷史的篩選是來源頁篩選；必須保留 nextPageToken。不能以一頁空結果宣稱全庫無資料。
- Dashboard 只計 sos_events。countsScope=collection 且 statisticsStatus=ok 才是全庫統計；否則只顯示 pageCounts 與錯誤提示。markersScope=page，只含有效 GPS；無座標仍納入列表與統計。健康 SOS 旗標/mesh 不能合併成案件數。

## 錯誤與停用功能

| HTTP | 代表 code／UI 行為 |
|---|---|
| 400 | INVALID_REQUEST、INVALID_ARGUMENT、SOS_INVALID_ARGUMENT、SUPPLY_QUANTITY_INVALID、游標無效/過期；修正輸入或回首頁 |
| 401/403 | ADMIN_* / ADMIN_PERMISSION_DENIED；刷新登入或顯示無權限，不改本機業務狀態 |
| 404 | SOS_NOT_FOUND、SUPPLY_*_NOT_FOUND、Firebase 使用者/健康詳情不存在；不查 SQLite 代替 |
| 409 | SOS_VERSION_CONFLICT/STATE_CONFLICT/WITHDRAWN/IDEMPOTENCY_CONFLICT/RETRY_REQUIRED、SUPPLY_HANDLING_CONFLICT/RESIDENT_STATE_CONFLICT/IDEMPOTENCY_CONFLICT、INSUFFICIENT_STOCK；重新查詢，避免盲目新 ID 重試 |
| 409 | API_NOT_MIGRATED、SUPPLY_WORKFLOW_CONTRACT_REQUIRED、PLEDGE_RECEIPT_CONTRACT_REQUIRED、MANAGEMENT_DEMAND_CONTRACT_REQUIRED；停用對應按鈕，不是假成功 |
| 429 | *_BUSY／配額；有界延後，保留資料過期提示 |
| 503/504 | *_DISABLED、*_UNAVAILABLE、*_TIMEOUT、*_QUERY_INDEX_REQUIRED、*_COMMIT_UNCONFIRMED、SUPPLY_LIVE_WRITES_NOT_APPROVED；禁止替換 DEMO 資料。提交不明保留原 clientRequestId |

舊 adminDispatchSupplyRequest/adminCompleteSupplyRequest/allocate/dispatch 不是新 A 模式別名。義工、跨中心調度、配送追蹤不交付；程式與歷史保留。通知/逆地理編碼在 Firebase 管理模式仍有 API_NOT_MIGRATED，屬既有需求的尚未整合部分，不宣稱全部管理端完成。

## 可直接交付的 JSON 與完整契約

- [SOS 五支 API](sos_events_api.md)：完整 request/response、列舉、歷史、nullable、索引及游標。
- [登入/使用者/健康/Dashboard](firebase_business_phase5.md)、[STEP 7 限制](step7_integration_acceptance.md)。
- [物資/A 模式](firestore_supply_phase6.md)：所有讀寫、Schema、錯誤、獨立出庫及狀態政策。
- [使用者 API](firebase_users_api.md)、[健康 Reader](firebase_health_reports_api.md)。
- UI Mock：[使用者/登入等](examples/firebase_business_phase5.json)、[物資](examples/firestore_supply_phase6.json)。全部是合成範例，不是 Firebase 成功證明或正式 Seed。

前端示意（偽碼；不修改 Flutter）：先 Firebase Auth 登入→以 ID Token 呼叫後端 login→保存 authSource/adminUid/permissions→帶 Bearer 呼叫 detail→按使用者操作生成一次 UUID→以 detail.version 送 start/complete→200後重新查 detail/actions。庫存按鈕走獨立 issueInventory，永遠不綁在開始/完成事件上。

## STEP10.4 既有 mesh 物資契約接入

新增受 supply.read 保護的 getMeshSupplyPackets（POST、limit/pageToken），只讀既有 mesh_supply_packets，逐筆UUID精確對照 supply_requests／supply_pledges；gatewayUid不當作者、不自動入出庫。UI「離線登記」依已載入交換分組，不當全庫統計。完整nullable、去重／信任邊界、真實Reader結果及跨組風險見 [STEP10.4驗收](step104_acceptance.md)。原A模式、實際出庫與實際收貨契約不變。

## STEP10.5 Admin Notice

公告協定直接沿用通訊組 ADMIN_NOTICE_V1：瀏覽器純Dart簽章／加密，以Firebase使用者ID Token經Security Rules原子建立admin_notices及admin_notice_records；私鑰不傳Dart Server。既有登入及admin_roles角色驗證保留，另需通訊組admins角色，不能用Service Account代替。舊sendNotification/getSentNotifications仍是舊版紀錄，不自動改別名或聲稱手機收到。正式唯讀入口禁止所有發布／更正／撤回；完整格式、限制、測試及啟動見 [STEP10.5驗收](step105_acceptance.md)。


## STEP10.6 Mesh 離線災情

新增 `getMeshReports`（limit/pageToken，來源頁 status/sos 篩選，精確 reporterHandle 搜尋）及 `getMeshReportByHandle`，均需 Firebase 管理員 Token 與 health.read。新 `MESH_REPORTS_ENABLED` 預設停用；啟用時仍需原 Firebase／Supply Reader 條件。不提供 Mesh 寫入或捏造 SOS 案件生命週期。

Reporter Handle 不是 UID，Gateway UID 不是原作者；僅驗章且唯一登記公鑰相符才提供有警告的精確 UID 查閱。分頁空結果仍保留游標、統計明確是來源頁／已載入 Handle 數；Mesh 不直接加進線上居民或 SOS 全庫統計。來源只存最新快照，完整 API JSON、nullable、錯誤碼、簽章覆蓋與真機缺口見 [STEP10.6 驗收](step106_acceptance.md)。


## STEP10.7.1 收尾

API、Auth、A模式、Admin Notice V1及Mesh回應欄位未重新設計。Mesh新增既有raw DEFLATE／zlib原始簽章相容與16KiB expanded資源上限；損毀仍維持未驗證，不創造SOS事件ID。物資頁頂部重新整理現在依選取來源刷新Mesh，非誤刷捐贈。完整測試與正式唯讀邊界見[最終驗收](step1071_acceptance.md)，真機操作及需另核准項目見[device plan](step107_device_test_plan.md)。


## STEP 11.5 A Final Patch：管理端待收貨

getSupplyPledges 新增可選 receiptStatus=awaiting_receipt/received/cancelled/unknown；awaiting_receipt 包括未實收 pledged 與 delivered。原 status 仍居民原始列舉，不能傳 awaiting_receipt 取代它。effectiveStatus 改為上述管理端狀態，合法 received 優先。聯接收據後在來源頁篩選，保留 pagination=source_page、scannedCount、nextPageToken；空頁不代表無後續。非法狀態 400 SUPPLY_STATUS_INVALID。舊 UI 應改四篩選，不再獨立列 pledged。收貨 API、交易及居民 status 不變，詳見 [流程／Mock JSON](step115a_final_donation_workflow.md)。

收貨後的發送通知是獨立可取消操作，以原 userId 精確查人並預選；用實收 receivedQty，不換成承諾 qty。沿用 Admin Notice V1，沒有新增通知 API 或手機送達保證。
