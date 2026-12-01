# SOS 五支 API 統一契約（第二階段）

> 第五階段補充：`ADMIN_AUTH_MODE=firebase` 時使用 Firebase ID Token、帳號狀態與 admin_roles 權限；SQLite 模式仍用原 Session。新操作歷史為 actorAdminId=null、actorSource=firebase、actorFirebaseUid；舊整數紀錄保留。詳見 [第五階段交付契約](firebase_business_phase5.md)。

狀態：後端與 Mock／隔離 HTTP 已實作，正式寫入、居民 App 發布、UI、Rules／IAM 及真實端到端尚未驗收。
案件唯一正式來源為 Firestore `sos_events`；不建立 SQLite SOS 表，不自動匯入舊 emergency_requests 或 health_reports。
本次沒有修改／重啟現有 8085；**其目前執行中的程式不會因檔案更新而自動提供新 API**。

## 呼叫與授權

五支皆為既有 Dart Server 根路徑 POST：

```http
Content-Type: application/json
Authorization: Bearer <目前Server登入回傳的管理員Token>
```

每次驗證 Session、SQLite 管理員是否仍存在，以及 `SOS_ADMIN_IDS` 允許清單。查詢完成、回傳前再次驗證，途中失效不洩漏資料。
`SOS_SCOPE=project` 代表明確核准全專案 SOS 案件；目前沒有推測行政區、依姓名配對或另行縮小案件範圍。沒有此授權的管理員不得呼叫。
不接受前端 adminId、Project、Database、Collection。所有回應 `Cache-Control: no-store`，不得將 Token、UID、個資、游標或原始 Firestore 回應寫進日誌。

## 獨立開關

以下是未來經核准才設定的值，本文件不會開啟任何服務：

```text
SOS_ENABLED=true
SOS_READS_ENABLED=true
SOS_WRITES_ENABLED=false
SOS_FIREBASE_PROJECT_ID=bitchat-android-disaster-app
SOS_FIREBASE_DATABASE_ID=(default)
SOS_SCOPE=project
SOS_ADMIN_IDS=<允許的SQLite數字admins.id，逗號分隔>
```

- 三個 SOS 功能旗標預設都是 false；停用時不建立 client／取得 ADC／連線。
- `SOS_ENABLED=true` 時須至少啟用 reads 或 writes。只讀模式使用既有 ADC client factory，沒有 commit／transaction 權限需求，REST transport 也直接禁止寫入端點。
- 查詢使用 GET 及 POST `documents:runQuery`；**runQuery 是唯讀查詢，不是 Firestore 寫入**。既有 Reports Reader 的 GET-only 規則完全不變。
- `SOS_WRITES_ENABLED=true` 另需 `FIRESTORE_WRITER_ENABLED=true` 與完整的獨立 writer 授權設定；正式入口經 SOS bootstrap 接入共用 factory。缺少開關時 `SOS_APPROVED_WRITER_REQUIRED`，不會拿 reader 嘗試寫入。設定／IAM 與待核准步驟見 [共用授權文件](firestore_authentication.md)。Mock／Emulator 仍可注入受控 factory。
- 同時啟用時，讀取 client 與 writer client 分開；不能把 reader 身分拿來嘗試寫入。
- 與共用 FIREBASE_PROJECT_ID／FIREBASE_DATABASE_ID（若有設定）必須一致；不更改 FIREBASE_READ_ONLY 或通知設定。

## 1. getSosEvents

```json
{"type":"getSosEvents","limit":25,"handlingStatus":"pending","residentState":"active"}
```

| 欄位 | 型別 | 規則 |
|---|---|---|
| type | string | 固定 getSosEvents |
| limit | integer，可省略 | 預設 25，1–100 |
| handlingStatus | string，可省略 | pending / processing / completed；省略代表全部，不傳 null |
| residentState | string，可省略 | active / withdrawn；省略代表全部，不傳 null |
| pageToken | string，可省略 | 原樣使用前次 nextPageToken；不可傳 null、空字串或自行組合 |

