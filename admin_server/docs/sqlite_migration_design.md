# SQLite 版本化 Migration 設計（待核准，未實作）

本階段只盤點原始碼、強化唯讀 Schema 檢查、建立全新合成 SQLite 測試。**沒有建立正式版本表、執行正式 ALTER、開啟／複製正式 admin.db 或修改帳密**。完整欄位、型別、PK／FK／索引見 [Schema 契約盤點](sqlite_schema_contract.md)。本文件的 SQL 是設計，不是可直接套用的正式 Migration。

## 一、zoneId 的最小相容方案與待決定事項

建議第一個候選 Migration 僅針對經確認的既有 Schema profile，加入 **`admins.zoneId TEXT`，允許 NULL，沒有 DEFAULT**。不得設定為 OFFICE001、真實行政區、users.area、第一個據點、unknown 或任何猜測值；既有帳號保留原值，新增欄位的歷史列自然為 NULL。

這只是欄位契約修復，**不是轄區指派、權限授予或登入策略修改**。主 CREATE 及 insertAdmin 與 Model 的一致性要另行修正與審查，本次未改它們。

現有流程分析：

- 後端登入回傳資料列的 zoneId，NULL 會成為 JSON null；getZoneIdByAdmin 也允許回傳 null。
- Admin.fromMap 目前將 NULL 轉成字串 unknown，Model zoneId 則是不可空 String；這只是顯示／Model fallback，不能當成正式轄區或寫回 DB。
- Flutter 登入只有 zone 非空時才保存 adminArea，存在保留舊顯示地區的可能；應由 UI 組另行確認登入／登出清除行為。此階段未修改 UI。
- Firebase Reports／Users 授權是管理員 Session ID、帳號存在性、明確 allowlist 與 project scope，沒有依 zoneId 做地理篩選。NULL 不等於任意範圍權限，也不能宣稱已實作轄區隔離。
- 未來真正依 zone 授權的操作，建議對未配置的帳號回明確未授權狀態，不自動改查所有區域；這會涉及 API／權限語意，必須等待核准。

待使用者確認：

1. zoneId 保留為 nullable legacy／顯示欄位，或未來正式代表行政區／管理中心權限？兩者不能混用。
2. 是否核准已知 profile 的 nullable zoneId Migration？是否要同步讓 Model／帳號建置保存它？
3. NULL 時登入可否成功？建議保留登入、限制需要轄區的功能，但其具體授權及回應需先確認。
4. getHotZones 是停用舊方法，還是另案以 GPS／服務範圍設計？不能為錯誤 SQL 憑空增加 gridId／zoneId。
5. receiverAdminId 目前 username／字串 ID 語意如何定義？禁止自動以名稱、電話或 Email 配對歷史資料。
6. 是否另案同步舊 Flutter DTO 的 nullable 時間／GPS 與另一條登入解析鏈的 adminId？不能以資料庫補假值或新增重複 ID 欄位掩蓋 API 差異。

## 二、環境分離及 Migration 入口

- 正式 Server：保持既有絕對路徑、既有檔案要求、驗證後才監聽；**不在正常啟動自動 migrate、Seed 或建立帳號**。
- 未來獨立 Migration CLI：明確路徑、預期來源版本／profile、目標版本、dry-run／apply 明確區分；沒有 fallback DB，也不綁 HTTP、不初始化 Firebase 或通知。
- 開發／合成測試：使用專用路徑，建表與 fixture 是測試建置，不代表正式 Migration 已可執行。
- 8085：保留現有隔離 fixture，不以正式 Migration 工具改寫正在執行的測試 DB，也不自動切成正式環境。

這些 Migration CLI 與旗標目前都**尚未實作**，不能直接設定環境變數就期待既有 Server 進行升級。

## 三、版本資料結構（設計）

建議一個版本真相來源，加上不可任意改寫的成功紀錄：

```sql
CREATE TABLE schema_version (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  version INTEGER NOT NULL CHECK (version >= 0),
  schemaFingerprint TEXT NOT NULL,
  updatedAt TEXT NOT NULL
);
CREATE TABLE schema_migrations (
  version INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  checksum TEXT NOT NULL,
  appliedAt TEXT NOT NULL,
  toolVersion TEXT NOT NULL,
  backupId TEXT NOT NULL
);
```

- 上述都是未來應用程式資料表，**不修改 SQLite 內部 `PRAGMA schema_version`**。若保留 `PRAGMA user_version`，只能當派生值並檢查一致，不得有兩套互相衝突的版本來源。
- checksum 對應已發布且不可改寫的 Migration 檔內容；fingerprint 對應標準化 Schema（欄位親和性／nullable／default、PK、unique、FK、CHECK 等），不包含使用者內容。
- backupId 是備份紀錄識別，不把私人絕對路徑、憑證或使用者資料寫入一般日誌。
- 版本 metadata 時間使用 UTC ISO 8601；不因此轉換未知時區的歷史事件時間，也不將 NULL 補成目前時間。帳密只在受保護的驗證流程中比較，不能輸出密碼或其可供猜測的摘要。
- 版本高於程式支援、ledger checksum 不同、fingerprint 不符或兩表不一致，一律拒絕，不猜版本、不重新套用。

## 四、沒有版本表的既有資料庫

目前 Schema 沒有應用版本表，不能把所有無版本 DB 都當成同一個 v0。

