# SQLite Schema 契約盤點（2026-11-19）

本文件來自目前 Dart 原始碼及全新記憶體 SQLite 的 DDL 中繼資料，**不是正式 admin.db 的盤點**。未開啟或複製正式 DB，未實作 Migration、權限調整或 API 修改。第一階段的五個未提交檔案保留；本階段僅擴充 production_database.dart 的唯讀驗證。

## 來源與範圍

- 主 Schema：`lib/database/database_service.dart` 的 `init`、`createStationTransferSchema`、`ensureSupplyRequestSchema`。
- SQL：同檔所有資料存取／Seed，以及 `bin/admin_server.dart`、`services/supply` 全部 Service、`services/integration_database.dart`。
- Backend Model：`core/models/admin.dart`、`user.dart`、`healthReport.dart`、`emergency_request.dart`、`supply.dart`、`supply_request.dart`、`report_location.dart`、`firebase_user.dart`、`firestore_health_report.dart`，另含 `pledge_service.dart` 的 SupplyPledge。
- `lib/server.dart` 只有範例 calculate，沒有 SQL。Firebase／通知 REST 模組不是主 SQLite；Firestore write 物件的 `update` 不是 SQL UPDATE。沒有為它建立 SQLite 表。
- 額外檢查登入 UI 的 zoneId 消費方式，僅分析、不修改 Flutter。
- 同時盤點 `lib/core/models` 的 12 個 Flutter DTO；下方列出與後端契約不同的地方，沒有修改其實作。

## 重要發現

1. **admins.zoneId 缺少主建表契約**：Admin Model 要求 zoneId，toMap 包含它，fromMap 對 NULL／缺值回傳 unknown；登入原樣回傳 zoneId，getZoneIdByAdmin 明確 SELECT 它。但主 CREATE 不包含，insertAdmin 也只寫 username/password，會忽略 Model 的 zoneId。8085 自己補欄位不等於正式 Schema 已補。
2. **getHotZones 是已知不相容 SQL**：查 supply_requests.gridId／zoneId，兩欄均不存在，也未有別名或 Migration。Repository 後端搜尋只找到定義，未找到正式路由或呼叫；不能為此舊方法自動新增欄位或填 GPS 轄區。需先決定停用或另案重寫。
3. **SupplyRequest 是建立需求用的子集合 Model**：未包含 stationId、指派／出庫／審核等所有持久化欄位；getSupplyRequestDetails／任務 Service 用 raw SQL 回傳擴充資料。不能以此 Model round-trip 整列後覆寫，否則可能丟失欄位。此階段不更改 API。
4. **receiverAdminId 語意未統一**：SQLite 為 TEXT，舊查詢以字串精確比對，管理端 adminId 偏向 username；新 Session 以 admins.id 整數識別。不能直接將 TEXT 欄位改成整數 FK 或猜測歷史值對應。
5. **庫存雙來源是業務遺留，不是缺欄位**：有效庫存使用 OFFICE001.station_inventory；舊 inventory.stockQty/reservedQty、InventoryService、allocate/dispatch 仍存在。舊寫入有單中心防護，但不應把 Schema Migration 當成庫存搬移或啟用舊寫入。
6. **derived 欄位不是實體欄位**：itemId 在 inventory 的實體名稱為 id；availableQty、itemName、stationName、fromStationName、toStationName、requestCount、totalQty 是運算或 JOIN alias。不要因此新增重複欄位。
7. **可空值與 Model 不完全對齊**：users 多數 TEXT 允許 NULL，但 AppUser.fromJson 使用必填型別；DB row mapper 以空字串／目前時間補值。HealthReport／SOS／需求則明確保留 nullable GPS、事件時間與 address。歷史 NOT NULL GPS Schema 無法可靠保存未知位置，需要另案審查重建表的 Migration，不能補 0。
8. **SQLite 與 Firebase 身分不同**：AppUser 的 SQLite ID 與 Firebase 文件路徑 UID 不自動配對。FirebaseUser／FirestoreHealthReport 是獨立 DTO，後者 eventId、sos、dataQuality 沒有對應新增 SQLite 欄位；不是資料同步。
9. **關聯完整性有限**：只有 station_inventory／station_transfers 有宣告 FK，其他關聯多由 Service 檢查。沒有在正式初始化明確啟用並驗證 PRAGMA foreign_keys；宣告與實際執行不同。不得未掃描 orphan 就直接改啟用策略。
10. **NULL 唯一鍵風險**：多數 TEXT PRIMARY KEY／UNIQUE 並未明確 NOT NULL，SQLite 對 NULL 的行為不能視為業務 ID 一定有效；現階段不自動改約束或清理資料。
11. **既有 Flutter SQLite DTO 的 nullable／回應差異**：HealthReport.fromJson 要求非空 reportTime 並 DateTime.parse，但後端允許 NULL；SQLite EmergencyRequest 仍把未知座標補 0、未知 sentAt 補目前時間。這不應以 Migration 補假資料解決，需另行協調 DTO；新 Firestore DTO 不採這種 fallback。
12. **另一條登入解析鏈的 adminId 差異**：LoginResponse／auth_repository 要求 adminId，但正式登入回 username、token、zoneId，沒有 adminId。現有 login_page 直接處理回應，不代表另一條解析鏈已相容；應先決定 API 語意，不能據此新增 admins.adminId 實體欄位。