```json
{
  "success": true,
  "source": "firestore",
  "data": {
    "events": [
      {
        "schemaVersion": 1,
        "sosEventId": "11111111-1111-4111-8111-111111111111",
        "reporterUid": "synthetic-user-for-ui-only",
        "name": "合成測試民眾",
        "createdAt": "2026-11-22T01:00:01.000Z",
        "resident": {
          "state": "active",
          "healthStatus": "未宣告",
          "description": null,
          "reportedAt": "2026-11-22T01:00:00.000Z",
          "withdrawnAt": null,
          "location": {"latitude": null,"longitude": null,"capturedAt": null,"accuracyMeters": null,"source": "unknown"}
        },
        "handling": {"status": "pending","version": 0,"startedAt": null,"completedAt": null,"updatedAt": "2026-11-22T01:00:01.000Z"}
      }
    ],
    "nextPageToken": null,
    "readTime": "2026-11-22T01:10:00.000Z"
  }
}
```

第二頁保持原 limit／篩選條件，增加 `pageToken`。空集合為 `events:[]`、`nextPageToken:null`，不代表查詢失敗。
沒有提供 totalCount；單頁 events.length 不是整體 SOS 數。統計須遍歷同一快照或另外設計統計 API。

### 排序與快照

- 固定 `resident.reportedAt DESC, __name__ DESC`，相同時間按文件 ID 降冪。
- reportedAt 是來源文件提供的居民回報時間，**不假稱是伺服器收件時間或不可變的首次求救時間**。若居民端更新此欄位，重新整理後可改變排序。
- 首頁先用僅投影文件名稱的限量查詢取得 readTime，再以該 readTime 查詢；後續頁使用相同快照與 startAfter 游標。翻頁期間新送／撤回／更新不會改動該次清單；看最新狀態請清除游標重新整理。
- 每頁只讀 limit+1 筆判斷下一頁，不掃描整個集合。首頁另有最多一筆的快照探測成本。
- 游標以 HMAC 驗證，綁定專案、Database、集合／事件、limit、篩選、排序位置與快照，15 分鐘有效。程序重啟會失效；不支援跨程序共用游標。失效時回第一頁，不偷偷切換快照。
- Firestore orderBy 不包含完全缺少排序欄位的文件。新事件必須有 `resident.reportedAt`（Timestamp 或明確 null）；null 排最後。缺欄位舊事件仍可用 getSosEventById 查詢。本模組不自動補時間、不修改 Schema／正式文件。
- 列表若遇排序欄位不是 Timestamp/null，回 `SOS_SORT_FIELD_INVALID`，不靜默跳過；detail 可安全正規化有時區 ISO 字串。
- 複合篩選可能需要索引；缺少時回明確 `SOS_QUERY_INDEX_REQUIRED`，不能當成 0 筆。

## 2. getSosEventById

```json
{"type":"getSosEventById","sosEventId":"11111111-1111-4111-8111-111111111111"}
```

```json
{
  "success": true,
  "source": "firestore",
  "data": {
    "event": {
      "schemaVersion": 1,
      "sosEventId": "11111111-1111-4111-8111-111111111111",
      "reporterUid": "synthetic-user-for-ui-only",
      "name": null,
      "createdAt": null,
      "resident": {
        "state": "active", "healthStatus": null, "description": null,
        "reportedAt": null, "withdrawnAt": null,
        "location": {"latitude": null,"longitude": null,"capturedAt": null,"accuracyMeters": null,"source": null}
      },
      "handling": {"status":"pending","version":0,"startedAt":null,"completedAt":null,"updatedAt":null}
    }
  }
}
```

回傳完整的**核准案件欄位**，不是整份原始 Firestore JSON；不補查 users、SQLite 或敏感醫療資料。
不存在回 404；核心身分／狀態契約不相容回 409，不建立替代資料。

## 3. getSosEventActions

```json
{"type":"getSosEventActions","sosEventId":"11111111-1111-4111-8111-111111111111","limit":25}
```

```json
{
  "success": true,
  "source": "firestore",
  "data": {
    "sosEventId": "11111111-1111-4111-8111-111111111111",
    "actions": [
      {
        "schemaVersion":1,
        "sosEventId":"11111111-1111-4111-8111-111111111111",
        "operationId":"22222222-2222-4222-8222-222222222222",
        "action":"startSosEventProcessing",
        "actorAdminId":7,
        "fromStatus":"pending","toStatus":"processing",
        "fromVersion":0,"toVersion":1,
        "actedAt":"2026-11-22T01:05:00.000Z"
      }
    ],
    "nextPageToken":null,
    "readTime":"2026-11-22T01:10:00.000Z"
  }
}
```

