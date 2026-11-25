# STEP 8.19：hucares-staging 真實查詢與索引驗收

## STEP 8已結案

STEP 8.20新增收據及28項剩餘查詢已核對：14份原提案created_and_verified，剩餘查詢全部success_with_data、not_verified/index_required/error皆0。詳見 [最終驗收](step8_20_backend_acceptance.md) 與 [去識別化證據](step8_20_final_cloud_acceptance.json)。本節下方9個未驗證是索引驗收當時的歷史缺口，現在已補驗，不再要求重建索引、重跑Writer/Rules或新增後端階段。

## 最新已驗收結果：索引建立後

已實際讀取 Repository 外最新報告 `hucares-sos-index-acceptance-e95d601235374118aa374e468c00c66d.json`，核對固定 hucares-staging/(default)、三個 READY、11/11 SOS 篩選成功。去識別化摘要保存在 [索引完成報告](step8_19_indexes_ready_20261123.json)，原始修復前報告仍保留。

| 結果 | 數量 |
|---|---:|
| success_with_data | 21 |
| success_no_data | 11 |
| not_verified | 9 |
| index_required | 0 |
| error | 0 |

`fullIndexCoverageClaimed=false`。11 組索引查詢可執行，不等於每種狀態都有樣本，更不代表 HTTP 授權、手機端到端或全索引覆蓋。下方缺索引與舊回歸失敗內容均是**修復前歷史紀錄**，不覆蓋本節最新結果。

剩餘九項與最小合成資料核准清單見 [STEP 8.20](step8_20_backend_acceptance.md)。本輪未重跑雲端 Writer、Reader IAM、Rules、索引建立或 cleanup。

## 歷史：索引建立前與啟動修正（2026-11-23）

使用者已核准本文三個 SOS Collection 複合索引（包含 `__name__ DESC`）。首次工具執行時沒有可見的 gcloud active account；使用者其後已回報成功恢復登入、列出 0 個索引。此次只修正 local_validation 啟動錯誤，**未建立任何雲端索引、未宣稱 READY，也未重跑雲端查詢**。下方原始 11 項缺索引結果仍是修復前的證據；沒有覆寫既有 JSON 報告。

新增 `tool/staging_sos_indexes.ps1`，供已登入且具備 staging 索引權限的操作人員在 Windows PowerShell 5.1 一次執行。它在網路操作前本機驗證 Reader ADC、固定 project/database；使用操作人員既有 gcloud 權限列出/建立索引，不更改 ADC、IAM 或全域 impersonation。沒有 active account、隱含 impersonation、權限不足或索引 NEEDS_REPAIR 時停止，不自動授權或刪除重建。

```powershell
$ErrorActionPreference = 'Stop'
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117\admin_server'
# 沿用使用者已成功登入的操作人員設定；不重新登入、不修改 ADC。
$env:CLOUDSDK_CONFIG = "$HOME.config\gcloud-hucares-staging"
$readerAdc = 'C:\Users\User\.config\gcloud-hucares-staging\application_default_credentials.json'
$dart = 'C:\Users\User\Flutter\flutter\bin\cache\dart-sdk\bin\dart.exe'
$gcloud = "$env:LOCALAPPDATA\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd"
foreach ($entry in @{
  'operator_config'=$env:CLOUDSDK_CONFIG
  'reader_adc'=$readerAdc
  'dart_sdk'=$dart
  'gcloud'=$gcloud
  'backend_packages'=(Join-Path (Get-Location) '.dart_tool\package_config.json')
}.GetEnumerator()) {
  if (-not (Test-Path -LiteralPath $entry.Value)) { throw ('Missing local prerequisite: '+$entry.Key) }
}
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
  -NoProfile -ExecutionPolicy Bypass -File .\tool\staging_sos_indexes.ps1 `
  -ApprovedProject hucares-staging `
  -ReaderAdc $readerAdc -DartPath $dart
```

