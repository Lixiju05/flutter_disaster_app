# STEP 7 整合修正與雲端驗收準備

2026-11-22；分支 integration/firestore-health-sos-readonly-20261117。沿用 STEP 6.1 A 模式，沒有新增物資／義工／調度業務功能。
已 fetch origin，main=`7394b2a`、最新可取得 UI integration/ui-polish-merge=`9dc536a`；沒有合併組員分支或修改 Flutter。未提交的啟動防護、Schema 與前六階段修改均保留。

## 1. Dashboard：全庫數量與分頁清單分開

POST `{"type":"getFirestoreDashboard","limit":25}`，需要 Firebase Bearer、dashboard.read **及** sos.read。data 外形維持原契約。

```json
{"success":true,"source":"firestore","data":{
  "events":[],"nextPageToken":null,"readTime":"2026-11-22T01:00:00.000Z",
  "counts":{"pending":10,"processing":7,"completed":2},"activeSosCount":16,
  "countsScope":"collection","total":20,"unclassifiedCount":1,
  "statisticsStatus":"ok","statisticsError":null,"statisticsFilterScope":"unfiltered_collection",
  "pageCounts":{"pending":0,"processing":0,"completed":0},"pageActiveSosCount":0,"pageCount":0,
  "markers":[],"markersScope":"page","complete":true,"pageComplete":true,
  "collection":"sos_events","mergedHealthOrMesh":false
}}
```

上例是契約展示；events/markers 省略內容，不能將其視為真實資料。六支固定 COUNT 聚合使用與清單相同 readTime：總數、pending/processing/completed 各數量，以及 active 的 pending/processing。沒有設定 count upTo 或 query limit 截斷總數，不下載全庫文件。

- 全庫 scope 是 sos_events；不包含 health_reports 的最新 SOS 旗標、mesh 或物資申請，不依人名合併案件。
- 缺 GPS 或缺事件時間的文件仍可被聚合計入適當分類；無法分類為三種管理狀態的文件計入 unclassifiedCount。原案件列表依事件時間排序，沒有該欄位的異常文件不會假裝成正常案件。
- activeSosCount 是居民 state=active 且管理 pending/processing；不要求 GPS。completed 或 withdrawn 不列為仍求救。
- 地圖只畫本頁有效座標，markersScope=page；不補 0,0 或預設校園座標。統計大於地圖標記數可以是正常結果。
- handlingStatus/residentState 只篩選列表頁，統計仍是未篩選全庫；UI 不可把兩者混為同一範圍。
- 聚合權限、索引、網路或資料格式失敗：statisticsStatus=unavailable、statisticsError 有錯誤碼、countsScope=page、total/unclassifiedCount=null；counts/activeSosCount 保留明確的分頁統計。不得將 null 顯示為全庫 0。
- complete 保留舊欄位相容，pageComplete 是同義的清單完整性；兩者均不代表全庫統計成功。UI 要用 countsScope/statisticsStatus。
- 每次讀取最多六個額外聚合 RPC，會產生索引讀取成本；本機成功不等於正式索引、配額及延遲已驗收。沒有寫入統計快取 collection。

## 2. 使用者搜尋：索引精確查詢，不再只找當頁

POST type `searchFirebaseUsers`；Firebase 模式的 `searchUsers` 是相同相容入口。保留既有 getFirebaseUsers/getAllUsers 列表及 getFirebaseUserById/getUser 詳情。

```json
{"type":"searchFirebaseUsers","keyword":"Synthetic Resident","searchField":"name","limit":25}
```
```json
{"success":true,"source":"firestore","data":{"users":[
  {"uid":"synthetic-user","name":"Synthetic Resident","area":null,"registeredAt":null}
],"nextPageToken":null,"searchScope":"collection","searchMode":"exact","searchField":"name","caseSensitive":true,"readTime":"2026-11-22T01:00:00.000Z"}}
```

