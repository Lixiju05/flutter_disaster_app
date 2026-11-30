# STEP 12.2｜正式公告公開金鑰及 Git 交付

2026/11/30。沿用 STEP 12.1 checkpoint e9f96ef，不重做完整回歸。

- 正式 keyId 0x01 公鑰：dada83f076380720009b348a533b2e42ffe0cd91d2418719acb2e4a757e8c579。只有 notice_wire.dart 正式信任表使用；後端 Staging 驗收拒絕現用及退役正式公鑰，避免環境混用。Staging／Emulator 的獨立合成 key 與 Python V1 vectors 未改。
- 私鑰經手動 FileUploadInputElement 選檔，讀取最多 128 bytes 的文字並在 RAM 推導公鑰比對，選檔控制項於 finally 清空及移除。頁面可在載入後預覽；每次 prepare 發布（包含成功、錯誤或取消預覽）finally 清除 seed／參照，下一個新簽章需重新選檔；重試已組好的同批 wire 不需私鑰。更正／撤回流程亦清除；session 變化／登出、切換通知內頁籤、頁面 dispose 清除，重新整理會丟失分頁狀態。沒有傳送私鑰至 API 或持久儲存；Dart String／密碼學中間物件／瀏覽器 GC 無法保證立即抹除，不能宣稱完整記憶體零化。
- keyId 沒有增加：舊簽章公告無法以新同 ID 公鑰驗證；手機需同步新 APK 信任表。舊文件保留，Android 舊版不能驗新公告，不能在真機尚未同步前宣稱正式公告可用。本輪公告發布仍停用。
- 舊 CWA 回覆刪除屬持有人人工聲明，使用者接受未獨立驗證失效的風險；沒有試用舊碼。歷史敏感 blob 已在遠端、不因本輪 source commit 消失。
- Git 僅提交本輪明確 allowlist 的程式、測試與文件；127 個既有 untracked artifacts 不加入，既有 checkpoint／備份／服務保留。遠端 integration 必須仍為 6f4f4ae33cb4bb69de3a70ae80165ced34226ae0，且為本地祖先才允許 fast-forward Push；Draft PR #3，base main 不變。
- 本輪 targeted Flutter 18 項通過（含新增公鑰 3 項及合成 Python/Dart 向量）；Rules 整合檔未啟用專用環境，不將它列為新 Rules 雲端或 Emulator 驗收。後端 targeted 38 項通過；修改來源 analyze 無 error／warning，既有 style info 保留。部署結果另記本輪驗收收據。891／193 完整回歸沿用既有證據，非本輪重跑。

2026-12-01紀錄更正：上輪18項Flutter實際包含Rules Emulator案例及26個內部檢查，並非未註冊。最新正式Reader、索引、238/21/8 scoped驗證及未啟用Writer狀態見step124_acceptance.md；舊歷史憑證殘餘風險記錄保留。
