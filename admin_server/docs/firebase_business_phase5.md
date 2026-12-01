# 第五階段：管理員、居民資料、健康回報與地圖後端交付

狀態：本機後端／Mock／Firestore Emulator 實作；**沒有正式切換、沒有真實 Firebase Auth 或雲端 Writer 驗收，沒有修改 UI**。
所有 API 仍是根路徑 POST + `type`。參照 [可解析的 UI Mock JSON](examples/firebase_business_phase5.json)。

## 契約盤點及保留範圍

居民 Repository 最新 main `d5083db0c5bec6531234a8a3d421ab7c89a23358` 已下載至稽核用 bare Repository，唯讀核對：

| 項目 | 居民端程式證據 | 結論 |
|---|---|---|
| 使用者 | `flutter_ui/lib/models/user.dart` AppUser.toJson；`flutter_ui/lib/services/auth_service.dart` | `users/{firebaseUid}`；文件路徑為識別依據，不採內部 id，不與 SQLite 配對 |
| 健康 Detail | `flutter_ui/lib/models/health_report.dart` toDetailJson；`health_report_publisher.dart` _FirestoreHealthReportStore | `health_reports/{uid}` 最新狀態，reportTime 以 UTC 字串寫入，不是歷史案件表 |
| 敏感健康資訊 | 同 Model.toSensitiveJson、`firestore.rules` | `health_report_sensitive/{uid}`（單數 sensitive）；電話、血型、醫療及緊急聯絡人／surveySensitive 不納入本階段管理端查詢 |
| 互助任務 | `health_report_publisher.dart`、`firestore.rules` | taskStatus／helperId 屬居民互助流程；不改動，也不當成管理員處理進度 |
| SOS | health_reports 的 sos boolean 與獨立 sos_events 契約不同 | 舊最新狀態查詢繼續可用；案件 Dashboard 只讀 sos_events，不自動匯入或合併 |

檔案中的 Project 設定不能代表實際 APK runtime；先前手機專案已由使用者確認為 `bitchat-android-disaster-app`，本次不執行手機驗收。
目前查到的管理端後端使用者 API 為 getAllUsers／getUser／searchUsers，沒有新增居民 Firebase Auth 帳號或刪除居民文件的 API；本次不新增這類寫入權限。UI 若有本機編輯按鈕，不能視為有權修改居民帳號。

既有 UI 依賴：Dashboard 的 getServiceStatus、Citizen／Emergency／Supply ViewModel 與 SQLite API；Firestore 健康及 SOS 元件使用 getFirebaseHealthReports／getFirebaseSosReports。舊 getVictimDashboard 是 SQLite 位置彙整，不能把 Firebase UID 交給它；新地圖使用獨立 getFirestoreDashboard。

## A. 明確的登入模式

| 設定 | 預設／要求 |
|---|---|
| ADMIN_AUTH_MODE | `sqlite`；或明確設定 `firebase` |
| FIREBASE_ADMIN_ENABLED | `false`；Firebase 模式必須 true，SQLite 模式不可 true |
| FIREBASE_ADMIN_ENV | Firebase 模式必填 `live` 或 `emulator` |
| FIREBASE_ADMIN_PROJECT_ID | 必填且等於 FIREBASE_PROJECT_ID |
| FIREBASE_AUTH_API_KEY | Firebase Auth Web API key；測試使用合成值。不是 service account 私鑰 |
| FIREBASE_AUTH_EMULATOR_HOST | 僅 Emulator 可設為 `127.0.0.1:9098` |
| FIRESTORE_EMULATOR_HOST | 僅 Emulator 可設為 `127.0.0.1:9099` |

Firebase 模式仍要求 FIREBASE_ENABLED=true、FIREBASE_READ_ONLY=true、NOTIFICATIONS_ENABLED=false。
live 模式只使用正式 Google Auth 端點及 RS256 簽章；只要殘留 Emulator 變數就拒絕初始化。Emulator 模式只接受 demo- Project、(default)、上述 loopback 位址，且只接受 unsigned Emulator token。
預設 SQLite 模式完全不建立 Firebase Admin Auth client，也不讀取相關 ADC。

兩種登入方式（Firebase 模式）：

```json
{"type":"login","username":"synthetic-admin@example.invalid","password":"<由操作者安全輸入>"}
```

