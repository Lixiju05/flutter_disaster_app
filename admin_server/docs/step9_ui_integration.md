# STEP 9：UI一次性交付與整合順序

STEP 8已結案。依使用者最新指定，本輪已fetch並確認 origin/integration/ui-polish-merge 為 `9dc536a37b418a158c1b865eb0597742981fd504`，作為組員UI基準；沒有Pull/Merge/Checkout。六個worktree與完整未提交路徑清單見 [盤點快照](step9_worktree_inventory.md)，實際UI/API差異、完整修改清單與安全整合方式見 [本輪STEP 9盤點](step9_ui_baseline_review.md)。本次只更新文件，尚未修改Flutter、不動拍攝工作樹/8085。

已確認氣象資訊是dashboard_page.dart內的獨立 `_DisasterInfoPage` 導覽頁，不需要新建weather_page.dart。指揮中心主區是地圖/SOS與既有頂部統計/吉祥物；不可拿舊工作樹的氣象卡/待辦版型覆蓋。先前以舊UI推估的清單，下列仍可作為資料串接順序，但實際設計必須以9dc536a為準。

## 修改清單

| 順序 | 檔案/現有位置 | 必要調整與驗收 |
|---|---|---|
| 1 登入與共用Client | lib/core/api_config.dart；lib/admin_APP/services/api_services.dart；lib/core/repositories/auth_repository.dart；lib/admin_APP/viewModels/auth_viewmodel.dart；screens/login_page.dart；core/models/login_response.dart | 環境API_BASE_URL；Firebase模式ID Token/UID/permissions，所有受保護API附Bearer；401刷新或登入、403提示、503不fallback。SQLite模式獨立，禁止把email或int當UID |
| 2 DTO與Repository | lib/core/repositories/admin_repository.dart；既有Firebase reports repository/client（整合工作樹已有）；core/models/firebase_user.dart、獨立FirestoreHealthReport/SosEvent/Action/Handling DTO | 不把Firestore JSON塞進舊EmergencyRequest/HealthReport SQLite model。data.users/data.reports/data.events與物資data陣列各自解析；nullable與來源保留。新增方法而非重複服務/硬編碼假資料 |
| 3 使用者 | screens/citizen_page.dart；viewModels/citizen_viewModel.dart；Repository | list/detail/精確name/area搜尋；分頁、空資料、錯誤；聯絡欄位受權限；不顯示未核准醫療/緊急聯絡人。原本本機編輯按鈕不能宣稱修改居民Auth帳號 |
| 4 健康 | screens/health_report_page.dart；viewModels/healthReport_viewModel.dart；repositories/healthReport_repository.dart；core/repositories/health_repository.dart | health_reports最新狀態，來源頁篩選；空頁但有Token仍可續頁；缺GPS/未知狀態保守顯示。不修改taskStatus、不把健康sos旗標當案件歷史 |
| 5 SOS | screens/emergency_page.dart；viewModels/emergency_viewModel.dart；admin_repository.dart | 改用sos_events五支；以sosEventId開詳情/歷史，pending→processing→completed；expectedVersion與每次操作固定clientRequestId；成功/replay重讀詳情與歷史，不只改UI。health_reports舊SOS僅另列唯讀來源，不混ID |
| 6 Dashboard | screens/dashboard_page.dart及其資料層 | getFirestoreDashboard；全庫counts與pageCounts分開，markersScope=page；無GPS仍計數/清單；無效/預設座標不標；失敗保留上次資料並提示過期，不能歸零或退回Seed |
| 7 物資 | screens/supply_page.dart；viewModels/supply_viewModel.dart；core/models/supply.dart/supply_request.dart；admin_repository.dart | 庫存inventoryQty/可用量、累加入庫；開始/完成僅handling；出庫獨立按鈕issueInventory。居民status與handling分欄。查歷史、版本409重讀；庫存成功後重查。移除批次預留/線上配送語意，不能把fulfilled自動對應completed |
| 8 捐贈 | 以既有物資畫面結構容納，先不新增大型模組 | getSupplyPledges/detail，qty與pledged/delivered/cancelled原樣；明示中心尚未驗收，不因delivered加庫存。已核准一次確認收貨：輸入實收 receivedQty，帶 expectedVersion/clientRequestId，原子入庫並重查；居民狀態不改。見 supply_pledge_receipt_api.md |
| 9 停用舊功能 | screens/allocation_page.dart；viewModels/allocation_viewmodel.dart；admin_repository.allocate/dispatch/getAllocations/getDispatches；導覽中相關入口 | 停用跨中心調度、義工/任務分配、配送追蹤，不刪除歷史/SQLite API。adminDispatchSupplyRequest/adminCompleteSupplyRequest不改名偷接A模式；替代為兩支Processing API及獨立issueInventory |
| 10 既有未整合功能 | screens/notification_page.dart、services/reverse_geocoding_client.dart | Firebase管理模式409時明示尚未整合/停用，不能假成功、不開正式寫入。通知只保留原需求，另行核對writer隔離，不新增通知系統 |

## 狀態與刷新

SOS按鈕依handling.status決定，不依健康顏色；pending且resident.state=withdrawn不得開始；processing可依後端政策結案。物資新處理限居民pending，cancelled/fulfilled/管理completed拒絕新處理。按鈕提交期間停用；結果不明保留原操作ID，不能換ID再出庫。

只在頁面前景維持既有30秒輪詢，避免重疊查詢；手動刷新清游標查首頁。按鈕成功後即時重讀，輪詢不取代確認回應。未收到回應不能先顯示完成；完整案件ID在詳情可查看，標題長字串需Flexible/換行，保留組員設計。

## 驗收順序

1. 合成帳號/Emulator登入，居民與缺權限管理員403、過期401、無網路不假成功；不使用8085或正式資料。
2. 新Repository/DTO單元測試，再以已取得API Mock JSON做Widget測試（含空頁、下一頁、nullable GPS、長ID、錯誤）。
3. 使用者、健康、物資列表先接；staging未補合成資料時明確標示沒有樣本，而不是UI故障或已完成驗收。
4. SOS詳情/操作歷史與Dashboard同源；無座標案件不消失；狀態與版本重新登入後仍保留。
5. A模式開始/完成庫存不變；實際獨立出庫一次才減少、重送不再扣；居民狀態保持原值。
6. 斷線/恢復、游標失效、兩管理員競爭、權限撤銷；目前Emulator已覆蓋但UI需實際操作。
7. staging HTTP入口寫入授權與資料另行核准；最後由居民組真機新增SOS、補GPS、撤回、再求救及處理進度顯示，才算跨端驗收。

API完整索引/JSON/錯誤：[backend_ui_api_contract.md](backend_ui_api_contract.md)。雲端待核准資料與部署阻礙：[STEP 8.20](step8_20_backend_acceptance.md)。