`CLOUDSDK_CONFIG` 完整沿用使用者已成功的 `$HOME.config\...` 表達式；Reader ADC 則是先前核對的 `User\.config\...`，兩個路徑角色不同，不可擅自互相替換。上述區塊不需要舊視窗的 Firebase flags、Writer、Token 或 manifest。固定專案/資料庫/Reader 由 CLI 參數與程式白名單決定，沒有改變任何正式後端寫入旗標。

### local_validation EXIT 255 修正

已重現原程式缺陷：PowerShell `Set-Location` 指向後端，但 `.NET [Environment]::CurrentDirectory` 仍在原生啟動目錄時，未指定 WorkingDirectory 的 ProcessStartInfo 會讓 Dart 找不到相對的 `bin/firebase_staging_queries.dart`，回傳 255。它發生在 gcloud 檢查之前，不能推斷為登入失敗。

修正為子程序明確使用後端 WorkingDirectory，並傳入 Dart 入口絕對路徑；不改變宿主原生 CWD。新增 SDK/入口/package_config 存在性檢查，以及去識別化的 Dart 診斷分類。ADC 不可讀、JSON 無效、Reader 身分不符會保留安全錯誤碼；找不到程式、套件缺失、編譯失敗與本機拒絕存取分別回報，不輸出原始 stderr 或憑證。找不到操作人員設定只提示檢查 CLOUDSDK_CONFIG，不自動登入。

本機實際 Reader ADC 已執行 `--validate-only true`：`reader_configuration_validated / networkRequests: 0`；沒有刷新 Token 或查詢 Firestore。Mock 現在也檢查原生 CWD，另以真實 Dart、合成 Reader ADC 從不同啟動目錄測試，避免只有假執行檔通過而漏掉實際啟動錯誤。

### 直接 gcloud 備案（僅建立仍缺少的核准規格）

使用者先前已列出 0 個索引。若一鍵工具未建立任何索引，可在上述設定區塊後直接使用以下三個指令。若曾部分建立，先比對 list，只執行缺少規格；不要刪除/重建既有索引。這裡不使用 `--async`，每個建立指令等待操作完成；若逾時，不再送出 create，改用 list 觀察已有索引。

```powershell
& $gcloud firestore indexes composite create --project=hucares-staging --database='(default)' --collection-group=sos_events --query-scope=collection --field-config='field-path=handling.status,order=ascending' --field-config='field-path=resident.reportedAt,order=descending' --field-config='field-path=__name__,order=descending' --quiet
if ($LASTEXITCODE -ne 0) { throw 'SOS-I1 not confirmed; inspect existing indexes before retry' }
& $gcloud firestore indexes composite create --project=hucares-staging --database='(default)' --collection-group=sos_events --query-scope=collection --field-config='field-path=resident.state,order=ascending' --field-config='field-path=resident.reportedAt,order=descending' --field-config='field-path=__name__,order=descending' --quiet
if ($LASTEXITCODE -ne 0) { throw 'SOS-I2 not confirmed; inspect existing indexes before retry' }
& $gcloud firestore indexes composite create --project=hucares-staging --database='(default)' --collection-group=sos_events --query-scope=collection --field-config='field-path=handling.status,order=ascending' --field-config='field-path=resident.state,order=ascending' --field-config='field-path=resident.reportedAt,order=descending' --field-config='field-path=__name__,order=descending' --quiet
if ($LASTEXITCODE -ne 0) { throw 'SOS-I3 not confirmed; inspect existing indexes before retry' }
& $gcloud firestore indexes composite list --project=hucares-staging --database='(default)' --format=json
# 確認三種完整規格都是 READY，再執行唯讀查詢：
& $dart --suppress-analytics run .\bin\firebase_staging_queries.dart --project hucares-staging --database '(default)' --reader-adc $readerAdc
```

工具逐一比對完整欄位、排序及 Collection scope，重用 READY/CREATING 規格；僅對缺少規格送出 `gcloud firestore indexes composite create --async`，每次明確帶 `--project=hucares-staging --database=(default)`。不部署索引檔案，不操作其他索引。最多等待 30 分鐘，每 10 秒檢查 READY；逾時保留已建立索引，下次執行重新比對後接續等待。部分建立後失敗會回報已送出的規格，不盲目重試。

