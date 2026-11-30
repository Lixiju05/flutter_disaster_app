# STEP 12.2＋12.3 B｜Production Reader 部署驗收

2026/11/30。本輪已部署 Reader；正式業務 Writer／公告發布均未啟用。合法正式管理員登入與八頁瀏覽器驗收仍待本人一次登入，不將 API 拒絕測試冒充已完成八頁驗收。

## 實際交付

|項目|結果|
|---|---|
|程式發布 checkpoint|0d0da3f6944eedd628d00d88ef7f1566709801d5，local／remote 已一致；integration 分支 fast-forward，Draft PR #3 說明已更新，base main 未動|
|正式 Hosting|https://bitchat-android-disaster-app.web.app；38 個上傳檔案均經敏感格式／本機 endpoint 掃描，無秘密／localhost API；正式新公鑰存在於新 Web bundle|
|Hosting release|sites/bitchat-android-disaster-app/releases/1796051109844000；version sites/bitchat-android-disaster-app/versions/e525d9578845d39f；發布前 releases=0，沒有覆蓋既有 release|
|Cloud Run|https://hucares-admin-production-zrpz33lsma-de.a.run.app；service hucares-admin-production；revision hucares-admin-production-00002-24l（初始私有 00001-scz，CWA 接線後 00002-24l）|
|映像 digest|sha256:ebad8f30b3150402925af840b985f067d627b8fe91403295b543066b0e4bdcd4|
|Linux Build|b53fb4c7-eeec-4401-9cf6-d7179677a22e，SUCCESS；一次 Build，66 檔最小來源，146230 bytes 壓縮包，SHA256 f640ce17abc1838161b40b08cc4464e9db7ac116ce190ca6779bbb17f1c3972d；非整份 repo 上傳|
|服務規格|asia-east1、min=0、max=1、1 CPU／512MiB、request-based、concurrency=20、timeout=60；無 VM／VPC connector|
|Runtime|hucares-production-runtime，無 project-level 資料角色；只對既有正式 Reader 新增 TokenCreator，另新增單一 CWA Secret 的 Accessor；沒有 Writer 身分／權限|
|Build 身分|hucares-production-build；單 repository artifactregistry.writer、來源桶 step123b/ 前綴 objectViewer、logging.logWriter；未新增 Owner／Editor|
|公開入口|僅 hucares-admin-production 服務新增 allUsers roles/run.invoker；不是專案層級，不公開 Firestore，不改 Rules。應用層 Firebase Token＋admins 驗證仍強制|
|Billing|正式 project billingEnabled=true、帳戶 open=true、TWD；沒有帳戶升級操作。NT$9723.55／88 天／2027-02-27 為使用者連結前提供資料，API 未獨立驗出最新剩餘抵免或免費試用轉換狀態|
|預算|已建立正式 project-only HuCARES Production TWD100，50／90／100% 通知。告警不是硬性支出上限；未配置 spend cap|
|新增 API|Run、Cloud Build、Artifact Registry、IAM、IAM Credentials、Secret Manager；另為明確核准的預算啟用 Billing Budgets API。未開其他無關服務|
|CWA|指定既有 weather DPAPI 經記憶體管道加入正式 hucares-production-cwa version 1，runtime 單 Secret 讀權；沒有上傳 ADC／DPAPI／公告私鑰。新 revision 引用 Secret，沒有把 CWA 值放入 Web、Git 或報告；實際已登入的 proxy 讀取仍待補驗|

## 驗證及限制

- 私有候選 7 項通過：Cloud Run IAM 未驗證拒絕、readyz、缺少／無效 Firebase Token、CORS 正反向、HTTP 方法限制。
- 公開入口 25 項限定檢查通過：HTTPS／readyz、Hosting /api 未登入與無效 Token、CORS、大小限制及未登入寫入請求拒絕。經真實 type 清單核對覆蓋 13 支業務寫入 API 及 commitHostedNotice；其他舊／未知 type 的拒絕只列一般授權檢查，不假裝已完成業務驗收。
- 部署 metadata／IAM 再核對：FIREBASE_READ_ONLY=true、所有 module Writer／公告 flags=false；Reader project role 仍僅 datastore.viewer；runtime project role 空。未向正式資料送出實際測試寫入，未建立 SOS、使用者、物資或公告合成文件。
- CLI 操作者不具直接代入新 runtime 的 Token grant，因此外部 runtime→Reader 測試未執行；未為測試擴權。不能把配置／readyz 與合法管理員實際雲端資料讀取混為一談。Cloud Run metadata 來源及 reader impersonation 配置已核對，實際 application 查詢仍待本人登入。
- 三種正式 SOS 查詢（handling.status、resident.state、兩者）加 reportedAt／__name__ DESC 均實際 HTTP400 FAILED_PRECONDITION、indexRequired=true。僅是 CLI 索引診斷，非 runtime 或手機驗收。未新建正式索引；篩選 Reader 功能仍受阻，精確三索引清單見 step124_writer_preparation.md。工具已修正 Firestore 錯誤為 JSON array 的解析，舊錯誤收據誤引用已作廢，不將舊 Secret 404 當成查詢結果。
- 正式 Chrome 新頁籤已開啟登入表單，尚未取得本人登入結果。待驗：合法管理員／非管理員／實際過期／合法錯誤專案 Token、八頁資料／搜尋／詳情／地圖、登出重新登入／刷新、實際氣象 proxy。未要求或取得密碼／Token，也未新增或重設帳號。
- API 保留 No-store、HTTPS／CORS 及 Auth；CORS 不是唯一安全防護。未以 Service Account 發公告。