1. 唯讀檢查 sqlite_master、table_info、index_list／index_info、foreign_key_list 及必要約束。
2. 僅對已審查白名單 profile 產出 dry-run 計畫，例如「目前完整 Schema 只缺 admins.zoneId」。必須列出額外表／欄位，不得刪除或忽略其業務意義。
3. 不知名 profile、空 DB、部分初始化、缺表、錯型別、資料損毀應停止，交由人工判定或還原，不呼叫 DatabaseService.init() 補齊。
4. 第一版可分成：已相容 Schema 的版本登錄，以及已知缺 zoneId profile 的 nullable 補欄位。兩者都需備份／核准；不是依檔名、修改時間或目前有無資料列自動推定版本。
5. 缺供應需求欄位、舊 GPS NOT NULL、重建唯一鍵／外鍵等另立版本計畫；不綁在 zoneId 修復裡，也不搬移庫存。

本階段 ProductionDatabase 仍接受符合契約的無版本 DB，因版本系統尚未正式核准；沒有偷偷加入版本表要求。

## 五、備份及 apply 前置條件

1. 由使用者核准目標、維護窗與寫入控制。確認沒有其他正式 writer，不中止目前的 8085 或其他服務。
2. 使用經確認的 SQLite 一致性備份工具／online backup API 產生**全新、不覆蓋**備份。不可在 WAL 寫入時只 Copy-Item 主 .db。
3. 於隔離還原副本驗證 integrity_check，記錄既有 foreign_key_check 問題、Schema fingerprint、各表筆數及不含資料值的摘要。
4. 保存不可覆蓋的備份 checksum／backupId、原版本／profile；限制檔案 ACL，備份不進 Git，也不在終端機輸出資料列或帳密。
5. 先對副本 dry-run／演練成功，再申請正式 apply。沒有安全備份、writer 無法確認、權限不足或目標改變時停止。

## 六、交易、重複執行與失敗復原

單一 Migration 的建議流程：

1. 開啟既有檔案（不能自動建立），驗證路徑／版本／profile／備份紀錄。
2. `BEGIN IMMEDIATE` 取得寫入鎖；鎖內再次檢查版本、checksum、Schema，避免 preflight 與 apply 間被其他程序改變。
3. 執行經審查的 DDL；zoneId 候選方案只新增 nullable 欄位，不 UPDATE 歷史管理員。
4. 驗證結果 Schema、既有資料摘要、約束及版本預期；metadata table 建立／版本寫入也在同一交易內。
5. 全部成功才 COMMIT。任何錯誤 ROLLBACK，不逐欄位部分提交、不將失敗記為成功，也不執行 Seed 補救。
6. COMMIT 後再開唯讀連線驗證結果並保留紀錄；尚未通過不得宣布可啟動正式服務。

重複執行時，同版本／checksum／fingerprint 相符才回報「已套用」且不再做 DDL；不能只靠 IF NOT EXISTS 掩蓋不正確 Schema。相同版本但 Migration 內容改變時停止。

FK 變更／重建表需另一份專屬計畫；不能在交易中以 PRAGMA foreign_keys 切換來期待生效，也不能未處理既有 orphan 就直接啟用新約束。zoneId 補欄位不需要解除 FK。

程序中途崩潰由 SQLite journal／WAL 復原；再次執行須先確認 integrity、版本及 ledger 一致。無法確認時人工處理，不自動重建 DB。人工還原只在 writer 已停止、備份已驗證且另行核准後進行；服務恢復寫入後不可盲目回復舊備份，避免丟失新資料，應另案 forward-fix／資料協調。

## 七、測試與驗收計畫

已實作合成測試：完整、缺 zoneId、舊版、空白、部分初始化、各必要表缺失、錯親和性／PK／唯一鍵／FK、view 偽裝表、nullable zoneId 不回填，以及不相容時服務初始化與 bind／READY 均不執行，檔案摘要不改變。保留第一階段 18 項啟動測試與 8085 原回歸。

未來 Migration CLI 核准後再補：

- 舊 profile → 新版本、重複執行不變、未知／超前版本拒絕、checksum 不符拒絕。
- DDL／版本寫入每一個故障點的交易回滾與重啟復原。
- 備份失敗、鎖定競爭、磁碟／權限錯誤均不部分提交。
- 管理員 ID、密碼、NULL zoneId、庫存／預留、需求與配送時間／狀態完整保留。
- 孤兒關聯、NULL 業務 ID、重複資料、NOT NULL 舊 GPS 表與額外自訂 Schema 的人工處理界線。
- 在有一致性授權的離線備份副本驗收；不得由測試自行開啟或複製正式資料庫。

第一階段／本階段的測試通過不代表 Migration 已實作，也不代表正式資料庫已相容。需要使用者先決定本文件第一節事項，才進入下一階段實作。

### 本階段實際結果（2026-11-19）

- 新增 Schema 合成測試 26 項；最終完整後端回歸 296 項通過，含第一階段啟動防護及原 8085 回歸。
- dart analyze：exit 0，無 error／warning，僅既存 healthReport.dart 檔名 info。
- 初次新測試的 fixture SQL 擷取錯誤已修正，並加入失敗時關閉合成 DB 的清理。完整回歸另曾出現既有重啟測試 80 秒逾時；只調整 integration_readonly_test.dart 在等待子程序退出前關閉自己的 HTTP Client，下一次啟動建立新 Client，未放寬 timeout、改斷言或修改業務流程。最終完整復測通過。
- 第一階段 admin_server.dart、database_service.dart、production_startup_safety.md、production_startup_test.dart 內容雜湊相同；production_database.dart 僅增加唯讀結構驗證。UI 未修改，8085 未重啟。
- 無正式 Migration、備份複製、正式 DB／Firebase 存取或 Git 提交／推送。本階段沒有重跑 Flutter 測試，不把先前 44 項結果當成本次新執行。