## 完整表／欄位目錄

以下合成目錄包含目前 additive 欄位；admins.zoneId 是**契約要求／8085 fixture 補充**，不代表主 CREATE 已有它。INTEGER PRIMARY KEY 的 PRAGMA notnull 可能顯示 0，並不表示可儲存 NULL rowid；自動索引名稱是合成 SQLite 的產物。所有未列 FK 的表都沒有主 DDL 宣告的 FK。

### admins

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| username | TEXT | False | — | NULL／未指定 | 主 CREATE |
| password | TEXT | False | — | NULL／未指定 | 主 CREATE |
| zoneId | TEXT | False | — | NULL／未指定 | 契約／8085；主 CREATE 缺少 |

外鍵：無宣告。

索引：

- `sqlite_autoindex_admins_1`：(username)，unique=True，origin=u，partial=False。

### allocations

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| itemId | INTEGER | False | — | NULL／未指定 | 主 CREATE |
| zoneId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| quantity | INTEGER | False | — | NULL／未指定 | 主 CREATE |
| status | TEXT | False | — | NULL／未指定 | 主 CREATE |
| createdAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- 無獨立索引；INTEGER PRIMARY KEY 使用 rowid。

### emergency_requests

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| emergencyId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| userId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| userName | TEXT | False | — | NULL／未指定 | 主 CREATE |
| phone | TEXT | False | — | NULL／未指定 | 主 CREATE |
| latitude | REAL | False | — | NULL／未指定 | 主 CREATE |
| longitude | REAL | False | — | NULL／未指定 | 主 CREATE |
| address | TEXT | False | — | NULL／未指定 | 主 CREATE |
| status | TEXT | False | — | NULL／未指定 | 主 CREATE |
| receiverAdminId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| hopCount | INTEGER | False | — | 0 | 主 CREATE |
| sentAt | TEXT | False | — | NULL／未指定 | 主 CREATE |
| receivedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- `sqlite_autoindex_emergency_requests_1`：(emergencyId)，unique=True，origin=u，partial=False。

### health_reports

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| uuid | TEXT | False | — | NULL／未指定 | 主 CREATE |
| reporterId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| name | TEXT | False | — | NULL／未指定 | 主 CREATE |
| phone | TEXT | False | — | NULL／未指定 | 主 CREATE |
| bloodType | TEXT | False | — | NULL／未指定 | 主 CREATE |
| status | TEXT | False | — | NULL／未指定 | 主 CREATE |
| description | TEXT | False | — | NULL／未指定 | 主 CREATE |
| lat | REAL | False | — | NULL／未指定 | 主 CREATE |
| lng | REAL | False | — | NULL／未指定 | 主 CREATE |
| address | TEXT | False | — | NULL／未指定 | 主 CREATE |
| reportTime | TEXT | False | — | NULL／未指定 | 主 CREATE |
| receiverAdminId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| hopCount | INTEGER | False | — | 0 | 主 CREATE |
| receivedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- `sqlite_autoindex_health_reports_1`：(uuid)，unique=True，origin=u，partial=False。

