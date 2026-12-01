# 正式後端啟動防護（第一階段）

> 第五階段新增 `ADMIN_AUTH_MODE`，預設 sqlite，Firebase 模式需明確啟用、相同 Project 與受控角色；失敗不得降級 SQLite。正式入口的既有資料庫絕對路徑／Schema／不 Seed 防護仍保留。另有完全不初始化 SQLite 的 8086 Emulator 專用入口；不修改 8085。[設定與交付說明](firebase_business_phase5.md)。

> SOS writer 第四階段補充：新增 `FIRESTORE_WRITER_ENABLED`（預設 false）及獨立 impersonation factory；啟用 SOS 寫入時必須完成獨立 writer 設定，詳見 [共用 Firestore 授權與啟動條件](firestore_authentication.md)。不變更 SQLite 啟動策略、既有 reader ADC、全域 FIREBASE_READ_ONLY 或通知開關。READY 僅代表已啟用元件初始化／bind 完成，不等同 writer 的真實資料寫入已驗收。

## 新條件

正式入口仍為 `bin/admin_server.dart`，但必須透過程序環境變數 `ADMIN_SQLITE_PATH` 明確指定**已存在、正規化的 SQLite 絕對檔案路徑**。不讀取 `.env` 檔、不使用目前工作目錄下的 `data/admin.db`、不搜尋或建立替代資料庫。缺少設定時，舊的無設定啟動指令會失敗，這是刻意的安全變更。

正式入口明確呼叫：

```dart
await DatabaseService.init(
  databasePath: path,
  seedDemo: false,
  createDefaultAdmin: false,
  validateExistingOnly: true,
);
```

驗證模式使用 `OpenMode.readWrite`（既有檔案，可供啟動後原有業務操作），不是套件預設的 `readWriteCreate`。啟動驗證只讀 Schema／執行 quick_check，不執行 CREATE、ALTER、Seed、帳號建立或回填。驗證模式若同時要求 Seed／預設管理員，直接拒絕。

SQLite 的正常鎖定／日誌復原仍由 SQLite 管理；此模式不是資料庫唯讀服務，也不能取代一致性備份、檔案權限或單一啟動程序。不能把任意絕對路徑當成已授權的正式檔案；部署者仍須確認目標及目錄權限。

## 啟動順序與 READY

1. 確認路徑存在，拒絕相對路徑、非正規路徑、錯誤檔案類型、符號連結、junction 及解析後別名。
2. 驗證 Firebase 共用設定與選配服務開關格式，不取得 ADC。
3. 開啟既有 SQLite，檢查目前 API 使用的 10 張表、必要欄位及 SQLite quick_check。
4. 初始化已啟用的逆地理編碼、通知、Firebase Users、Firestore Reports；停用服務不要求其 ADC。已啟用服務若初始化失敗，整體拒絕啟動，不再默默降級後宣稱 READY。
5. 全部成功後才監聽既有 `0.0.0.0:8080`，然後輸出 `READY` 與 SQLite／Firebase Reader 初始化狀態。
6. 正常結束或發生可捕捉錯誤時，關閉已建立的 socket、等待獨立讀取請求結束，再關閉讀取服務與此程序的 SQLite；強制終止程序不保證執行非同步清理。

READY 表示啟動驗證、服務初始化與 bind 完成；不表示已實際查詢 Firestore 文件、驗證所有 IAM、居民 App 端到端或正式部署安全。啟用 Firebase 時，既有 Project、Database、唯讀與管理員 allowlist／scope 規則仍有效；本階段沒有更改權限或任何 API 契約。

## 安全錯誤

