# STEP 12.3 收尾與 STEP 12.4｜本機安全實作驗收

2026-12-01。正式維持 Reader；本輪沒有部署 Writer 程式、正式 Rules、Writer IAM、gate 或公告發布。八頁自動化驗收依使用者要求停止，交由本人後續人工操作；不再開 Chrome，也不讀取一般 Chrome 的登入憑證。

## 正式 Reader 與精確雲端變更

|項目|實際結果|
|---|---|
|專用網址|https://hucares-admin.web.app ，原 https://bitchat-android-disaster-app.web.app 保留|
|Hosting|release sites/hucares-admin/releases/1796059462423000；version sites/hucares-admin/versions/9ca3891a8f443259；38 檔經上傳清單及秘密／本機 endpoint 掃描|
|Auth／CORS|保留原設定，新增 hucares-admin.web.app、hucares-admin.firebaseapp.com；新舊 origin OPTIONS=204，未知 origin=403|
|Cloud Run|hucares-admin-production-00003-h4m，僅 CORS 變更；沿用 digest sha256:ebad8f30b3150402925af840b985f067d627b8fe91403295b543066b0e4bdcd4，沒有重建 Linux 映像|
|SOS 索引|已核准三個 Collection 複合索引全部 READY：handling.status ASC／resident.reportedAt DESC；resident.state ASC／reportedAt DESC；兩狀態 ASC／reportedAt DESC；三者 __name__ DESC|
|查詢|上述三種 Reader 實際 HTTP200，回傳 0 筆；只證明查詢可執行，不能聲稱有資料覆蓋或完整索引驗收|
|Handle|installations.reporterHandle COLLECTION_GROUP ASC 已存在且 READY，未重建；實際 sentinel 查詢 HTTP200，沒有以正式 Handle 個資作 fixture|
|安全|新舊站台首頁 HTTP200，未登入 Dashboard HTTP401，readyz HTTP200；Production／Staging Writer=false、notice=false、FIREBASE_READ_ONLY=true|
|環境|8091～8094 HTTP200；8085 未操作；原備份與本機 artifacts 保留|

實際新增費用來源為 Hosting 儲存／傳輸、索引儲存、Cloud Run 請求與 revision 設定等。此次沒有新增 Linux Build、Writer 身分或額外常駐資源。既有 NT$100 預算通知不是費用上限，未升級試用帳戶。

## 本機 Writer 接線及安全邊界

新增 ProductionWritePolicy／ProductionWriterClient，固定正式 project／(default)、獨立 business runtime 與 Writer，拒絕 Reader runtime 升權、Staging manifest、跨專案／資料庫及任意 RPC。必須同時具備明確啟動政策、最長七天 UTC 授權期限、Reader 每請求核對 gate、Writer 每交易內讀 gate；gate 停用與交易競爭由 Firestore 版本衝突保護。所有寫入仍走已驗證 Firebase Token、帳號狀態、admins 文件及既有業務 Service。

修正實際接線缺口：原 FirebaseAdminAuth 的 admins 僅可唯讀建構；現在只有帶入通過檢查的 ProductionWritePolicy 才能取得業務寫權，仍排除通知發布權，並在每次角色驗證重查授權期限。舊 Reader 模式及一般 admin_roles 模式不變，沒有 SQLite fallback。

交易限制：只允許十二支既有業務操作、精確欄位／文件類型、讀取版本證據、create-only 或 updateTime 前置條件、伺服器時間／操作者稽核；禁止 delete、任意 increment、resident 健康原文／角色／公告改寫。開始／完成物資處理不扣庫存，實際出庫與實收獨立。後端 allowlist 是應用層限制，不能宣稱等同 collection 級 IAM；Writer IAM 較寬的資料庫能力仍是上線前須接受並隔離的風險。

Mesh 僅沿用已驗簽快照的管理端獨立處理，不把 Handle／UID 當事件 ID，不聲稱手機已讀到處理進度。權限、交易和原始資料語意維持獨立。

SOS 併發測試初次曾出現 SOS_RETRY_REQUIRED：原測試共用 Emulator 專案加上有界重試耗盡，提交成功的重複請求未能取回結果。已隔離每個 fixture，並在重試耗盡時唯讀核對精確已提交 action；event、actor、requestId、版本、狀態、備註與確認方式均一致才回傳 replay。不盲目重送寫入，不掩蓋未知 commit 或缺少 receipt 的錯誤。

