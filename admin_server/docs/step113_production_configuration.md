# STEP 11.3 環境配置與 API 邊界

狀態：本機部署準備；未部署、未開正式寫入。日期：2026-11-28（臺灣）。

## 入口與模式

新入口 `admin_server/bin/firebase_deployment_server.dart` 重用既有 Firebase Service／API Handler，不呼叫舊入口 main、DatabaseService.init、Seed 或 SQLite 登入。舊 `admin_server.dart`、8084／8085 與各隔離入口保留，不改正式 SQLite 初始化策略。

|DEPLOYMENT_MODE|專案／DB|身分與監聽|目前能力|
|---|---|---|---|
|filming-demo|沿用既有拍攝隔離入口|不走新入口|新入口直接拒絕，禁止操作8085|
|local-emulator|demo-hucares-sos 或 demo-hucares-deploy／(default)|9098 Auth、9099 Firestore；loopback|唯讀預設，可分別核准本機 SOS／health／supply 寫入|
|staging|hucares-staging／(default)|明確 Reader ADC 或容器 metadata|新入口唯讀；既有8088限定manifest驗收機制不搬進容器|
|production-readonly|bitchat-android-disaster-app／(default)|正式 Reader，admins 存在契約；容器metadata|唯讀；含health_reports最新SOS快照，不捏造完整生命週期|
|production-readwrite|同上|預留獨立Writer Factory能力|啟動拒絕 DEPLOYMENT_CLOUD_WRITES_REQUIRE_REVIEW；角色、取消及庫存權責未核准，不能只改旗標開啟|

## 必要設定（沒有隱含專案、DB、Port或登入降級）

|名稱|值／限制|
|---|---|
|DEPLOYMENT_MODE|上表精確列舉|
|FIREBASE_ENABLED / FIREBASE_READ_ONLY|均明確 true；不變更舊全域唯讀開關|
|FIREBASE_PROJECT_ID / FIREBASE_DATABASE_ID|依模式固定；DB只能(default)，別名設定若不同即拒絕|
|ADMIN_AUTH_MODE|firebase（若提供）；不接受sqlite|
|FIREBASE_ADMIN_ROLE_COLLECTION|正式admins；本機／staging admin_roles|
|FIREBASE_AUTH_API_KEY|該專案的Firebase公開Web API識別碼；不可使用氣象服務Key替代。Token仍須驗專案／簽章／帳號／角色|
|PORT|1024–65535；不可使用8085/8086/8087/8088/8091/8092/8093/9098/9099；容器由Cloud Run注入8080|
|CORS_ALLOWED_ORIGINS|最多8個逗號分隔、精確HTTPS origin；禁止*、userinfo、路徑、query；本機非容器另允許http://127.0.0.1:port|
|DEPLOYMENT_CREDENTIAL_MODE|emulator（只本機）、impersonated-adc（只非容器）、metadata（只容器）|
|DEPLOYMENT_CONTAINER|容器true，綁0.0.0.0；其他模式loopback|
|FIRESTORE_READER_SERVICE_ACCOUNT|正式既有hucares-firestore-reader；staging既有hucares-test-reader，必須屬各自專案|
|FIRESTORE_READER_ADC_FILE|非容器雲端模式必須明確絕對路徑，內容必須是指定Reader impersonated ADC；不自動選預設ADC|
|FIRESTORE_RUNTIME_SERVICE_ACCOUNT|metadata模式必要；明確指定附掛的同專案runtime SA，與Reader／Writer不同|
|K_SERVICE|Cloud Run自動注入；metadata模式需要，不能用它單獨證明身分|
|FIREBASE_AUTH_EMULATOR_HOST / FIRESTORE_EMULATOR_HOST|只本機允許127.0.0.1:9098／9099，雲端模式必須不存在|

`GOOGLE_APPLICATION_CREDENTIALS`、`GCE_METADATA_HOST` 在容器模式禁止；不接受容器掛載本機ADC或任意metadata endpoint。實際metadata專案及附掛SA email須與配置相同，才呼叫固定IAM Credentials目標。所有身份客戶端均有明確資源範圍及逾時。

`DEPLOYMENT_SOS_WRITES`、`DEPLOYMENT_HEALTH_WRITES`、`DEPLOYMENT_SUPPLY_WRITES` 分別預設false。雲端新入口任一true（或DEPLOYMENT_WRITER_ENABLED=true）均拒絕啟動，保留跨組審查。Writer metadata Factory 可用Mock獨立驗證，不代表新入口已核准雲端Writer。

舊 `FIRESTORE_WRITER_ENABLED`、`SOS_WRITES_ENABLED`、`SUPPLY_WRITES_ENABLED`、`NOTIFICATIONS_ENABLED`、`ADMIN_NOTICE_PUBLISHING_ENABLED` 必須false；不搬入STAGING_UI_ACCEPTANCE_RUN或WRITE_MANIFEST。未知／拼錯布林值拒絕，不轉成false掩蓋設定錯誤。