- searchField 預設 name，也可 area；必須完整、大小寫相同，不是包含字詞、拼音、模糊搜尋或聯絡資訊搜尋。keyword 去除前後空白，1–100 字元，不改現有居民欄位或新增正規化欄位。
- limit 預設25，1–100；服務端 EQUAL 查詢、Document ID ASC、limit+1、欄位投影，不能由前端指定 collection/project/database。
- 游標簽章綁定 project/database/keyword/searchField/limit，15分鐘到期且 Server 重啟失效。續頁用原參數、原 token，不記錄／解析 token。第二頁固定首次查詢 readTime；中途新增資料只會在重新搜尋出現。
- 列表只回 uid/name/area/registeredAt；email/phone 僅原單筆詳情且具 users.contact.read 才提供，不可拿聯絡資訊自動對應 SQLite。
- 無結果仍 HTTP200/users=[]；沒有 fallback 到來源頁搜尋、SQLite 或 Seed。參數錯誤400、游標錯誤400；上游 QUERY_INDEX_REQUIRED/PERMISSION_DENIED/NETWORK_TIMEOUT 等維持安全錯誤分類。
- 既有 users 文件有 name/area 字串可直接使用，缺少欄位者不會匹配；需要單欄位索引及 __name__ 排序。正式專案若要求複合索引，先人工審查錯誤再建立，本次不部署。無可靠資料契約支援完整模糊搜尋，因此不宣稱已提供。
- GET 列表／詳情與唯讀 probe 不變；新搜尋使用固定 POST runQuery **唯讀**，Dashboard 使用 POST runAggregationQuery **唯讀**。共用 reader factory 明確允許這兩種讀取，不代表允許 commit/patch/delete 或交易寫入。

## 3. Auth Emulator 實際驗收

Node v24.21.0、Java27、Firebase CLI15.32.0。Firestore 9099 原已運作；本次只啟動 Auth 9098、專用 hub4408/logging4508，未操作 8085。因原 Firestore suite 已有 hub4400，CLI 的多 hub 警告屬已知情境：測試只走固定 loopback port，不用 hub 自動發現。

測試設定 test/emulator/firebase_auth_step7.json；demo-hucares-sos，獨立 CLI 暫存設定，沒有 ADC、私鑰或正式帳號。測試建立隨機合成 Email/密碼，不輸出秘密，結束只清理自行建立的帳號／文件，不清空 Emulator。

實際驗證：Email/Password 登入、Auth Emulator 簽發 ID Token、每次 accounts:lookup、Firestore admin_roles、無角色居民拒絕、角色停用、Auth 帳號停用、角色權限在 SOS／物資／使用者／健康回報一致拒絕。
過期驗證使用真實 Emulator Token 配合後端時鐘前移兩小時，不是假造 Token 或等待一小時；live verifier 仍拒絕 Emulator unsigned token（此拒絕使用 Mock transport 保證零正式網路）。SQLite 模式仍是獨立策略，Firebase 失敗不自動降級。

```powershell
# 新視窗，工作目錄為本隔離工作樹的 admin_server；只在未有9098時啟動。
$env:XDG_CONFIG_HOME=Join-Path $env:TEMP 'hucares-step7-firebase-cli'
$env:FIREBASE_CLI_DISABLE_UPDATE_CHECK='true'
$env:CI='true'
firebase.cmd emulators:start --only auth --project demo-hucares-sos --config test/emulator/firebase_auth_step7.json
```
```powershell
# 已確認本機 Firestore 9099 與 Auth 9098 都存在後，在測試視窗執行。
$env:FIREBASE_AUTH_EMULATOR_HOST='127.0.0.1:9098'
$env:SOS_TEST_EMULATOR_HOST='127.0.0.1:9099'
$env:FIREBASE_ENABLED='false'
$env:NOTIFICATIONS_ENABLED='false'
$env:GOOGLE_APPLICATION_CREDENTIALS=Join-Path $env:TEMP 'NO_SOS_TEST_CREDENTIALS.json'
dart test test/firebase_auth_live_emulator_test.dart test/step7_firestore_emulator_test.dart test/step7_read_integrations_test.dart
```