limit／pageToken 規則同列表；固定 `actedAt DESC, __name__ DESC`，使用同一快照。
先確認父案件存在與契約；不存在回 404，案件存在但沒操作紀錄則回 `actions:[]`。
缺少 actedAt 的舊紀錄不在排序查詢中；新寫入由 server timestamp 保證此欄位。不接受其他事件的游標。
SQLite 模式的 actorAdminId 是管理員數字 ID。Firebase 模式為 null，另回 actorSource="firebase"、actorFirebaseUid（UID 字串）；不能轉成整數、不能與舊 ID 混用，也不回傳帳密或內部備註。

## 4. startSosEventProcessing

```json
{"type":"startSosEventProcessing","sosEventId":"11111111-1111-4111-8111-111111111111","expectedVersion":0,"clientRequestId":"22222222-2222-4222-8222-222222222222"}
```

```json
{"success":true,"source":"firestore","data":{"sosEventId":"11111111-1111-4111-8111-111111111111","operationId":"22222222-2222-4222-8222-222222222222","handlingStatus":"processing","version":1,"replayed":false,"semantics":"operation_result"}}
```

## 5. completeSosEventProcessing

```json
{"type":"completeSosEventProcessing","sosEventId":"11111111-1111-4111-8111-111111111111","expectedVersion":1,"clientRequestId":"33333333-3333-4333-8333-333333333333"}
```

```json
{"success":true,"source":"firestore","data":{"sosEventId":"11111111-1111-4111-8111-111111111111","operationId":"33333333-3333-4333-8333-333333333333","handlingStatus":"completed","version":2,"replayed":false,"semantics":"operation_result"}}
```

兩支寫入保留第一階段契約：expectedVersion 為非負整數，相同操作重試沿用 clientRequestId；不同按鈕用新操作 ID。
相同 ID 不同內容／操作者拒絕。成功後重新讀單筆最新狀態；replayed 回應是原操作收據，不能覆蓋 UI 已有的新版本。
pending → processing → completed；不允許直接完成 pending；pending 已撤回不能開始，processing 撤回後仍可完成。管理員操作不修改居民 state／healthStatus。
案件與 action 在同一 transaction；未確認 commit 不回成功。詳見 [第一階段文件](sos_events_phase1.md)。

## 回應型別與 nullable

| 路徑 | 型別／語意 |
|---|---|
| success / source | boolean / 固定 string firestore |
| data.events / data.actions | array，空集合是 [] |
| data.event | object；不存在使用 404，不回假空物件 |
| schemaVersion | integer，現階段 1 |
| sosEventId / reporterUid | 必要 string；文件路徑 ID 必須等於 sosEventId；不與 SQLite userId 混用 |
| name | string 或 null；僅來自事件文件 name，沒有就 null |
| resident.state | active / withdrawn；不是管理員狀態 |
| resident.healthStatus | 安全／輕傷／重傷／未宣告或 null；缺漏／無法辨識不是安全 |
| resident.description | string 或 null，不補假說明 |
| resident.location | 固定 object，即使全部未知也保留；不是 users.area |
| latitude / longitude | number 或 null；範圍合法、有限值且成對，(0,0)／不成對回 null |
| accuracyMeters | 非負有限 number 或 null |
| location.source | string 或 null，來源提供值，不宣稱即時定位 |
| handling.status | pending / processing / completed |
| handling.version | 非負 integer，更新必須使用此版本 |
| actorAdminId | SQLite 舊紀錄為正整數；Firebase 操作為 null |
| actorSource / actorFirebaseUid | Firebase 操作分別為 firebase／已驗證 UID；舊紀錄可無這兩欄 |
| fromVersion / toVersion | 非負 integer；toVersion = fromVersion + 1 |
| action | startSosEventProcessing / completeSosEventProcessing |
| 所有時間 | UTC ISO 8601 string（Z）或 null；createdAt、reportedAt、withdrawnAt、capturedAt、startedAt、completedAt、updatedAt、actedAt |
| nextPageToken | 不透明 string 或 null；null 代表沒有下一頁 |
| readTime | 分頁快照 UTC ISO 8601 string；列表／歷史回傳，單筆不回傳 |
| replayed | boolean，只有寫入回應 |

沒有時區／無效的展示時間回 null，不拿接收時間補事件時間；Firestore 原始文件不被修改。

## 錯誤