此時 username 的語意是 Firebase Auth Email，不是舊 SQLite 管理員帳號。密碼只傳給 Firebase Auth、不存入 SQLite／Firestore，不搬移原密碼。
建議 UI 最終以 Firebase Auth SDK 登入，再交換 ID Token：

```json
{"type":"login","idToken":"<Firebase ID Token>"}
```

成功仍保留 success／token／username／zoneId，新增 authSource、adminUid、permissions、tokenType。`username` 為已驗證 UID、zoneId=null，不猜行政區。**token 是 Firebase ID Token，不是舊整數 Session，也不回傳 refreshToken**。

```json
{"success":true,"token":"<不記錄、不列印>","username":"synthetic-admin","zoneId":null,
 "authSource":"firebase","adminUid":"synthetic-admin","tokenType":"firebase_id_token",
 "permissions":["users.read","health.read","sos.read","dashboard.read"]}
```

後續一律 `Authorization: Bearer <token>`。驗證 RS256、Google 固定 JWKS、kid、audience、issuer、sub/user_id、exp/iat/auth_time；拒絕多租戶 token（目前沒有核准 tenant）。公鑰快取不超過 Cache-Control max-age／5 分鐘，併發載入合併。
每次請求還會以 accounts:lookup 驗證帳號存在、停用及 validSince；只要求 localId／disabled／validSince 欄位。角色也每次重讀，不用長效角色快取。
失敗不回退 SQLite。Auth 網路／逾時回 503／504，不是假登入成功。
目前不提供後端 refreshToken 保存或刷新 API；UI 須用 Firebase SDK 更新 ID Token，或遇 401 重新登入。正式公開入口必須使用 TLS，禁止將密碼／Token 放在 URL 或日誌。

## 管理員角色與 SOS 歷史身分

建議且已由後端驗證的資料契約：`admin_roles/{firebaseUid}`：

```json
{"schemaVersion":1,"role":"admin","enabled":true,
 "permissions":["users.read","users.contact.read","health.read","sos.read","sos.write","dashboard.read"]}
```

角色只能由受控的伺服器／管理流程建立；居民註冊的 users 文件、姓名、Email、電話或 Token 中自行附加欄位都不授權。
沒有角色文件、enabled 不是 true、role 不是 admin、未知 permission 均拒絕。一般居民不能自行發布這份角色；正式 Rules 對 admin_roles 的 client write 必須禁止，**本次不部署 Rules**。
Reader IAM 與居民端 Rules 是不同授權面；本機 Emulator 規則未證明正式 Rules 安全，仍須後續專項測試。

SOS 五支 API 共用同一 Firebase 驗證；讀取要求 sos.read、轉換要求 sos.write，交易重試與寫入前再次查帳號與角色。
歷史 SQLite 管理員保留 `actorAdminId: integer`。新 Firebase 操作使用 `actorAdminId:null, actorSource:"firebase", actorFirebaseUid:"..."`；沒有整數映射，也不更新／改寫舊紀錄。操作歷史 whitelist 已支援兩種格式。
居民 resident.state 與 handling.status 仍獨立；health_reports.status／sos／taskStatus 不受管理員案件操作影響。

## B／C. 使用者與健康查詢

| type | 請求欄位 | data／語意 | 權限 |
|---|---|---|---|
| getFirebaseUsers | limit=25(1–100)、pageToken? | users、nextPageToken；Document ID ASC | users.read |
| searchFirebaseUsers | keyword(1–100字)、searchField=name/area、limit、pageToken? | users、nextPageToken、searchScope=collection、searchMode=exact | users.read |
| getFirebaseUserById | uid | uid、name、area、registeredAt；聯絡欄位須另授權 | users.read；email/phone 另需 users.contact.read |
| getFirebaseHealthReports | limit、pageToken?、status?、keyword? | reports、nextPageToken、scannedCount；latest_per_uid | health.read |
| getFirebaseSosReports | 同上 | 同一 health_reports 原始頁中 sos=true 的資料 | health.read |
| getFirebaseHealthReportById | uid | 單筆健康 DTO；沒有則 404 | health.read |