## 4. 競爭測試原因與隔離修正

後續STEP 8.20補充：完整回歸曾再次出現SOS_RETRY_REQUIRED，不能以本節較早的通過紀錄推定永遠穩定。此次補上begin再次ABORTED保留retryToken、串流ABORTED分類與5次有界指數退避，並加入確定性測試；最新完整616項通過，見 [STEP 8.20](step8_20_backend_acceptance.md)。本節仍保留當時的隔離問題與證據。

先前 SOS ABORTED 重試優先權問題已在 STEP 6 修正，保留 retryTransaction 及有限退避，本次沒有盲目增加重試上限或放寬一次提交的斷言。
本次另發現舊 SOS 分頁套件與其他套件共用 demo-hucares-sos/sos_events；即使 ID 不同，未帶測試命名空間的列表仍會讀到其他套件文件。分頁套件改為 demo-hucares-sos-pagination，且 endpoint／文件 name 同時切換，避免以「多跑一次」掩蓋資料干擾。
測試 fixture 限定 demo-*／127.0.0.1:9099／無 Authorization，ID 另加安全亂數避免只用時間在跨 isolate/process 的碰撞。統計／搜尋分別有獨立 demo 專案，沒有刪除其他人的測試資料。

新增三輪真 Auth 並行驗證：每輪兩個同 ID SOS 開始、兩個同 ID 入庫、兩個同 ID 獨立出庫同時執行；六次呼叫只產生三個實際操作及三次 replay，SOS 一筆歷史，庫存 2+3-1=4。與原 SOS／物資 Emulator 套件同時執行通過，沒有序列化整個回歸來避開競爭。
讀取／聚合逾時會中止底層請求；Dashboard 使用既有有界請求池，未解除 await 或改寫 SQLite 並行策略。

## 5. 最終 UI 交付清單（未修改 UI）

| 範圍 | UI 必須配合 |
|---|---|
| 登入／共用 Client | Firebase 模式 Bearer 為 Firebase ID Token；管理員 UID 保持字串，不轉 SQLite int。401重新登入、不自動切 SQLite；不得列印 Token／body／游標 |
| Dashboard | getFirestoreDashboard；區分 countsScope/statisticsStatus、pageCount/pageCounts、pageComplete、markersScope。聚合失敗顯示範圍／錯誤，不顯示假全庫0 |
| SOS | sos_events 用 getSosEvents/getSosEventById/getSosEventActions 及兩支處理 API；health_reports 最新 sos=true 仍是另一種唯讀來源，不自動混為同一案件 |
| 地圖 | 無有效 GPS 仍在統計與列表；不放預設標記，map marker 只代表已載入頁 |
| 使用者 | 全庫 name/area 精確搜尋；UI 要標示精確、大小寫有別，接 nextPageToken／錯誤／空狀態，不把未載入頁當搜尋完畢 |
| 健康回報 | 沿用 FirestoreHealthReportReader；敏感資料不擴充。其狀態／搜尋仍為來源頁篩選，必須看 filterScope/nextPageToken，不能假稱全庫搜尋 |
| A 模式開始 | startSupplyRequestProcessing，requestId、expectedVersion=0、clientRequestId；只改管理狀態，不出庫 |
| A 模式完成 | completeSupplyRequestProcessing，requestId、expectedVersion=1、clientRequestId；只改管理狀態，不要求先出庫、不寫居民fulfilled |
| A 模式重試 | 同操作重送同 clientRequestId及完整payload，版本衝突409先讀詳情；成功/replay都重查 getSupplyRequestById/getSupplyRequestActions，不能以原收據舊版本蓋畫面 |
| 庫存 | issueInventory 獨立記錄真實出庫；不得在開始／完成按鈕自動呼叫。成功另查庫存；不把處理紀錄或居民 fulfilled 當成已出庫 |
| 舊管理配送 API | adminDispatchSupplyRequest/adminCompleteSupplyRequest 在 Firebase模式409，不是 A 模式的別名；停用按鈕，改接上述兩支純狀態API，出庫另操作 |
| 取消／歷史 | 居民 cancelled/fulfilled 禁止新的處理操作；schemaVersion=1 管理紀錄只讀、待人工審查，不轉換、不補庫 |
| 舊調度／義工 | 停用 allocate/dispatch、Allocation/Volunteer 導覽與 Repository 呼叫；先保留舊程式／表／歷史，不遷移取消的業務 |
| 通知／逆地理編碼 | 最新已提交UI有呼叫，但 Firebase模式仍 API_NOT_MIGRATED；在核准相容授權前明示停用，不能轉成假成功或自動開正式寫入 |

