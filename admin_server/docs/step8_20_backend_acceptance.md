# STEP 8.20：後端收尾與交付判定

## 最終結案：STEP 8 COMPLETE

已讀取使用者指定的 `C:/Users/User/AppData/Local/Temp/hucares-stage820-1ab0491f/create_receipt.json` 與 `remaining_queries.json`，不是重跑雲端測試：

- 收據 `state=created_and_verified`，project/database為hucares-staging/(default)，14個路徑與原提案逐一相符，proposalHash=`08711186b4bbf702c18db50eb3a0e9098c09291253a9eb63d94ac80865679298`，cleanupApproved=false。
- 剩餘查詢 `status=queries_checked`、source=live_firestore、scope=remaining；28項success_with_data、無資料成功0、not_verified=0、index_required=0、error=0；28次唯讀RPC、0寫入。
- 逐一核對必要的健康列表/詳情/SOS旗標/下一頁、使用者area/name精確搜尋與下一頁、SOS下一頁、物資/申請/捐贈列表與下一頁/詳情，全部有資料成功。
- [保存的去識別化最終證據](step8_20_final_cloud_acceptance.json)；原始收據與報告留在Temp，不覆寫、刪除或cleanup。原14份提案也保留原貌，未修改既有庫存或建立Auth帳號。

**STEP 8依此次約定範圍結案，直接進入STEP 9，不新增後端驗收階段。** 下文「待核准/未執行/缺樣本」是原過程紀錄，已由本節結果取代。正式上線限制、手機端到端、staging HTTP部署、live物資寫入鎖與通知/地址整合的限制仍保留，不因28項查詢通過而自動開放。fullIndexCoverageClaimed仍為false，兩頁查詢成功不等於掃完所有頁或居民App端到端已完成。

本輪只讀本機報告/Git/UI與本機非敏感服務根端點，更新文件；沒有新增、修改或刪除雲端資料、沒有再跑Writer/IAM/Rules/索引、未啟停服務或操作8085。

## 已取得的雲端證據

已讀最新索引報告，見 [STEP 8.19](staging_query_acceptance.md)：3 READY、SOS 11/11、21 有資料成功、11 無資料成功、9 未驗證、缺索引0、錯誤0。原始與去識別化報告分開保留。本輪未重跑 Writer、IAM denial、Rules、索引建立或任何雲端查詢/寫入。

## 尚缺查詢的優先順序

| 項目 | 目前證據 | 切換前必要驗證 | 可延後的邊界情境 |
|---|---|---|---|
| 健康 health.list/detail | 空列表200，detail缺樣本 | 至少1有效 DTO、詳細資料、sos=true 原始頁篩選、缺GPS保持null | 歷史無時區/破損欄位可先以既有 Mock 覆蓋，不寫雲端壞資料 |
| users.exact.area | 缺area樣本，未執行 | 精確area匹配與權限遮罩；不是 contains | 多語系排序/巨量資料先不擴充 |
| users.next_page/exact.name.next_page | 第一頁有資料但不足翻頁 | 至少兩頁、ID無混用、固定篩選/游標、不得漏/重複 | 15分鐘過期/重啟/游標竄改已本機測，真雲端重測可延後 |
| health.next_page | 缺樣本 | 空篩選頁仍跟隨nextPageToken，不將空頁判斷為全庫空 | 最大100筆/高併發查詢成本另做部署容量驗收 |
| supply_items/requests.next_page | 只有既有少量樣本 | 現有查詢每頁2，至少3文件，詳情與來源頁篩選一致 | 大量取消/缺資料的多種交錯先以本機覆蓋 |
| supply_pledges.list/next_page | 集合空，detail根本未執行 | 至少1筆/詳情，qty不是quantity，delivered不得入庫；至少兩頁 | 各種歷史破損狀態只需先由 DTO/Mock 保守顯示 |
| sos.next_page | 只有1事件；篩選11組均可執行 | 再1事件、穩定時間排序/下一頁 | 不必為每種篩選組合都製造事件；索引成功不宣稱所有狀態有資料 |

原報告9個 not_verified 不涵蓋所有因空集合未進入的 detail/搜尋續頁；不能只把9變0就宣稱端到端完成。健康與捐贈必須有資料，空集合200不是完整覆蓋。

## 一次核准的合成資料提案（尚未執行）

**最新授權：使用者已核准全部14份，僅hucares-staging/(default)。** 本工具環境未保留Writer ADC路徑；尚未發出雲端新增或查詢，不能宣稱文件不存在或補驗通過。已備妥固定提案內容、Reader全數不存在檢查、單一14筆exists=false commit及Reader讀回驗證入口；完整新視窗指令與待執行狀態見 [已核准執行說明](step8_20_approved_run.md)。原提案不改動、不自動擴權既有manifest；不cleanup。