三個規格皆 READY 後，以指定 Reader 執行既有唯讀查詢目錄，確認 11 項 SOS 狀態篩選，輸出 `sosFilterChecksSuccessful: 11`。空結果只能證明當次查詢可執行，**不是完整資料/索引覆蓋**。新的去識別化報告寫到 Repository 外 `%TEMP%` 唯一檔名，終端顯示 `REPORT_FILE`；完整目錄其他錯誤仍導致非零退出，不掩蓋成全部成功。

必要操作人員權限：既有 staging `datastore.indexes.list/get/create`（本輪不授予）；Reader 仍只有既有唯讀權限。此工具不需要 Writer、居民 Token、Rules 測試或 cleanup。健康回報/捐贈空集合、資料不足的下一頁與其他未驗證項目，仍需另行核准合成資料後驗收；不會由建立 SOS 索引自動變成通過。

此次工具驗證：26 項唯讀查詢回歸、18 項 Windows PowerShell 5.1/合成 ADC 測試分批通過，涵蓋既有/缺少/CREATING 索引、ALREADY_EXISTS、未登入、隱含 impersonation、權限不足、錯誤專案、NEEDS_REPAIR、建立失敗、查詢失敗、不同原生啟動目錄、255/編譯/套件錯誤分類及 ADC 拒絕。初次測試的一個 Dart 子程序回傳 exit 1；測試補上 suppress-analytics 後，於沙箱外單獨重驗通過，沒有將首輪標為全綠。工具及測試 Dart analyze 無問題，PS 語法與 git diff --check 通過。這些是本機測試，**不是雲端三個索引 READY 或 11 組查詢已通過的證明**。未重跑整套後端；下文既有完整回歸的 589 通過/1 失敗仍保留。

目標固定 `hucares-staging / (default)`。使用已核對的 `hucares-test-reader` impersonated ADC，沒有建立 Writer、沒有登入居民/管理員帳號、沒有資料/Rules/IAM/索引寫入，也沒有操作8085或UI。

這是**既有 Store/REST 查詢層＋Reader IAM**驗收，不是 HttpServer API 的管理員授權或手機端到端驗收。查詢 POST `runQuery`、`runAggregationQuery`、受限 handling `batchGet` 都是唯讀 RPC；commit、beginTransaction、rollback、PATCH、DELETE 被工具拒絕。

## 歷史：索引建立前的真實結果

最終一輪38次 Firestore RPC，41項結果（包含本機篩選及因缺資料而略過的項目）：**18項有資料成功、3項成功但無資料、9項未驗證、11項需要索引、其他錯誤0**。本輪為定位及修正錯誤分類共執行三輪，合計110次唯讀RPC；不是110次寫入，也不等於計費文件讀取數。

完整去識別化結果：`step8_19_query_acceptance_report_20261123.json`。不含UID、姓名、位置、搜尋值、Token、游標、原始上游錯誤或建立索引URL。這是驗收紀錄，**不得作為UI Mock/Seed或正式資料來源**。