```json
{"success":false,"source":"firestore","code":"SOS_VERSION_CONFLICT","message":"SOS operation was not confirmed; check the code and retry with the same clientRequestId when appropriate"}
```

| HTTP | code／UI 處理 |
|---|---|
| 400 | SOS_INVALID_ARGUMENT：修正參數；SOS_INVALID_PAGE_TOKEN／SOS_PAGE_TOKEN_EXPIRED：保留畫面並重新載入第一頁 |
| 401 | ADMIN_SESSION_REQUIRED：重新登入 |
| 403 | ADMIN_DISABLED／SOS_ADMIN_FORBIDDEN：顯示無權限，不換成假資料 |
| 404 | SOS_NOT_FOUND：顯示事件不存在 |
| 409 | SOS_VERSION_CONFLICT／SOS_STATE_CONFLICT：重新查詢；SOS_IDEMPOTENCY_CONFLICT：不得盲目重送；SOS_EVENT_SCHEMA_INVALID／SOS_ACTION_SCHEMA_INVALID／SOS_SORT_FIELD_INVALID：資料契約不相容 |
| 429 | SOS_BUSY：保留既有資料，稍後重試 |
| 503 | SOS_DISABLED／SOS_READS_DISABLED／SOS_WRITES_DISABLED：功能未啟用；SOS_QUERY_INDEX_REQUIRED：由後端負責人審查索引；SOS_FIRESTORE_AUTHORIZATION_FAILED：檢查伺服器 IAM／ADC；SOS_STORE_UNAVAILABLE／SOS_STORE_RESPONSE_INVALID：查詢失敗，不能顯示成無 SOS |
| 503 | SOS_COMMIT_UNCONFIRMED：寫入結果未知，沿用相同 clientRequestId 重試後再查最新案件 |

## 索引與驗收

未部署任何索引。測試專案應評估 sos_events 的以下 collection-scope 複合索引：

1. handling.status ASC、resident.reportedAt DESC。
2. resident.state ASC、resident.reportedAt DESC。
3. handling.status ASC、resident.state ASC、resident.reportedAt DESC。

文件 ID 降冪為最後穩定排序鍵；實際所需索引以 Emulator／測試專案驗收及官方錯誤為準，不回傳含敏感內容的索引建立連結。

```powershell
dart test test/sos_reads_test.dart test/sos_reads_rest_test.dart test/sos_http_test.dart
dart analyze
# 另行啟動本機 Emulator 後才執行；不會啟動或關閉 8085：
$env:SOS_TEST_EMULATOR_HOST='127.0.0.1:9099'
dart test test/sos_emulator_test.dart
Remove-Item Env:SOS_TEST_EMULATOR_HOST
```

Emulator 固定 demo-hucares-sos、loopback、合成事件；測試缺少 Emulator 時明確 skip，不能宣稱真實 Firestore 成功。
正式驗收仍需經核准的 writer、Rules／IAM、索引、居民穩定事件發布與 UI 串接。

尚未有 Emulator 時，可由負責人在第一個 PowerShell 視窗手動建立**全新 TEMP 設定目錄**後啟動（須先備妥 Firebase CLI／相容 Java；本次未代為安裝、下載或啟動）：

```powershell
$ErrorActionPreference='Stop'
if (Get-NetTCPConnection -State Listen -LocalPort 9099 -ErrorAction SilentlyContinue) {
  throw '9099 已被使用，請確認原程序；不要停止 8085'
}
$emulatorRoot = Join-Path ([IO.Path]::GetTempPath()) ('hucares-sos-emulator-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $emulatorRoot -ErrorAction Stop | Out-Null
$emulatorConfig = Join-Path $emulatorRoot 'firebase.json'
$settings = @{ emulators = @{ firestore = @{ host='127.0.0.1'; port=9099 }; ui=@{ enabled=$false }; singleProjectMode=$true } }
[IO.File]::WriteAllText($emulatorConfig, ($settings | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
Set-Location $emulatorRoot
firebase emulators:start --only firestore --project demo-hucares-sos --config $emulatorConfig
```

第二個視窗在本開發工作樹的 admin_server 目錄，執行上面的 `SOS_TEST_EMULATOR_HOST` 測試指令。**不要把正式 Project ID 傳入這組測試**。此 Emulator 模式僅驗證資料及 REST 交易／查詢，不代表正式 Rules 已受保護；Rules 必須另外加上專門的權限測試。單靠開關不能解除正式 writer factory 防護。