本次僅補上執行已核准提案的窄入口 `bin/firebase_staging_seed820.dart`，與既有唯讀工具的 `--scope remaining`；沒有新增業務API、登入方式或大型驗收系統。內容hash固定原14份JSON；Writer ADC必須是既有 hucares-test-writer 身分，Reader ADC不會被拆開冒用Writer。新增/異動的本機測試36項通過（含原26項查詢回歸、新增remaining範圍驗證與9項建立安全測試）；相關analyze無問題，PS5.1指令語法與git diff --check通過。未重跑完整後端或已通過的雲端測試。初次Mock回應未標UTF-8導致2例失敗，已修正Mock Content-Type並全部重驗；沒有宣稱首次測試通過。

完整精確 REST fields（含 stringValue/integerValue/timestampValue/nullValue）在 [14份文件提案](examples/step8_20_staging_data_proposal.json)。`approved:false`，這不是可自動執行的 Seed，也不在啟動流程載入。

固定 `hucares-staging / (default)`，只允許以下14個**新文件 create-only、exists=false**；若任何已存在就停止，不能覆寫。沒有增刪既有文件、Auth帳號、admin_roles、庫存異動紀錄或處理歷史。前綴 stg820-；現有manifest不擴權、不覆寫，核准後才可為這14份精確路徑建立新提案清單與執行記錄。

| 文件路徑 | 數量／關鍵欄位與型別 |
|---|---|
| users/stg820-user-a、users/stg820-user-b、users/stg820-user-c | 3；id:string=文件ID；name:string=Stage820 Synthetic User；area:string=STAGING-ONLY；registeredAt:Timestamp。故意同名、同area以測精確搜尋續頁；不是建立Firebase Auth帳號，也不是正式居民UID |
| health_reports/stg820-user-a、...-b、...-c | 3；id:string=不同合成UUID、reporterId:string=對應文件ID、name/description:string合成標示；status=未宣告/輕傷/安全；sos= true/false/false；lat/lng:null；reportTime a/b為明確UTC字串、c為Timestamp |
| supply_items/stg820-item-a、supply_items/stg820-item-b | 2；name/unit/category:string；inventoryQty:int=0；totalRequestedQty:int=2/3；totalPledgedQty:int=6/0。沒有收貨/實體出庫，不增加可用庫存 |
| supply_requests/stg820-request-a、...-b | 2；userId/itemId/itemName/userName/unit:string；quantity:int=2/3（不是qty）；status:string=pending；createdAt:Timestamp、updatedAt:null；不建立handling，不操作A模式 |
| supply_pledges/stg820-pledge-a、...-b、...-c | 3；userId/itemId/itemName/userName/unit:string；qty:int=1/2/3；status:string=pledged/delivered/cancelled；pledgedAt:Timestamp、updatedAt:null。三者均不表示中心收貨，庫存仍0 |
| sos_events/stg820-sos-a | 1；schemaVersion:int=1、sosEventId/reporterUid/name:string；resident.state=active、reportedAt:Timestamp、所有GPS/精度/定位時間:null；handling.status=pending、version:int=0、未發生處理時間null；沒有actions |

所有固定測試時間為 2026-11-23T00:00:00Z，沒有真實居民位置或醫療個資；health UUID 和 SOS case ID 刻意不同，不合併案件。新增profile只是查詢用合成文件，不能假裝有居民手機登入。

14份是為一次補齊目前查詢器的 pageSize=2 與最少有資料範例；若只做必要列表/詳情，3份（user/health/pledge）即可，但仍無法完成分頁，故本次集中提出14份、不分次申請。新增後用唯一Reader驗收，核對跨頁唯一性；若目前不核准，UI仍可先接既有API與Mock，清楚標示待雲端補驗。

## 並行交易診斷與修正範圍

舊錯誤 SOS_RETRY_REQUIRED 代表 transaction 在3次attempt內持續409，並不是測試被略過。原始歷史RPC序列未保存，無法證明每一次衝突的來源；本輪未修改前，真 Auth/Firestore 的原用例曾正常通過，說明它是偶發而非必現。

已用確定性 Mock 找到並修正：

1. beginTransaction 本身在重試時 ABORTED、新token尚未產生時，`retryToken=token` 會變null，丟失已知aborted交易優先權。SOS與Supply均改保留前一次retryToken，測試斷言 `[null,tx-1,tx-1]`，不是只看最後成功。
2. SOS只辨識409物件，未辨識batchGet串流內ABORTED。現在解析標準錯誤與串流錯誤，ABORTED進入相同衝突流程，不把上游錯誤當正常文件。
3. 原SOS僅3次、線性短退避；改為最多5次、有界指數退避100/200/400/800ms加0–79ms jitter，與物資的5次上限對齊。四次暫時衝突可恢復；第五次仍衝突就明確409 SOS_RETRY_REQUIRED，不無限重試、不吞錯。