## Rules／跨組契約

完整本機候選見 drafts/step124_production.rules.candidate，源自正式原 ruleset，沒有部署。保留既有集合與欄位：居民不得建立型錄或修改 inventoryQty；實收 receipt 存在後 pledge 更新／刪除均拒絕；公告 wire／record 成對建立、create-only 取代鎖及欄位一致性。Rules 不代替 Ed25519 驗簽。Android Seed／Python CLI 的精確相容性與放行條件見 step124_android_handoff.md、step124_release_checklist.md。

通訊組最新 main fa03aea4cf81e1387b71b9848d83d20805f39bf1（2026-11-30 15:24:51Z）已在 AdminKeyTable.kt 與 admin_public_keys.json 同步新正式公鑰。與既有 frozen 版本僅差三個公鑰／README 檔，物資及 Python wire／工具未變。這是原始碼證據，不是新 APK 或手機驗收。

私鑰仍手動選檔，僅當前分頁記憶體；每次新簽章 prepare 結束（成功／失敗／取消）、登出／session 變更、切頁／dispose／重新整理清除可控制參照；同批已簽 wire 冪等重試不需重載私鑰。不能保證瀏覽器 GC 立即抹除。沒有讀取、搜尋或複製正式私鑰。舊 keyId=01 公鑰簽的公告仍保留，但新信任表不能驗舊簽章，不回退信任。

## 尚待人工／放行

本人已回報一般 Chrome 正式登入成功；八頁資料、搜尋／篩選／詳情、地圖、登出及實際 CWA Proxy 讀取尚待本人驗收，不能以首頁／拒絕測試代替。正式沒有新增合成業務資料，也未送出測試寫入。

新展示帳號尚未建立：請本人選擇已確認可用的 Email，在正式 Authentication 新增 Email/Password 帳號並自行安全設定密碼，取得原 UID 後經持有人核准建立 admins/{UID} 空文件（目前契約按文件存在授權，不是 enabled 欄位）。不複製 SQLite 整數 ID、不建立假信箱、不刪除既有管理員。admin_roles 測試契約保留。停用帳號由 Auth disabled／撤銷登入處理，不依賴未實作的 admins.enabled。

手機建議順序：先確認新 APK commit／checksum、project／database、新公鑰；再用既有合法資料測線上健康／SOS與 Reader；接著三台 Reporter／Relay／Gateway 斷網 BLE 與恢復上傳；物資僅既有合法登記及 Reader 對照。正式出入庫、處理寫入及公告必須另經 release checklist 放行，未授權前不執行。

本輪測試、增量備份及 Git 交付結果在本文件附錄與 change inventory；原 STEP12.1 完整891／193結果沿用，不當作本輪重跑。完成後停止，不自動開放 Writer 或正式公告。

## 最終驗證與交付附錄

- 因 Auth 接線涉及共用驗證，擴大必要範圍至238項後端／Auth Emulator／交易測試，全部通過，0失敗、0跳過。Flutter／候選 Rules／Python-Dart 相容性21項、正式能力模式8項通過，0失敗、0跳過。數量分屬不同執行模式，不冒充正式手機或雲端 Writer 驗收。
- analyze（本輪修改及新增檔案）：後端0 error／0 warning／30 info；Flutter0 error／0 warning／42 info。保留低風險 style／既有提示，不為歸零重構。format差異0；git diff --check通過。
- Reader Web release 成功，38檔上傳清單已掃描；新候選 Writer 程式沒有部署。本輪無完整891／193重跑，無正式公告或合成業務寫入。
- API 未改既有業務 request/response；expectedVersion、clientRequestId、版本衝突後重讀與新操作、未知提交結果不盲目重送仍沿用。新增正式能力回應僅受核准服務返回 authority=production-business-v1、projectId、databaseId、adminUid、readOnly=false、approvalId、expiresAt、noticePublishing=false、modules；Reader維持readOnly=true。UI只有伺服器能力與明確部署模式同時吻合才啟用相應按鈕。

本輪安全增量備份位置：`C:\Users\User\HuCARES_Backups\step124_incremental_20261201_013821_21d44330`。明確檔案清單見 step124_change_inventory.json；備份含本輪來源／測試／候選 Rules／文件及 HEAD／branch 資訊，不含憑證、原始雲端資料、建置產物或既有127份 artifacts。SHA256及獨立還原結果由工作區外 backup verification.json 記錄；未覆蓋原931份與其他備份。