```json
{"type":"searchFirebaseUsers","keyword":"合成","limit":25}
```
```json
{"type":"getFirebaseHealthReports","status":"輕傷","keyword":"合成","limit":25}
```
```json
{"type":"getFirebaseHealthReportById","uid":"synthetic-user"}
```

STEP 7：使用者搜尋改為 name/area 完整、大小寫相同的精確索引查詢，不掃全庫；空結果沒有來源頁 fallback。續頁必須保持 keyword/searchField/limit，游標固定搜尋快照且有簽章與期限。GET 使用者列表仍為一般上游頁面，並非固定快照。
健康回報的 keyword/status 仍是有限來源頁篩選，必須保留 nextPageToken；不宣稱全庫搜尋，status 只接受安全／輕傷／重傷／未宣告。完整新契約見 [STEP 7](step7_integration_acceptance.md)。

使用者列表只回 uid/name/area/registeredAt，不帶聯絡／醫療／緊急聯絡人／照片；詳情有額外權限才以欄位遮罩讀 email/phone，回應前再次確認權限。缺少欄位為 null。
健康回報沿用既有 DTO，未知 GPS、(0,0)、無效座標／時間維持 null，保留 dataQuality 與 location 來源／精度／定位時間未知提示；不拿 area 補定位，不假裝未宣告是安全。
`health_report_sensitive`、surveySensitive、taskStatus／helperId 均不讀取、不更新；其管理端開放範圍須由居民 App 組／專題負責人另行核准。

一般回應維持 `{"success":true,"source":"firestore","data":...}`；健康仍含 `collection:"health_reports"`。
常見錯誤：400 INVALID_ARGUMENT／INVALID_UID；401 ADMIN_BEARER_REQUIRED／FIREBASE_ID_TOKEN_INVALID／帳號撤銷；403 FIREBASE_ADMIN_REQUIRED／ADMIN_PERMISSION_DENIED；404 文件不存在；503／504 上游不可用／逾時。失敗不返回假資料或成功空列表。

## 舊 API 相容與剩餘 SQLite 依賴

SQLite 模式：getAllUsers／getUser／searchUsers、健康、需求、庫存、舊 SOS、通知與 Session 維持原行為，不改 Schema／Seed。
Firebase 模式：以下舊名稱由 Firebase adapter 處理，回傳原本 data 物件／陣列外形，新增 source 與 nextPageToken：

| 舊 type | Firebase 模式 | UI 影響 |
|---|---|---|
| getAllUsers | users 分頁，不一次全部載入 | 必須處理 nextPageToken |
| getUser | id 必須是 Firebase UID | 回傳 id 為 uid 的字串別名，明示 source=firestore，不能與 SQLite id 混用 |
| searchUsers | keyword＋searchField 全庫精確查詢 | 保留 data 陣列及搜尋中繼欄位、nextPageToken，標示精確搜尋 |
| getHealthReportsByAdmin | 健康來源頁，不使用前端 receiverAdminId 授權 | 改用 Firebase DTO；receiverAdminId 僅相容移除，不是核准區域 |
| getAllReports／getReports／searchReports | 同一健康 Reader 分頁與 keyword 篩選 | 保留 data 陣列，新增分頁；不查 SQLite |

Firebase 模式不將未遷移 API 自動轉入 SQLite；例如 updateEmergencyStatus、getVictimDashboard、通知等（物資核心與 A 模式已於 STEP 6.1 遷移）回 **409 API_NOT_MIGRATED**。它們仍可在獨立 SQLite 模式使用。
此模式隔離是為避免新 Firebase Token 被誤當舊整數 Session；**不能直接拿現有 UI 全功能切換 Firebase 模式**。物資等模組完成遷移與 UI 調整後再正式切換。
正式 admin_server.dart 仍需通過先前 SQLite 絕對路徑／既有 Schema 驗證，因為其他業務尚未移除 SQLite；本次新增 Emulator 入口完全不初始化 SQLite。

## D. Dashboard／地圖

```json
{"type":"getFirestoreDashboard","limit":25,"handlingStatus":"pending","residentState":"active"}
```