## 本機測試及保護

- 本輪 Flutter 18 通過、0 failure、0 skipped；包含 3 個新正式信任／測試隔離案例及 Python/Dart V1 合成 vectors。更正原紀錄：實際包含一項 Rules Emulator 案例、內部26個檢查（STEP112C_RULES_CHECKS=26）；不是正式 Rules 部署。
- 後端 targeted 38 通過、0 failure；來源 analyze 無 error／warning，保留既有 8＋32 個 style info，新測試無問題；format／git diff --check 通過。初始 SDK 沙箱權限／錯誤 CLI 參數已更正，不當作執行過的測試。
- Production Web release 建置成功；既有 PWA-strategy deprecated 提示及 Wasm 建議保留，未為 lint 重構。原 891 後端／193 Flutter 完整結果沿用，沒有再跑整套。
- 本輪 9 檔外部增量備份：%USERPROFILE%\HuCARES_Backups\step122_incremental_20261130_225553_d082781c，SHA256／獨立還原及來源比對通過；manifest SHA256 4959958636195467586a31a5db82dd2a9c02998a8fa84c5c54630df54c252889。後續驗收文件另以小量增量備份補上，不重建 931 檔備份。
- 8091～8094 HTTP200；8085 未操作。Staging reader 00007-hes、FIREBASE_READ_ONLY=true、Writer=false、公告=false 已再確認；沒有重啟舊 manifest。
- 正式公鑰／私鑰生命週期見 step122_delivery.md；沒有讀取正式私鑰，同 keyId 換鑰使舊簽章／舊 APK 不相容，舊公告未刪。

## Writer／明日真機前待辦

正式 Writer 仍由部署程式拒絕，未新增任何 Writer IAM。已完成單一中心、管理端型錄／期初庫存、居民禁止 inventoryQty、收貨後取消／刪除保護及原子交易的最小差異與測試案例文件；見 step124_writer_preparation.md、step124_rules_minimal_diff.md，沒有部署 Rules。

需要明確核准：三個正式 SOS 複合索引及 installations 單欄 collection-group 差異（先核對）；後續 Writer 政策／Rules 與獨立權限；正式公告成對 Rules／取代鎖及 Python 工具同步。不是整份 Staging 設定直接套正式。

明日由本人以正式管理員登入 Reader；通訊組提供含新 keyId 0x01／公鑰的實際 APK commit／checksum、三台 Reporter／Relay／Gateway、正確正式 project/database、BLE／附近裝置／通知權限與可控情境。完成線上／斷網／多跳及公告收件／解密／更正撤回／回條驗收須另有正式發送授權；未驗項保持待人工。

費用：一次 Build、一次 Hosting release、兩個 Reader revision、1 Registry／來源桶／Secret／預算、2 SA；儲存／Run 請求／Logging／Firestore／網路可能計費，試用抵免不等於零費用保證。未升級帳戶、未變更正式資料／Rules／索引、未發公告。技術部署完成但合法登入／八頁及索引仍未完整驗收，不能宣稱全部 Production 驗收通過。

## 2026-12-01 接續更新

使用者回報一般 Chrome 正式登入成功；八頁與 CWA 實際讀取依本人決定保留人工待驗，不再開專用視窗或讀取登入憑證。已核准三個 SOS 索引現均 READY，查詢 HTTP200／0筆，不是有資料覆蓋；Handle group index 已存在。新增 https://hucares-admin.web.app ，原站保留，CORS-only revision 00003-h4m 沿用同 Reader image。完整最新結果與本機 Writer 未啟用狀態見 step124_acceptance.md；上文缺索引／未獲登入回覆描述屬原驗收時點。