| 代碼 | 意義 |
| --- | --- |
| DATABASE_PATH_REQUIRED | 缺少 ADMIN_SQLITE_PATH |
| DATABASE_PATH_INVALID | 相對、非正規或含控制字元等無效路徑 |
| DATABASE_NOT_FOUND | 指定檔案不存在；不建立檔案或父目錄 |
| DATABASE_PATH_UNSAFE | 檔案／祖先為連結、別名或非預期類型 |
| DATABASE_PATH_UNREADABLE | 無法檢查檔案／祖先權限，安全停止，不輸出原始路徑 |
| DATABASE_SCHEMA_INCOMPATIBLE | 缺表／必要欄位；只列固定 Schema 名稱，不自動 Migration |
| DATABASE_VALIDATION_FAILED | 無法開啟或驗證，包含無效 SQLite／權限等；不輸出原始例外或檔案內容 |
| DATABASE_INTEGRITY_FAILED | quick_check 未通過 |
| DATABASE_STARTUP_OPTIONS_UNSAFE | 驗證模式誤用建立管理員或 Seed |
| STARTUP_FLAG_INVALID | 選配服務開關不是 true／false |
| STARTUP_FAILED | 服務或其他初始化失敗；已知 Firebase 錯誤只輸出安全代碼 |
| STARTUP_LISTEN_FAILED | bind 失敗，不改 Port 或改用其他資料庫 |

錯誤輸出不包含密碼、Token、憑證、完整 DB 路徑或原始 SQLite／OAuth 例外。程序以非零狀態結束，不輸出 READY。

## Schema 與後續工作

`admins.zoneId`、供應需求新增欄位等若未存在，正式入口現在會拒絕；8085 曾獨立補欄位不代表正式資料庫已具備。本次未開啟正式 DB，因此無法判定它是否符合條件。請勿為了啟動而自行執行未審查 ALTER 或重建資料庫。

本階段只驗證必要表／欄位與 quick_check，尚未建立版本化 Migration，也未完整審查所有型別、索引、約束、外鍵策略、歷史資料關聯或數量一致性。沒有進行密碼格式升級，既有明文驗證及管理員建置仍需另案處理；既有未受保護 API 的權限範圍亦未擴充。

預設非驗證模式的 `DatabaseService.init()` 保留原行為，供既有開發流程使用；其他舊 `bin/test_*.dart` 仍不得視為安全隔離測試入口。本階段只保護正式 main，不宣稱已使所有初始化呼叫自動安全。

## 與 8085 的相容性

8085 仍呼叫原本的建立型隔離初始化，明確停用 Seed／預設管理員，由自己的 fixture 建置測試帳號、合成資料及 zoneId。其路徑限制、固定 Port、Firestore 唯讀及資源管理不變，不要求 ADMIN_SQLITE_PATH。本次不修改、不重啟正在執行的 8085。

## 離線驗證

`test/production_startup_test.dart` 僅使用新建 `hucares_startup_guard_*` 目錄的合成資料庫。驗證拒絕路徑、缺 Schema、不自動 Migration、重複初始化位元組及庫存不變、Mock Firebase 延遲／失敗、READY／bind 順序與不同工作目錄下的 CLI 失敗；成功流程使用隨機 loopback port，未使用正式 8080 或真實資料。

下一步應先審查啟動設定與 Schema 契約，再於合成或另行授權提供的離線副本驗收；本文件不是直接啟動正式資料庫的授權。沒有執行正式 Migration、Firebase 寫入或手機端到端驗收。

### 本次執行結果（2026-11-19）

- 最終完整後端 `dart test -r expanded`：270 項通過，其中新增啟動防護 18 項；包含原 8085 共存／隔離回歸。
- `dart analyze`：exit 0，無 error／warning，僅 1 個既存 `healthReport.dart` 檔名 info。
- 首次完整回歸曾有 1 項既有子程序重啟測試失敗；該項單獨重跑及最終完整復測均通過，首次失敗原因未確認，不能宣稱已定位或修復。
- API 派送與處理函式、8085 入口／隔離資料庫實作及相關 UI 與基底提交比對未改變。
- 本次不執行 Flutter 測試或操作正式服務；未開啟正式資料庫、連線 Firebase、修改正式帳密／正式 Schema 或執行 Git 提交／推送。