### inventory

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| name | TEXT | False | — | NULL／未指定 | 主 CREATE |
| category | TEXT | False | — | NULL／未指定 | 主 CREATE |
| unit | TEXT | False | — | NULL／未指定 | 主 CREATE |
| stockQty | INTEGER | False | — | 0 | 主 CREATE |
| reservedQty | INTEGER | False | — | 0 | 主 CREATE |
| neededQty | INTEGER | False | — | 0 | 主 CREATE |
| updatedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- 無獨立索引；INTEGER PRIMARY KEY 使用 rowid。

### station_inventory

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| stationId | TEXT | True | 1 | NULL／未指定 | 主 CREATE |
| itemId | INTEGER | True | 2 | NULL／未指定 | 主 CREATE |
| stockQty | INTEGER | True | — | 0 | 主 CREATE |
| reservedQty | INTEGER | True | — | 0 | 主 CREATE |
| updatedAt | TEXT | True | — | NULL／未指定 | 主 CREATE |

外鍵：itemId → inventory.id（UPDATE NO ACTION／DELETE NO ACTION）；stationId → stations.stationId（UPDATE NO ACTION／DELETE NO ACTION）。

索引：

- `sqlite_autoindex_station_inventory_1`：(stationId,itemId)，unique=True，origin=pk，partial=False。

### station_transfers

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| transferId | TEXT | False | 1 | NULL／未指定 | 主 CREATE |
| fromStationId | TEXT | True | — | NULL／未指定 | 主 CREATE |
| toStationId | TEXT | True | — | NULL／未指定 | 主 CREATE |
| itemId | INTEGER | True | — | NULL／未指定 | 主 CREATE |
| qty | INTEGER | True | — | NULL／未指定 | 主 CREATE |
| status | TEXT | True | — | NULL／未指定 | 主 CREATE |
| createdBy | TEXT | True | — | NULL／未指定 | 主 CREATE |
| createdAt | TEXT | True | — | NULL／未指定 | 主 CREATE |
| shippedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |
| receivedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：itemId → inventory.id（UPDATE NO ACTION／DELETE NO ACTION）；toStationId → stations.stationId（UPDATE NO ACTION／DELETE NO ACTION）；fromStationId → stations.stationId（UPDATE NO ACTION／DELETE NO ACTION）。

索引：

- `station_transfers_source_status`：(fromStationId,status)，unique=False，origin=c，partial=False。

- `station_transfers_destination_status`：(toStationId,status)，unique=False，origin=c，partial=False。

- `sqlite_autoindex_station_transfers_1`：(transferId)，unique=True，origin=pk，partial=False。

### stations

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| stationId | TEXT | False | 1 | NULL／未指定 | 主 CREATE |
| name | TEXT | True | — | NULL／未指定 | 主 CREATE |
| type | TEXT | True | — | NULL／未指定 | 主 CREATE |
| lat | REAL | True | — | NULL／未指定 | 主 CREATE |
| lng | REAL | True | — | NULL／未指定 | 主 CREATE |
| address | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- `sqlite_autoindex_stations_1`：(stationId)，unique=True，origin=pk，partial=False。

### supply_requests

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | INTEGER | False | 1 | NULL／未指定 | 主 CREATE |
| requestId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| userId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| itemId | INTEGER | False | — | NULL／未指定 | 主 CREATE |
| qty | INTEGER | False | — | NULL／未指定 | 主 CREATE |
| stationId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| lat | REAL | False | — | NULL／未指定 | 主 CREATE |
| lng | REAL | False | — | NULL／未指定 | 主 CREATE |
| address | TEXT | False | — | NULL／未指定 | 主 CREATE |
| status | TEXT | False | — | NULL／未指定 | 主 CREATE |
| createdAt | TEXT | False | — | NULL／未指定 | 主 CREATE |
| receiverAdminId | TEXT | False | — | NULL／未指定 | 主 CREATE |
| hopCount | INTEGER | False | — | 0 | 主 CREATE |
| receivedAt | TEXT | False | — | NULL／未指定 | 主 CREATE |
| volunteerId | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| claimedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| completedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reportedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| assignmentType | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| assignedBy | INTEGER | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reservedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| dispatchedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| dispatchedBy | INTEGER | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| completedBy | INTEGER | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reviewStatus | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reviewReasons | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reviewedBy | INTEGER | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reviewedAt | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |
| reviewNote | TEXT | False | — | NULL／未指定 | ensureSupplyRequestSchema |

外鍵：無宣告。

索引：

- `sqlite_autoindex_supply_requests_1`：(requestId)，unique=True，origin=u，partial=False。