每次重跑callback會重新驗證角色、讀事件與操作ID，再檢查版本。一般業務409、權限錯誤、逾時/COMMIT_UNCONFIRMED不自動當成ABORTED重試。原子commit、updateTime/exists precondition、操作ID/版本斷言未放寬。修改回應分類與重試流程不等於已重驗真實雲端競爭；該項留待核准測試資料/HTTP寫入入口之後。

## HTTP與最終需求

新增HTTP測試涵蓋users/health/SOS/Dashboard分權、401/403/503、過期token、無效JSON不回顯輸入、SOS兩階段/歷史/冪等/版本衝突與404。物資HTTP驗證A模式歷史、與庫存分權、處理不扣庫存、issue只扣一次、居民status與累計不被處理操作改動，舊allocate/dispatch/adminDispatch/adminComplete繼續409。

單一中心為OFFICE001，Firebase有效庫存為supply_items.inventoryQty。沒有新開發義工、跨中心調度、配送追蹤。SQLite相容模式及歷史表不刪除；Firebase模式不得fallback。通知與逆地理編碼在Firebase管理模式仍有明確阻擋，不宣稱全部功能正式可用。

完整交付契約：[API索引](backend_ui_api_contract.md)；下一步：[STEP 9 UI計畫](step9_ui_integration.md)。

## 正式切換仍有的阻礙

- 物資bootstrap仍拒絕live寫入（SUPPLY_LIVE_WRITES_NOT_APPROVED）；獨立staging Writer Store通過不代表正式HttpServer可安全開所有寫入。需要後續核准接入獨立writer與目標專案範圍，不能本輪默默解除。
- 正式入口仍保留既有SQLite管理資料/Schema驗證，不因業務Firebase模式自動消除admin.db初始化依賴。必須另行審查Seed、Schema/zoneId及部署啟動流程。
- 居民是否實際建立穩定sos_events、再次求救新ID、手機顯示管理進度仍需居民組配合，不能把health_reports旗標當成案件同步完成。
- 管理中心需求發布目標、捐贈中心收貨冪等契約未決；既有接口仍409，不把totalRequestedQty當目標、delivered當入庫。
- 通知/逆地理編碼Firebase管理模式尚未整合、UI尚未改接，不新增平行系統。完整部署還需TLS、Token刷新、權限與居民Rules合併等驗收，不能以本機Emulator開放規則取代正式Rules。

結論：可以進入**受控的STEP 9 UI開發及Emulator/測試環境驗收**；不是正式部署/移轉所有資料的完成宣告。待批准合成資料、完成HTTP staging權限與手機端到端後再決定正式切換。

## 本輪測試結果

- `dart test --concurrency 1 --reporter expanded`：**616項通過、0失敗、0略過**，8分52秒；真本機Auth 9098/Firestore 9099、Mock與合成SQLite。原先SOS/Auth/物資並行用例在完整回歸中通過，不再出現SOS_RETRY_REQUIRED。
- 回歸開始後新增的合成資料DTO契約測試另行通過1項；合計617個不同測試通過。加強後的Supply REST套件另重驗10項通過（不重複累計），包括begin再次ABORTED仍保留優先權。
- 新增4個SOS確定性測試、4個HTTP測試，沒有跳過原競爭測試或移除原子性斷言。過載持續五次衝突時仍應回409，而不是宣稱永不衝突。
- `dart analyze`：無error/warning；只有既有 `lib/core/models/healthReport.dart` 的 file_names info。8個相關Dart檔案格式驗證通過，`git diff --check`通過。
- 完整回歸有舊志工/調度測試，是保留SQLite歷史相容性，不表示在新Firebase流程重新開放。發現既有DEMO測試會印出合成Session，已改只印HTTP狀態/成功與否，不改測試帳號或業務邏輯。
- 未執行雲端Reader/Writer/IAM/Rules/索引重測，未呼叫cleanup；Emulator測試原有回收只限其各自擁有的本機合成資料。未修改正式SQLite、Firebase、居民端、UI、8085、IAM、Rules或索引，未Commit/Push/Merge。

## 本輪實際修改清單（既有未提交成果全部保留）

程式：bin/admin_server.dart（JSON envelope/錯誤碼）；lib/services/sos/firestore_sos_event_store.dart（衝突分類/有界重試/優先權）；lib/services/supply_firestore/firestore_supply_store.dart（begin ABORTED優先權）。

測試：test/sos_firestore_store_test.dart、test/firebase_business_http_test.dart、test/firestore_supply_http_test.dart、test/firestore_supply_rest_test.dart、test/demo_acceptance_test.dart（僅遮罩日誌）、新增test/step8_20_handoff_contract_test.dart。

文件：更新staging_query_acceptance.md；新增step8_19_indexes_ready_20261123.json、step8_20_backend_acceptance.md、backend_ui_api_contract.md、step9_ui_integration.md、examples/step8_20_staging_data_proposal.json。