| 模組/API | 實際查詢與程式證據 | 結果與範圍 |
|---|---|---|
| getSosEvents | FirestoreSosEventStore.listEvents/_page；sos_events；resident.reportedAt DESC、__name__ DESC；最多2頁 | 未篩選成功1筆；只有1事件，事件下一頁未驗證 |
| getSosEvents 篩選 | handling.status EQ、resident.state EQ，單獨與AND；仍依上述排序 | 11種組合HTTP400/FAILED_PRECONDITION，錯誤明確指出requires an index；對應下列3規格 |
| getSosEventById | getEvent；精確文件GET，既有欄位mask | 成功1筆；不輸出案件ID或內容 |
| getSosEventActions | listActions；指定案件的actions子集合；actedAt DESC、__name__ DESC | 第1頁與第2頁各1筆，成功；不是collection group查詢 |
| getFirestoreDashboard | firestoreDashboardPage / SosStatisticsStore.countEvents；6個同readTime的count aggregation | total=1、completed=1、pending=0、processing=0、active=0、unclassified=0；無GPS事件仍包含於total。此次未執行UI地圖/HTTP授權 |
| getFirebaseUsers / getAllUsers | users listDocuments；__name__ ASC；欄位name/area/registeredAt | 成功1筆；不足以驗證列表下一頁 |
| getFirebaseUserById / getUser | 精確users文件GET | 成功；沒有讀取email/phone等非必要欄位 |
| searchUsers name | FirestoreReadonlyReader.queryUsers；name EQ，__name__ ASC，snapshot cursor | 真實匹配1筆；匹配不足2筆，搜尋下一頁未驗證 |
| searchUsers area | 相同查詢形狀，area EQ | 既有合成profile缺area，未執行；不填假值或掃完整users |
| getFirebaseHealthReports / 相容健康列表 | FirestoreHealthReportReader.list；health_reports listDocuments；__name__ ASC | HTTP200、0筆；不能宣稱資料格式/詳情/分頁已完整驗收 |
| getFirebaseSosReports | health_reports來源頁的sos=true本機篩選 | 來源0筆；不是sos_events案件查詢，不需新增sos複合索引 |
| 健康狀態/關鍵字篩選 | 同一來源頁本機處理；沒有額外where或orderBy | 來源缺資料，未驗證篩選語意；不是全庫搜尋 |
| getInventory / getStationInventory / getInventoryById | FirestoreSupplyStore.list/get；supply_items listDocuments __name__ ASC | 列表、詳情各1筆；OFFICE001單中心，庫存來源inventoryQty，不是SQLite |
| 新增同名同單位查重 | FirestoreSupplyStore.findItems；name EQ AND unit EQ，limit2 | 既有品項匹配1筆成功；本次只讀查重，沒有新增或入庫 |
| getSupplyRequestDetails / getRequestsByAdmin / getSupplyRequestById | supply_requests列表 __name__ ASC；精確詳情；handling GET與受限batchGet join | 列表、詳情、管理端handling各成功1筆；批次join成功 |
| 需求status/handlingStatus/itemId篩選 | FirestoreSupplyService.read先取得來源頁，再本機篩選及handling join | 不是全庫篩選；不可據此新增虛構複合索引或顯示全庫總數 |
| getSupplyPledges / getSupplyPledgeById | supply_pledges（不是pledges）；__name__ ASC；qty欄位 | 列表HTTP200、0筆；詳情與下一頁沒有測試資料，未驗證 |
| getInventoryMovements / getSupplyRequestActions | supply_operations來源頁 __name__ ASC，再依type/itemId/requestId本機篩選 | 原始第1頁與第2頁各2筆、詳情成功；不代表所有篩選或完整歷史皆已驗證 |

原始健康SOS與獨立sos_events不可合併計數。此staging事件來自已核准的合成驗收資料，不能宣稱來自居民手機。頁面篩選可能出現空頁仍有nextPageToken，UI應保留游標繼續載入。

## 三個索引規格（目前已 READY，保留說明，不再重建）

僅限 **hucares-staging → Firestore → (default) → Indexes → Composite → Create index**。Collection ID均為 `sos_events`、Query scope為 **Collection**，不是Collection group。

| 索引 | 欄位順序與方向 |
|---|---|
| SOS-I1 | handling.status ASCENDING → resident.reportedAt DESCENDING → __name__ DESCENDING |
| SOS-I2 | resident.state ASCENDING → resident.reportedAt DESCENDING → __name__ DESCENDING |
| SOS-I3 | handling.status ASCENDING → resident.state ASCENDING → resident.reportedAt DESCENDING → __name__ DESCENDING |

先檢查同規格是否已存在或Building；已存在則不要重複建立，等待Ready/Enabled。若不存在，由操作者另外核准後手動建立上表的應用欄位；__name__通常會依最後排序欄位自動追加DESC。不改查詢排序來迴避索引、不改成無界限掃描。範例JSON僅供審查：`examples/staging_sos_required_indexes.json.example`，沒有加入部署設定，也未執行deploy。

