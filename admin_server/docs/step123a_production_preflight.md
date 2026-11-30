# STEP 12.3 A｜Production 部署前置確認

2026/11/30（Asia/Taipei）。僅查證與規劃；無部署、雲端變更、資料交易、建置、完整回歸或備份。HEAD e9f96ef266ffec3dc20d9ceceabed311efacf2b4；STEP 12.2 暫緩。

## 本輪實際雲端唯讀結果

|項目|結果／限制|
|---|---|
|目標資料庫|bitchat-android-disaster-app / (default)，FIRESTORE_NATIVE，asia-east1，HTTP 200|
|Billing|billingEnabled=false、無 Billing Account 連結，HTTP 200。Staging 的免費抵免不會自動使正式專案完成連結；不可自動升級或連結|
|Hosting|既有 site bitchat-android-disaster-app，預計網址 https://bitchat-android-disaster-app.web.app；未調查或覆蓋目前站台內容|
|Auth|Email/Password enabled、passwordRequired=true；授權網域 localhost、bitchat-android-disaster-app.firebaseapp.com、bitchat-android-disaster-app.web.app。現有正式管理員在 8092 成功登入及手機資料驗收沿用 STEP 10.3.1 證據，本輪未讀取帳戶／角色內容或重測登入|
|目前 CLI 操作者|1 個 active account，正式 project policy 有其直接 Owner binding；本輪不輸出個人 Email，不新增 Owner。testIamPermissions 回傳全部 12 項所查部署權限（Run create/update/setIamPolicy、Build create、Registry create、Secret create、SA create/actAs、project setIamPolicy、Hosting get/update、API enable）。不等於 Billing Account 授權、組織限制及每個新資源政策均已驗證|
|API|完整 enabled 清單未見 run、cloudbuild、artifactregistry、secretmanager、iam、iamcredentials；Hosting、Auth、Firestore、Rules 等已啟用。必要時由持有人另核准啟用，不在本輪執行|
|Run／Registry／Secret|API 未啟用，現有資源不可據此宣稱為零；本輪未建立資源或存取 Secret payload|
|Reader|hucares-firestore-reader@bitchat-android-disaster-app.iam.gserviceaccount.com，project binding roles/datastore.viewer；正式 ADC 為 impersonated_service_account、目標吻合。只核對非秘密 metadata，無 Token 輸出／私鑰下載；不擴權、不用 Owner 作 runtime|
|Writer|完整 SA 清單 3 個，沒有獨立業務 Writer；另外兩個是既有 Firebase Admin SDK／其他用途 SA，不認定可重用。不可把既有 Admin SDK 高權身分當 Writer。Reader SA 個別資源政策未成功解析，本輪不宣稱 runtime 代入授權已就緒|
|複合索引|正式 collectionGroups/-/indexes 唯讀成功回傳空物件、無 nextPageToken：目前列出的複合索引為 0。三個 SOS 複合索引尚未建立。Reporter Handle 的單欄 collection-group 覆寫未完成查證，不能以複合清單為 0 推論它不存在|
|Rules|已發布版本 d385b20a-6b36-4ef4-984c-449b442cee6a，更新 2026-11-24T07:57:17.139511Z；原文 SHA256 25c65ec24544fceb2da6f247de37425de820de771b366db4c3ffcf9696318c60。本輪只在記憶體檢視，未部署|

初次無明確 quota-project 的查詢出現 429／錯誤 consumer 的 SERVICE_DISABLED，未據此判定目標資源不存在；加入 x-goog-user-project=正式目標後，Hosting／Auth／Rules／IAM 查證成功。索引移除選用 pageSize 後成功。Reader SA 資源政策解析及 installations 單欄覆寫仍保留未確認，不將工具錯誤當成權限拒絕或零資源。

## 契約與正式寫入門檻