### users

| 欄位 | 宣告型別 | DDL NOT NULL | PK 次序 | Default | 來源 |
| --- | --- | --- | --- | --- | --- |
| id | TEXT | False | 1 | NULL／未指定 | 主 CREATE |
| name | TEXT | False | — | NULL／未指定 | 主 CREATE |
| phone | TEXT | False | — | NULL／未指定 | 主 CREATE |
| area | TEXT | False | — | NULL／未指定 | 主 CREATE |
| emergencyContactName | TEXT | False | — | NULL／未指定 | 主 CREATE |
| emergencyContactPhone | TEXT | False | — | NULL／未指定 | 主 CREATE |
| emergencyContactRelation | TEXT | False | — | NULL／未指定 | 主 CREATE |
| bloodType | TEXT | False | — | NULL／未指定 | 主 CREATE |
| medicalInfo | TEXT | False | — | NULL／未指定 | 主 CREATE |
| registeredAt | TEXT | False | — | NULL／未指定 | 主 CREATE |

外鍵：無宣告。

索引：

- `sqlite_autoindex_users_1`：(id)，unique=True，origin=pk，partial=False。

## CHECK／預設值補充

- station_transfers：qty > 0；status 僅 reserved/shipped/received；來源與目的不可相同。
- supply_requests.assignmentType：NULL 或 self_claimed/admin_assigned；reviewStatus：NULL 或 needs_review/approved。上表以欄位中繼資料呈現，CHECK 須另看原始 additive SQL。
- station_inventory 的 stockQty/reservedQty 雖 NOT NULL 且 default 0，沒有 DDL CHECK 防止負數或 reserved > stock；目前依 Service 條件更新保護。
- 沒有 schema_version／schema_migrations 應用表；sqlite_sequence 為 AUTOINCREMENT 的 SQLite 內部表，不是 Migration 版本表。

## Model／SQL 使用矩陣

| 表／Model | 實際讀寫與差異 |
| --- | --- |
| admins / Admin | 登入 username/password 比對、Session 存在性 id 查詢、zoneId 回應；Admin.toMap 比 insertAdmin 寫入欄位多 zoneId。 |
| users / AppUser | insertUser 寫全部 Model 欄位；getUser/getAllUsers/searchUsers/災民彙整讀取，SQLite id 不等於 Firebase UID。 |
| health_reports / HealthReport | 寫入 uuid/reporterId/name/phone/bloodType/status/description/lat/lng/address/reportTime/receiverAdminId/hopCount/receivedAt；id 是內部 PK，不在 Model 對外 ID 中。 |
| emergency_requests / EmergencyRequest | Model lat/lng 對應 SQL/JSON latitude/longitude；emergencyId 業務唯一 ID，id 為內部 PK；事件與接收時間可空。 |
| inventory / SupplyItem | id 對應 Model itemId；getAllInventory JOIN OFFICE001 取得 stockQty/reservedQty/availableQty；getStationInventory 另回 itemName、unit；SupplyItem 目前不保存 availableQty，數量仍可推導。 |
| allocations / raw map | quantity、zoneId、status 等為舊 allocate/dispatch；不是 station_transfers，也不是 admins.zoneId 的外鍵。 |
| supply_requests / SupplyRequest、raw map | Model 保存建立需求子集合；查詢與 SupplyRequestService 使用 stationId、認領、assignment、review、出庫完成欄位；這些不是全都在 Model。 |
| stations / raw map | 據點查詢及庫存／任務 JOIN 讀 stationId/name/type/lat/lng/address；管理員 zoneId 與 stationId 沒有 Schema 對應宣告。 |
| station_inventory / raw map | 依 stationId+itemId UPSERT、原子預留／扣減／入庫；需要複合 PK，沒有 availableQty 實體欄位。 |
| station_transfers / raw map | transferId 查單、from/to/item JOIN、reserved/shipped/received 與時間；createdBy 為 TEXT，不可擅自轉成 admins INTEGER FK。 |

其他 Model：ReportLocation 是解析工具；FirebaseUser／FirestoreHealthReport 讀 Firestore；SupplyPledge 目前是 JSON Model，未找到其 SQLite 表或持久化 SQL。不為其自動建立表。lib/server.dart 沒有資料存取。

### Flutter DTO 對照（唯讀）