管理詳情 handling 與歷史都是同一 requestId；庫存只從 supply_items.inventoryQty 讀，管理完成不作出庫統計。Dashboard 本次只計 sos_events，沒有新增未經核准的物資總量／配送追蹤欄位。
完整未遷移路由與最新 UI 程式引用見 [剩餘 API](step7_remaining_apis.md)；API 細節與 Mock JSON 見 [STEP 6.1](firestore_supply_phase6.md)。

## 6. 測試紀錄及正式驗收阻礙

STEP 7 新增16項：Mock／REST 7、相容搜尋HTTP 1、真本機 Firestore讀取2、真 Auth整合及並行6。包含 legacy searchUsers 的搜尋中繼欄位轉送及 data 陣列相容性。最終完整後端 **484項通過、0略過**。Analyze 無 error／warning，僅既有 healthReport.dart 檔名 info；格式、JSON解析及 git diff --check 通過。
中途有兩項預期修正：舊搜尋測試仍斷言 GET／source_page，已改為新精確 runQuery 契約；分頁套件切專案時一個硬編碼文件 name 未同步導致404，已改用 fixture.database，未放寬斷言。沒有將失敗隱藏為略過。

正式雲端未驗收：reader 對聚合／查詢權限及配額、索引、服務帳號 impersonation、writer IAM、正式 Auth RS256／撤銷與角色文件、合併 Rules、居民庫存寫入權責與 Seed、測試資料盤點、居民手機新 SOS／撤回／處理進度端到端。
現有獨立 writer 與通知設定仍未授權正式寫入；SOS／物資寫入開關保持原停用限制。不能拿本機 Emulator 的 unsigned token、owner 或自動索引當成雲端權限驗證。

參考：[Firestore 聚合 REST](https://firebase.google.com/docs/firestore/reference/rest/v1/projects.databases.documents/runAggregationQuery)、[唯讀 runQuery](https://firebase.google.com/docs/firestore/reference/rest/v1/projects.databases.documents/runQuery)、[Auth Emulator](https://firebase.google.com/docs/emulator-suite/connect_auth)。

## 7. 本階段檔案清單（22個，包含原未提交檔案的增補）

- 接線：bin/admin_server.dart（只補搜尋相容回應欄位）。
- Firebase：lib/services/firebase/firestore_dashboard.dart、firebase_users_service.dart、firestore_readonly_reader.dart、firestore_client_factory.dart。
- SOS：lib/services/sos/sos_event_store.dart、firestore_sos_event_store.dart（只讀聚合介面／傳輸中止，不改狀態轉換）。
- 測試：test/firebase_business_test.dart、firebase_business_http_test.dart、firestore_client_factory_test.dart、firebase_auth_live_emulator_test.dart、step7_firestore_emulator_test.dart、step7_read_integrations_test.dart、sos_emulator_test.dart、firestore_supply_emulator_test.dart、test/support/sos_emulator_fixture.dart。
- Emulator 設定：test/emulator/firebase_auth_step7.json。
- 文件：docs/firebase_users_api.md、firebase_business_phase5.md、examples/firebase_business_phase5.json、step7_integration_acceptance.md、step7_remaining_apis.md。

沒有修改 Supply A 模式 Service／Bootstrap 或 UI，沒有暫存／提交程式。原有 Schema／啟動防護等未提交工作仍保留。