- 正式角色：Rules 第 28–30 行以 admins/{uid} 存在為管理員；第 63–67 行只允許本人讀角色、不允許 client 寫入。Production deployment_config.dart:165–174 同樣鎖定正式 Reader 與 admins；不得把 Staging admin_roles 搬成正式授權，亦不以 enabled 欄位推定已具停權語意。
- 物資：正式 Rules 第 464–489 行允許一般登入者建立非負 inventoryQty 及修改 inventoryQty／兩個累計；與管理中心實收／實際出庫唯一交易來源衝突，阻擋完整正式庫存 Writer。STEP 10/11 舊契約證據：居民 supply_screen.dart:93–103 與 models/supply items.dart:72–90 空集合 Seed 非零庫存。由 App／資料持有人決定正式型錄與實物期初庫存；管理員盤點核定，不直接 Seed 正式庫存、不清零既有數量。交易後居民取消政策仍需共同確認。
- 需求使用 supply_requests.quantity；捐贈使用 supply_pledges.qty、pledged/delivered/cancelled。管理員實收獨立記錄，允許安全來源的 pledged 或 delivered，不偽造 delivered。開始／完成處理不扣庫存，實際出庫／實收才改庫存。Rules 允許本人修改或刪除需求／捐贈，需對交易後取消／刪除及紀錄保存另行決策。
- 線上 health_reports／敏感資料、Mesh／裝置登記及既有 supply 讀取已有管理端 Adapter；一般 health、互助、SOS 與管理進度分開。不將 UID 或 Handle 當事件 ID，不把 Mesh 最新快照當完整 SOS lifecycle；無穩定共同識別不合併。既有 Android 核對基準 main 8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a，本輪沒有重新查最新版或確認實際 APK。
- 部署程式 deployment_config.dart:191–212 明確拒絕 Production Writer／readwrite；Staging manifest 只適用合成資料。正式 Writer 需要另行核准持續授權策略、角色／取消政策及受影響程式／安全驗證，不是只改環境變數或 project 字串。
- 公告：正式 Rules 第 337–404 行允許管理員 create wire，record read/create 只驗管理員，未見 getAfter 成對檢查或 replacements/current 取代鎖規則，且仍允許管理員刪 wire。現有契約的撤回是 replaces 新公告，不能用 delete 代替。正式發送前需核准最小成對與並行一致性規則／Python 工具同步，再以使用者 Token 驗正反向案例，不能由 Writer SA 繞過 Rules。
- 公告公鑰：正式 keyId／Ed25519 公鑰須與實際 APK trust store 相符；持有人在瀏覽器選檔，只在記憶體簽章，私鑰不進後端／Secret／repo。指定對象需有效 installations 的 X25519 裝置公鑰，UID／Handle 解析及疑似冒領警告保留。未讀取任何正式私鑰；正式收件裝置現況未新增查詢。
- V1 每則最多 5 台裝置是共同協定限制。2 則／10 台單次原子上限目前位於 Staging controlled_notice.dart:81 與前端 guardedReplacements（ApiConfig.staging）；不是 V1 全域總量上限。Production 仍需 Rules 呼叫預算／取代鎖設計，不代表切非 Staging 即可安全大量發布。

## 最小分階段上線方案與責任

|階段|必要動作與執行責任|放行條件|
|Reader 正式上線|使用者／專案持有人核准 Billing 連結與費用、必要 API、正式 runtime／build 最小身分、Reader SA 資源級 TokenCreator、deployer 的必要 actAs／部署權。先 private Cloud Run 驗證，再單服務公開呼叫與 Hosting rewrite；不擴 Reader|admins 正式管理員、RS256／撤銷與角色驗證、未登入／居民／錯誤專案 Token 拒絕、全部 Writer／公告關閉、索引及實際讀取驗證、歷史 CWA 撤銷確認。已有 Hosting site 不代表可覆蓋別組網站，先確認站台所有權／現有內容|
|完整業務 Writer|另核准獨立正式 Writer、自訂最小資料交易角色及 runtime 僅對 Writer SA 的代入權；依真實業務集合定義 API 授權／稽核與可撤回能力|資料持有人＋App 組確認庫存 Seed／寫入與交易後取消；角色契約、SOS／Mesh 限制與正式索引；修正 Production fail-closed 實作並驗收。不以 IAM collection 字串假稱欄位隔離，不用合成 manifest 當營運政策|
|正式公告|通訊組提供公開 keyId／公鑰與 APK 證據；私鑰持有人自行選檔。持有人核准成對 Rules／取代鎖及 Python 相容修正|Firebase 使用者身分發布、簽章／加密、非收件者拒解、並行／原子性與回條真機驗收；單獨正式發送授權。業務 Writer 就緒不等於公告可發|
|權限未齊的替代|保留 8092 正式唯讀＋Emulator／Staging 合成操作；可另行核准精確、有期限的 Staging 展示，不重啟已撤銷 gate|不冒充正式救援寫入、不把合成回條或 Emulator 當 BLE 真機成果、不開啟目前公開 Staging Writer|