UI 可使用 [純合成 Mock JSON](examples/sos_events_mock.json) 開發，不能當作真實 API／手機驗收證據，也不能自動變成正式查詢失敗時的替代資料。

## 本次實際驗證

- 本階段新增 27 項測試，最終完整後端 349 項通過、1 項 Emulator 測試略過。
- 首次完整回歸及單獨重跑發現既有合成子程序退出逾時；只在測試父程序送 STOP 後補關閉 stdin，並保留既有 keep-alive 清理、斷言及 80 秒門檻。修正後單測約 9 秒通過，完整回歸約 48 秒通過。
- dart analyze 無 error／warning，僅既有 healthReport.dart 檔名 info；git diff --check 通過。
- 沒有啟動 Emulator、正式後端或操作實際 8085。沒有呼叫正式 Firestore；沒有修改 IAM、Rules、正式／拍攝 SQLite 或 Flutter。
- 真實查詢、索引、Emulator readTime 支援及正式寫入授權仍須實際驗收，不能由 Mock 結果推定。

## 第三階段：2026-11-22 本機 Emulator 實際驗收

環境：Node.js 24.21.0、npm 11.19.0、Java 27、Firebase CLI 15.32.0、Firestore Emulator 1.22.0。
沒有安裝系統工具或變更 PowerShell 執行政策；使用既有 npm.cmd／firebase.cmd。
既有 firebase.json 只有 Flutter 設定，另建 TEMP firebase.json、空白 XDG_CONFIG_HOME 與 FIREBASE_EMULATORS_PATH。JAR 只下載至該隔離快取；啟動專案固定 demo-hucares-sos、Firestore 固定 127.0.0.1:9099，UI 關閉。不使用既有 CLI 登入或 ADC，測試將憑證路徑指向不存在檔案，沒有修改真正 ADC。

發現並修正：Emulator transaction 內 GET 不存在的文件會逾時；改用正式 REST 支援的 `documents:batchGet`，依 found／missing 精準判斷結果，沿用同一 transaction，不繞過交易或放寬 timeout。
交易內 batchGet 必須用 writer client；獨立 reader client 僅用於不屬於 writer transaction 的 GET／runQuery，避免跨身分混用交易。新增 Mock 測試確認此界線。

`test/support/sos_emulator_fixture.dart` 的測試 transport 只允許 http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/(default)/documents，拒絕 Authorization、其他主機／專案／Port，並禁止重新導向。每筆合成案件使用唯一 ID，清理僅處理自己建立的精準路徑，不清空集合。

本次 **8 項實際 Emulator 測試通過**：

1. 建立案件、pending → processing → completed、歷史分頁與冪等重放。
2. 列表、雙狀態篩選、穩定分頁、詳情、未知 GPS 保留 null。
3. 兩位管理員競爭只成功一次、只產生一筆 action。
4. 同時送出相同操作，只有一次寫入，其餘回原收據。
5. 刻意讓 commit 第二筆 action 的 exists=false 前置條件失敗；三次重試耗盡，案件沒有部分更新，既有 action 未被覆蓋。
6. Timestamp 以 server transform 保存，案件開始時間等於同一次 commit 的 action 時間；居民、原時間精度及未知擴充欄位保留。
7. 未授權操作不發出雲端請求；非法轉換／版本不新增歷史。
8. 首頁之後改變案件回報時間，舊游標仍讀原快照與排序；重新查首頁才反映新時間。

含 Emulator 的完整後端套件 **358 項通過、0 略過**，約 48 秒。dart analyze 無 error／warning，僅原有 healthReport.dart 檔名 info；git diff --check 通過。
本次沒有修改正式資料庫、居民 App、Flutter UI、Firebase 全域唯讀設定、正式 IAM／Rules，也沒有啟停 8085 或提交 Git。

**尚未驗證**：正式 ADC writer 身分、IAM 最小權限、正式複合索引、網路／連線及 quota、居民端 Rules 與手機端到端。Emulator 本次採開放測試規則；Service 授權測試通過不能取代 Firebase Rules／IAM 驗收。沒有索引報錯也不能證明正式專案索引齊全。
正式寫入仍由 SOS_APPROVED_WRITER_REQUIRED 防護，必須先核准獨立 writer 再接入；不可提升 reader 權限或直接把全域 FIREBASE_READ_ONLY 改成 false。