需 dashboard.read **及** sos.read。STEP 7 增加同快照全庫 COUNT：countsScope=collection、total、counts、activeSosCount、unclassifiedCount。頁內資料另外回 pageCounts/pageActiveSosCount/pageCount，地圖 markersScope=page。沒有 GPS 仍納入統計。
聚合不可用時明確 countsScope=page、total=null、statisticsStatus=unavailable 及 statisticsError；不能將當頁數當總量。complete/pageComplete 只代表清單完整性；詳見 [STEP 7](step7_integration_acceptance.md)。
health_reports 最新求救旗標與 mesh_reports 不加入案件數，不依 UID／姓名／時間猜測同一案件。居民 App 尚未發布穩定 sos_events 時，不代表新案件 Dashboard 已有手機端到端資料。
查詢錯誤由 API 回錯誤，UI 應保留最後成功資料並顯示過期／失敗，不能轉成 0 或改用 Seed。

## 本機驗收入口與環境

新增 `bin/firebase_business_emulator_server.dart`，只綁 `127.0.0.1:8086`；不啟動正式入口、不初始化 SQLite、不查 ADC、不啟用通知、不碰 8085。
Auth Emulator 使用 9098，避免與既有 Firestore 9099 衝突。設定檔 `test/emulator/firebase_business.json`。
若已運作的 Firestore Emulator 是 demo-hucares-sos，可另在獨立終端機手動啟動 Auth：

```powershell
firebase emulators:start --only auth --project demo-hucares-sos --config test/emulator/firebase_business.json
```

不要重啟或取代任何正在使用的 Emulator／8085。全新空閒環境可使用 `--only auth,firestore`，啟動前自行確認兩個 Port。
本階段**已實際執行的是簽章 Mock + 真實本機 Firestore 測試，沒有宣稱 Auth Emulator 真實登入已驗收**。

新 PowerShell 視窗、工作目錄 admin_server（以下僅設定當前程序環境，不使用 setx）：

```powershell
$env:FIREBASE_BUSINESS_EMULATOR_SERVER='true'
$env:ADMIN_AUTH_MODE='firebase'
$env:FIREBASE_ADMIN_ENABLED='true'
$env:FIREBASE_ADMIN_ENV='emulator'
$env:FIREBASE_ENABLED='true'
$env:FIREBASE_PROJECT_ID='demo-hucares-sos'
$env:FIREBASE_ADMIN_PROJECT_ID='demo-hucares-sos'
$env:FIREBASE_DATABASE_ID='(default)'
$env:FIREBASE_READ_ONLY='true'
$env:NOTIFICATIONS_ENABLED='false'
$env:FIRESTORE_WRITER_ENABLED='false'
$env:FIREBASE_AUTH_API_KEY='synthetic-local-only'
$env:FIREBASE_AUTH_EMULATOR_HOST='127.0.0.1:9098'
$env:FIRESTORE_EMULATOR_HOST='127.0.0.1:9099'
$env:FIREBASE_USERS_ENABLED='true'
$env:FIREBASE_USERS_SCOPE='project'
$env:FIREBASE_REPORTS_ENABLED='true'
$env:FIREBASE_REPORTS_SCOPE='project'
$env:SOS_ENABLED='true'
$env:SOS_READS_ENABLED='true'
$env:SOS_WRITES_ENABLED='true' # 僅這個 Emulator 入口可注入無憑證本機 writer
$env:SOS_FIREBASE_PROJECT_ID='demo-hucares-sos'
$env:SOS_FIREBASE_DATABASE_ID='(default)'
$env:SOS_SCOPE='project'
dart run bin/firebase_business_emulator_server.dart
```

此入口拒絕非 demo-hucares-sos、非 loopback 或不安全旗標；固定 8086，不使用 ADMIN_SQLITE_PATH。測試帳號與 admin_roles 只能另行在本機 Emulator 以合成資料建立，沒有預設帳密／角色種子。不能將這份設定改個 Project 名稱當成正式寫入入口。

正式 Auth 模式未啟用。後續還需 Web API key／Identity Toolkit API／Email Password provider、受控管理員帳號及 admin_roles 發布流程、角色集合 client write 禁止、TLS、Token 刷新及真實失效驗收。
live reader 授權沿用第四階段共用 factory 與獨立 reader ADC；writer 的 TokenCreator／IAM 尚未設定或驗收。這些工作不應透過降低驗證、改 FIREBASE_READ_ONLY 或提升 reader 寫入權限完成。