建議先核准的資源名稱（尚未建立）：hucares-admin-production（Cloud Run）、hucares-admin（asia-east1 Registry）、獨立 production runtime／build SA。建議 min=0、max=1、request-based、沿用已驗最低 CPU／記憶體；不建立 VM／VPC connector／額外常駐服務。容器只帶最小來源，不帶 ADC／DPAPI／私鑰；氣象若需正式雲端服務，另核准正式 Secret 及單 Secret runtime 讀權，不能自動複製 Staging Secret。

既有 Hosting https://bitchat-android-disaster-app.web.app 是候選正式網址，未部署最新版；Cloud Run 確切 URL 要建立後才知道。HTTPS /api rewrite 先於 SPA fallback；授權網域已含預設 Hosting 網域，自訂域名仍需另核准。費用包含 Build、Registry 儲存、Run、Firestore、Hosting、Logging／網路，免費額度不保證零費用；min=0 也不消除映像檔／資料儲存費。預算告警不是支出上限。正式 Billing 尚未連結是立即前置阻礙。

## 12/2 前最短順序與回滾

1. 使用者向 UI 原持有人確認 CWA 舊碼撤銷；確認正式站台現況、Billing 及資源限定授權（本輪不操作）。持有人／App 組同步確認庫存與取消政策；可先 Reader，不為趕期限略過 Writer 安全門檻。
2. 授權後啟用必要 API／配置最小身分；從審查來源建 Linux image，先部署 private production-readonly，檢查 metadata 身分、正式資料庫、Auth／角色及否定案例。
3. Reader 驗收後另按授權發布 Hosting；先保留原 Hosting release／rewrite 與 Run revision，HTTPS 八頁驗讀取。舊 index／Rules 不被 Hosting 部署命令連帶覆蓋。
4. 至少三台 Android（Reporter／Relay／Gateway），通訊組提供實際 APK commit／checksum、runtime project/database、帳號與可控合成情境、BLE／附近裝置／通知權限、Gateway 設定及測試時段。核對線上／斷網／BLE 多跳／重送／延遲及恢復網路；不得把原始碼或雲端測試當真機通過。
5. Writer／公告門檻及個別正式操作授權完成後才分別啟用；時間不足保留正式唯讀及合成操作展示，未完成項標待驗收。

回滾：先關業務／公告能力與 runtime Writer 代入授權（Token 可能仍有效，需後端交易內拒絕機制），流量退回已驗 Reader revision、Hosting 退回已保留 release；必要時撤回單服務公開 invoker。不得刪已完成交易、庫存稽核或公告來冒充回滾，不清空正式資料。初次正式部署前無既有正式 Reader revision 可回退，須保留當前站台設定並準備停止新服務的方案。

## 官方依據與保留事項

- https://firebase.google.com/docs/hosting/cloud-run ：Hosting／Cloud Run 串接需要 Billing；支援 asia-east1。
- https://cloud.google.com/run/pricing ：免費額度、request-based 與用量計費，非零費用保證。
- Android／BLE／手機公告仍待人工；不要求其他組新增手機進度或新事件欄位，現有不足列限制。
- 沒有確認完整組織 deny／Billing Account 授權、正式 APK、其他未知裝置、所有正式 collection-group 索引或實際收件公鑰狀況。
- Staging Reader／公告停用沿用 STEP 12.1 最近雲端證據，本輪未重跑交易或變更其配置。本機 8091～8094 HTTP 200；8085 未操作。TLS 本機已清理，遠端歷史暴露仍保留；僅 CWA 撤銷為三項歷史 blocker 中未解除者。