官方依據：[索引方向與__name__](https://firebase.google.com/docs/firestore/query-data/index-overview)、[建立索引](https://firebase.google.com/docs/firestore/query-data/indexing)。

目前證據是索引**不可用**；沒有讀取管理面index清單，不能區分尚未建立、Building或已失敗。即使建立後空結果查詢成功，也只能證明該查詢可執行；pending/processing/withdrawn、area、健康回報與捐贈等匹配資料仍不足，需另行核准合成資料後補驗。本輪不建立資料。

## 本機修正與測試

新增獨立 `bin/firebase_staging_queries.dart` 與 `lib/services/firebase/staging_queries.dart`，固定staging、僅Reader、140次請求上限、列表最多5筆、結構化查詢最多4筆、handling batchGet最多5筆；每種分頁最多追一次，不做無界限全庫掃描。對SDK轉成StreamedRequest的JSON先做有界限檢查。輸出只含查詢形狀、數字與分類，缺索引/錯誤時exit2，不冒充整體通過。

真實雲端的streaming錯誤可能是 `[{"error":...}]`，原SOS/使用者/物資讀取只完整處理物件形狀，導致缺索引被掩蓋成通用503。已補上這三個唯讀查詢路徑的陣列錯誤辨識，保留成功與寫入流程。沒有修改SQLite Schema、登入、UI或業務狀態。

上表HTTP400是Firestore上游結果，不是管理端API回傳契約。API仍依既有格式回傳503與 `SOS_QUERY_INDEX_REQUIRED`、`FIRESTORE_QUERY_INDEX_REQUIRED` 或 `SUPPLY_INDEX_REQUIRED`；UI應顯示索引尚不可用，不顯示成沒有SOS或使用者輸入錯誤。第一輪完整回歸發現GET HTTP200畸形回應的錯誤碼被影響，已將新分類限定於POST查詢，保留既有 `INVALID_FIRESTORE_RESPONSE` 契約；修正後72項相關回歸通過。

本機相關測試54項通過，包含物件/陣列缺索引、空集合不宣稱覆蓋、權限拒絕、正式專案拒絕、未知集合/讀寫RPC防護、SDK串流請求及受限handling批次讀取。完整回歸與analyze結果見本文件最後的最終紀錄。

本次九個檔案：`bin/firebase_staging_queries.dart`、`lib/services/firebase/staging_queries.dart`、`test/staging_queries_test.dart`、`lib/services/sos/firestore_sos_event_store.dart`、`lib/services/firebase/firestore_readonly_reader.dart`、`lib/services/supply_firestore/firestore_supply_store.dart`、本文件、索引範例JSON、去識別化真實驗收JSON。沒有覆蓋其他階段的未提交修改。

## 安全重跑（僅唯讀）

```powershell
dart run bin/firebase_staging_queries.dart `
  --project hucares-staging `
  --database '(default)' `
  --reader-adc $env:STAGING_READER_ADC
```

不需要管理員/居民Token、Auth API Key或Writer ADC；這不是HTTP API登入驗收。只使用已核准Reader ADC。不要設定Writer開關，不修改FIREBASE_READ_ONLY，不執行writer-test/rules-test/cleanup。退出碼2表示報告內有需要索引或錯誤，不能把它改成0忽略。此工具不讀寫舊manifest/preflight。

## UI整合交付API清單

全部沿用POST + type，Firebase模式需有效Firebase ID Token及admin_roles對應權限；本輪沒有實測HTTP授權或修改角色文件。

| 畫面/操作 | API | UI重點 |
|---|---|---|
| SOS案件 | getSosEvents、getSosEventById、getSosEventActions | 使用sosEventId，不使用健康回報UID代替案件ID；傳pageToken並保留相同篩選 |
| SOS開始/完成 | startSosEventProcessing、completeSosEventProcessing | expectedVersion、clientRequestId；成功重查詳情；缺索引顯示錯誤，不能清空成0 |
| 指揮中心 | getFirestoreDashboard | countsScope/counts、pageCounts、markersScope分開；地圖僅有效GPS，沒有座標仍計入total |
| 使用者 | getFirebaseUsers、getFirebaseUserById；Firebase模式相容getAllUsers/getUser/searchUsers | name/area精確搜尋、大小寫敏感；不是模糊比對；UID不能傳SQLite寫入 |
| 健康回報 | getFirebaseHealthReports、getFirebaseHealthReportById；既有相容健康API | latest_per_uid；缺資料顯示空狀態，讀取失敗保留過期提示 |
| 物資/庫存 | getInventory、getStationInventory、getInventoryById、getInventoryMovements | OFFICE001；保留後端DTO欄位，勿用UI覆蓋總庫存 |
| 入庫/出庫 | addInventory、updateStock、issueInventory | qty是此次數量；clientRequestId重試沿用；出庫與案件完成分開 |
| 物資申請 | getSupplyRequestDetails/getRequestsByAdmin、getSupplyRequestById、getSupplyRequestActions | handling與居民status分開；來源頁篩選不是全庫統計 |
| A模式 | startSupplyRequestProcessing、completeSupplyRequestProcessing | expectedVersion/clientRequestId；兩者都不扣庫存、不改fulfilled；成功重查詳情 |
| 捐贈 | getSupplyPledges、getSupplyPledgeById | supply_pledges.qty；delivered不是中心收貨；收貨入庫契約尚未核准，不接假成功 |

所需讀取權限依畫面為 `sos.read`、`dashboard.read`、`users.read`、`health.read`、`supply.read`；處理/庫存操作另需 `sos.write`、`supply.requests.write`、`inventory.write`。前述Writer最小角色若只有5項權限，不代表可用所有讀取頁面；須另外核對，不由本工具擴大權限。

目前工作樹Dashboard仍用FirebaseReportsClient讀health_reports的SOS旗標，應由UI組改接案件Dashboard API；健康頁可保留既有Reader。舊UI仍有allocate/dispatch、義工呼叫鏈，Firebase模式維持409安全拒絕，應在交付時停用，不直接刪除歷史API。UI盤點依目前工作樹與本機已取得origin/integration/ui-polish-merge，不代表組員尚未Push的內容。

## 後續核准事項

三個索引與11組查詢已完成，不需再建立。下一步只待集中核准STEP 8.20的最小合成資料，補驗有資料列表/詳情、area與多頁。沒有提出正式專案切換或部署，不把Reader查詢通過等同手機端到端或正式UI整合完成。

## 前輪本機驗證紀錄（本輪結果見 STEP 8.20）

- 72項查詢/REST/Readonly Probe/Dashboard相關回歸通過；其中新增查詢工具測試26項，包含錯誤物件及串流陣列兩種形狀。
- 完整後端回歸使用 `dart test --concurrency 1 --reporter expanded`，僅Mock、合成SQLite及loopback Emulator：**589項通過、1項失敗、0略過**。失敗為既有 `firebase_auth_live_emulator_test.dart` 的並行SOS/物資交易用例，錯誤 `SOS_RETRY_REQUIRED`（三次重試耗盡）；此風險先前已出現，本輪不修改交易重試/寫入策略，也未重跑到成功冒充通過。
- 第一次完整回歸發現Readonly Probe錯誤碼回歸，已修正且該用例在最終回歸通過。最終剩餘失敗與缺索引分類不同，不能宣稱全後端全綠或正式雲端並行穩定性完成。
- `dart analyze` 無error/warning，只有既有 `healthReport.dart` 檔名info；六個本次Dart檔案格式檢查及 `git diff --check` 通過，九個本輪檔案無尾端空白。
- 真實最終Reader查詢結果以隨附JSON為準：38次唯讀RPC、0寫入、0索引部署；沒有修改manifest/preflight、正式資料、Rules/IAM、UI或8085，沒有Commit/Push/Merge。