氣象須明確設定 `CWA_WEATHER_ENABLED=true`；`CWA_API_KEY` 僅由後端既有WeatherProxy取用（環境／未來Secret Manager），本輪未提供或調用真實Key。缺少時維持明確未設定，不回假氣象。

## API 與資料來源（契約沿用 backend_ui_api_contract.md）

全部業務API為 `POST /api` 或 `/`，JSON `type` 路由；登入後 `Authorization: Bearer <Firebase ID Token>`，不是SA OAuth。除健康檢查、狀態、登入代理，逐請求驗Auth／帳號與角色；每項Service再驗既有權限。沒有SQLite回退。

|API|資料／授權|新入口讀寫能力|
|---|---|---|
|cloudAuth、login|Firebase Auth signIn／refresh、驗簽、lookup、roles|登入／更新記憶體Session，不建立Auth帳號、不寫業務資料|
|getServiceStatus、GET /healthz、GET /readyz|非敏感啟動狀態|不查使用者，不輸出SA／路徑／憑證|
|getFirebaseUsers、getFirebaseUserById、searchFirebaseUsers|users；Reader＋Firebase管理員；白名單／聯絡資料政策沿用|分頁、UID／姓名／area精確查詢；不任意刪改居民|
|getAllUsers、getUser、searchUsers|上述Firestore相容投影|保留既有JSON相容，不使用SQLite數字ID|
|getFirebaseHealthReports、getFirebaseHealthReportById、getFirebaseSosReports|health_reports、必要health_report_sensitive；Reader|最新狀態，不是歷史事件；sos=true才SOS|
|getAllReports、getReports、searchReports、getHealthReportsByAdmin|health_reports相容API|仍為Firestore，不去SQLite|
|getReadonlySosReports、getReadonlySosReportById、getReadonlyDashboard|正式模式health_reports快照|支援目前手機契約；不把文件UID當sosEventId|
|getSosEvents、getSosEventById、getSosEventActions|sos_events及actions；Reader|穩定事件契約／索引另待正式確認|
|startSosEventProcessing、completeSosEventProcessing|sos_events、actions原子交易|只本機可獨立開；雲端拒絕|
|getRescueUsers、getHealthReportHandling、getHealthReportActions|最新health及獨立handling／operations、可靠SOS關聯|不依相同UID猜測同一事件|
|startHealthReportProcessing、completeHealthReportProcessing|health_report_handling／operations或已可靠關聯SOS|只本機可開；健康／互助／撤回不自動完成救援|
|getFirestoreDashboard|既有Firestore聚合、sos_events、users、健康／物資投影|全庫與來源分頁範圍沿用明確標示，不以錯誤當0|
|getMeshReports、getMeshReportByHandle|mesh_reports、reporter_handles/.../installations|驗章／解壓限額、身分證據、來源區分沿用；不合併未知事件|
|getMeshSupplyPackets|mesh_supply_packets及exchangeId對照|只讀；Gateway不等於原始居民|
|getInventory、getStationInventory、getInventoryById|supply_items單一中心|不初始化或Seed雲端庫存|
|getSupplyRequestDetails、getRequestsByAdmin、getSupplyRequestById、getSupplyRequestActions|supply_requests、supply_request_handling／issues／operations|居民狀態與管理A模式分開|
|getSupplyPledges、getSupplyPledgeById、getInventoryMovements|supply_pledges、supply_pledge_receipts、supply_operations|qty與承諾／實收區分；delivered不自動入庫|
|startSupplyRequestProcessing、completeSupplyRequestProcessing|管理端handling與history|只本機可開；不自動出庫|
|addInventory、updateStock、issueInventory、confirmSupplyPledgeReceipt、既有需求寫入|實收／實際出庫與operations原子交易|只本機可開；expectedVersion、clientRequestId、不安全寫入不重試|
|getWeatherData|後端CWA Proxy|未設定／逾時顯示錯誤，不把Key送Web|
|Admin Notice歷史／回條|瀏覽器Firebase ID Token直接讀admin_notices／records／receipts／裝置登記；Rules|新Hosted profile全部禁發布／更正／撤回；沒有SA發布API|
|allocate、dispatch、義工、配送追蹤與未遷移SQLiteAPI|舊API保留在原模式|新入口409 API_NOT_MIGRATED或既有明確409，不假成功|

沒有新增SQLite表、Schema Migration、居民collection或跨中心功能。完整供UI的欄位／JSON以既有API文件為準；本輪只新增cloudAuth代理與健康檢查／部署配置。

## 本機啟動（不替換三套環境）

```powershell
# 在目前管理端工作樹根目錄；先確認9098／9099已在運作。
.\tool\start_step113_preacceptance.ps1 -Dart "$env:USERPROFILE\Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe"
# 新8089僅loopback、(default)合成測試資料；不是puli-demo展示環境。
# 停止本視窗新服務用 Ctrl+C；不要停止8085或原三套服務。
```

新入口不提供固定測試帳密。實際展示仍使用原8091／8092／8093及原帳號；不需要重設密碼。上述腳本只暫時設定當前程序環境、結束後還原，不寫ADC。