| DTO 檔案 | 契約重點 |
| --- | --- |
| user.dart | 額外有 village、latitude/longitude、online、lastSync，但主 users 表沒有這些欄位；屬 DTO／來源整合議題，不應自動補成居民即時位置。registeredAt 有目前時間 fallback。 |
| citizen.dart | getAllUsers 基本欄位外有座標／needsRescue fallback，不能把 fallback 認為真實定位或安全狀態。 |
| healthReport.dart | address／GPS 可空，但 reportTime 不可空，與後端 nullable 事件時間不一致。 |
| emergency_request.dart | SQLite 舊 DTO 的 GPS／時間 fallback 與後端 NULL 語意不同；不應套用到 Firestore。 |
| firebase_report.dart | 獨立 UID／eventId／nullable sos、GPS／時間，來源為 Firestore，與 SQLite ID 分開。 |
| supply.dart | id/itemId、name/itemName 有 alias；不是主檔需要重複欄位。 |
| supply_request.dart | 包含站點與義工舊狀態便捷判斷，並非完整 review／admin 配送持久化 Schema。 |
| allocation.dart / dispatch.dart | 資料來自舊 allocations 的 alias／查詢；不是站間調度，也不代表應建立 dispatches 表。 |
| login_response.dart | adminId 與目前 username 回應差異需另案確認。 |
| prepared_supply.dart / rescue_request.dart | 舊 DTO／示範用途，沒有對應的主 SQLite 建表／持久化 SQL；不自動新增資料表。 |

## SQL 來源與檢查方式

| 檔案 | SQL 範圍 |
| --- | --- |
| database_service.dart | 初始化／additive Schema、管理員、使用者、回報、庫存、舊調度、需求、災民彙整與全部 Seed。 |
| bin/admin_server.dart | 登入／Session 查帳號、物資刪除檢查、舊調度取消與資料修改；保留原 API，未變更權限。 |
| services/supply/supply_request_service.dart | 單中心預留、批次／人工審核、出庫／結案，以及保留的歷史義工 SQL。 |
| services/supply/station_transfer_service.dart | 調度交易、庫存 UPSERT、列表／篩選及 JOIN。 |
| services/supply/allocation_service.dart / dispatch_service.dart / inventory_service.dart | 舊 inventory／allocations SQL；不可因仍有欄位就誤判為單中心有效庫存。 |
| services/integration_database.dart | 隔離 fixture 的帳號及合成資料，並非正式 Seed 策略。 |
| database/production_database.dart / sqlite_schema_contract.dart | sqlite_master 與 PRAGMA 中繼資料唯讀驗證，不執行 Migration。 |

另以全新記憶體 SQLite 對可靜態擷取的 143 個 DML 模板執行 EXPLAIN（未執行 DML），確認欄位可解析；getHotZones 為明確例外。StationTransferService.list 的動態 WHERE 為一個另行人工核對的模板，欄位為 fromStationId/toStationId/status，值使用綁定參數。這是補充掃描，不是完整 Dart AST 或所有路徑的端到端證明。

## 主 SQLite 以外的資料

逆地理編碼 DEMO 的獨立 state.sqlite 有 control：id INTEGER PK CHECK(id=1)、day TEXT NOT NULL、used/nextAt/cooldownAt INTEGER NOT NULL。它不在主 DB 驗證清單；地址快取／合併請求另由記憶體管理。通知與 Firebase Reader 使用 Firestore REST，不使用 SQLite 通知表。

## 本階段驗證與限制

正式驗證現在檢查必要表／欄位、SQLite 型別親和性、PK 順序、必要非 partial UNIQUE 及已宣告 FK 結構，並保留 quick_check。也拒絕將現有回報 API 明確允許為 NULL 的 GPS、address、事件時間欄位設成 NOT NULL，不會補假座標。相容 INT/BIGINT、VARCHAR/CLOB、DOUBLE/FLOAT 等親和性不因拼字不同而拒絕；多餘欄位可保留。

不自動加入約束或索引；兩個 transfer 非唯一查詢索引只列為效能事項。除上述已知 nullable 欄位之外，未完整比對 default、所有 NOT NULL、CHECK、collation、資料內容、FK 執行開關或歷史關聯；NULL zoneId 可接受不代表已取得轄區授權。已知未接路由的錯誤 SQL 不會藉新增虛構欄位隱藏。