## 測試與交付順序

- `firebase_admin_auth_test.dart`：合成 RSA 簽章、過期／issuer／aud／UID、未授權居民、停用／撤銷、模式隔離及登入契約；全 Mock。
- `firebase_business_test.dart`：欄位遮罩、聯絡權限、分頁／篩選、GPS／時間缺漏、Firebase SOS actor 與 Dashboard；全 Mock。
- `firebase_business_http_test.dart`：完全不初始化 SQLite、真實 loopback HttpServer + Mock 雲端；慢速 Users 不阻塞 SOS／健康檢查、無降級。
- `firebase_business_emulator_test.dart`：真實本機 Firestore 角色／users／health／SOS 案件與交易操作歷史；Auth 簽章與帳號查詢仍 Mock，精確清理自有合成文件。
- 舊 SQLite、Reader、通知、啟動防護、Schema、SOS Emulator 測試繼續執行；本次不執行 Flutter 測試，因未修改 UI。

2026-11-22 最終執行：**409 項通過、0 略過**；本階段新增 38 項（Auth 23、業務 11、HTTP 3、真實本機 Firestore 1）。`dart analyze` 無 error／warning，僅既有 healthReport.dart 檔名 info；git diff --check 通過。
過程中有一次既有 Emulator「兩位管理員競爭」測試失敗，其後單項重跑 8 次及最終完整回歸通過；偶發失敗原因尚未定位，不能宣稱已修復該間歇問題。正式並行／網路故障驗收前應持續追蹤。

UI 組下一步：以 authSource 區分登入與身分；支援 Firebase SDK Token 更新；沿用列表外觀接 DTO／來源標記／分頁；聯絡欄位 nullable；健康篩選顯示來源頁範圍；新 Dashboard 用 sos_events 與有效 GPS、錯誤保留舊資料；Firebase SOS 操作改用五支案件 API，不呼叫 SQLite updateEmergencyStatus。
居民 App 組：確認 sos_events 的穩定事件發佈／撤回與進度監聽契約，審核敏感健康資訊開放權限。
通訊組：提供已驗證的 mesh 事件 ID／來源／近似座標語意；本次不讀取或合併 mesh_reports。

正式切換前仍需：管理員身分與角色佈建、Auth 實測、Reader／Writer IAM、Rules 合併測試、必要索引、真實斷線與撤權、多管理員競爭，以及手機新增／更新／撤回 SOS 端到端驗收。

## 本次檔案範圍

新增：

- `bin/firebase_business_emulator_server.dart`
- `lib/services/firebase/firebase_admin_auth.dart`
- `lib/services/firebase/firebase_admin_bootstrap.dart`
- `lib/services/firebase/firestore_dashboard.dart`
- `test/firebase_admin_auth_test.dart`
- `test/firebase_business_test.dart`
- `test/firebase_business_http_test.dart`
- `test/firebase_business_emulator_test.dart`
- `test/support/firebase_admin_fixture.dart`
- `test/emulator/firebase_business.json`
- `docs/firebase_business_phase5.md`
- `docs/examples/firebase_business_phase5.json`

修改：`bin/admin_server.dart`、`firebase_users_service.dart`、`firestore_health_report_reader.dart`、`firestore_readonly_reader.dart`、`firebase_users_bootstrap.dart`、`firebase_reports_bootstrap.dart`、SOS 的 `sos_bootstrap.dart`／`sos_event_service.dart`／`sos_read_dto.dart`／`firestore_sos_event_store.dart`，以及 pubspec.yaml／lock。
文件補充：`firebase_users_api.md`、`firebase_health_reports_api.md`、`sos_events_api.md`、`production_startup_safety.md`、`firestore_authentication.md`。
原有 `database_service.dart` 與 `integration_readonly_test.dart` 未提交修改保留；第五階段沒有修改它們。沒有 UI／居民端／正式 DB／Schema 更動。

官方依據：[Firebase ID Token 驗證](https://firebase.google.com/docs/auth/admin/verify-id-tokens)、[Auth Emulator 無簽章隔離](https://firebase.google.com/docs/emulator-suite/connect_auth)、[accounts.lookup 與 validSince](https://docs.cloud.google.com/identity-platform/docs/use-rest-api)。
