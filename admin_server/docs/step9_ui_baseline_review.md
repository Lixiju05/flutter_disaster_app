# STEP 9：最新UI基準與整合前唯讀盤點

## 結論與範圍

STEP 8結案：指定收據14份created_and_verified、剩餘28項查詢全部有資料成功、0未驗證/索引錯誤/其他錯誤。這不是手機端到端或正式部署完成。現在直接進STEP 9 UI串接；本輪只讀取與更新文件，等待確認本整合方案後才一次實際修改UI，不開新的後端驗收階段。

已fetch來源 `https://github.com/Lixiju05/flutter_disaster_app.git` 的 integration/ui-polish-merge，確認完整hash `9dc536a37b418a158c1b865eb0597742981fd504`。未fetch/main或宣稱main最新，沒有Pull、Merge、Reset、Commit、Push。Git目前沒有未解衝突；以下是**內容契約衝突**，不是正在進行的merge衝突。

## UI來源與本機差異

- UI權威：使用者指定9dc536a。它有獨立災害資訊導覽、通知頁、地圖內容區放大、SOS摘要、浮動吉祥物、新版表格/搜尋等設計。
- 後端權威：hucares-firestore-reports-20261117，分支integration/firestore-health-sos-readonly-20261117，HEAD仍6f4f4ae，完整新後端在大量未提交成果中，不能用Git HEAD內容替代。
- 主工作區main/55681c5是較舊UI，lib沒有未提交修改；其正式DB本機修改、備份、SQLite Browser專案及三個未知檔案只列狀態，不讀內容、不搬入整合。
- 拍攝worktree與UI相同9dc536a基底，但emergency_page.dart、長標題Widget測試與generated檔案有未提交差異；拍攝版本凍結，不能當作純淨組員分支，也不直接移植其dirty檔案。
- 本地Firestore worktree的UI含健康/SOS唯讀、Dashboard輪詢等已驗收功能，但版型落後於9dc。對比9dc→目前HEAD，notification_page.dart、offline_demo_data.dart等在目前HEAD不存在，不能從目前UI整包覆蓋組員UI。
- 本機另有舊通知安全worktree未提交內容、乾淨的通知整合分支，以及獨立通知寫入驗收worktree；全部保留、不重複混入此次UI。

完整六個worktree、各分支/HEAD與全部未提交路徑見 [step9_worktree_inventory.md](step9_worktree_inventory.md)。快照在本次新文件加入之前，不把新文件數當作原本未提交內容。

## 實際畫面與API衝突

| 範圍 | 9dc536a的實際程式證據 | STEP 9必要修改，保留的設計 |
|---|---|---|
| 指揮中心/氣象 | dashboard_page.dart `_currentPage()` case1為 `_DisasterInfoPage`、case2緊急事件、case3災民、case4物資、case5健康、case6用戶、case7通知；`_buildDashboard`只有主地圖、頂部統計、吉祥物，沒有舊氣象卡 | 保留導覽索引、放大地圖、SOS摘要及樣式。不要新增重複氣象頁。頂部仍有用戶/物資卡，不是字面上只有SOS：沒有全庫數據就標示已載入，不能用來源分頁數假裝全庫數量 |
| Dashboard資料 | `_buildStatsRow`仍用Citizen/Supply/Emergency ViewModel列表，非resolved即算SOS；`_buildSystemStatus`關聯WeatherViewModel | SOS統計改getFirestoreDashboard，completed取代舊resolved語意；countsScope/markersScope分開。健康sos不混成sos_events。氣象供應商斷線不等於管理端後端離線，改獨立getServiceStatus。無座標仍計數/列表，只有marker要求GPS |
| 登入 | login_page.dart `_handleLogin`直接POST login；成功同時寫AdminApiSession及prefs.adminToken；catch自動進離線示範 | 保留登入視覺與Email/密碼表單，沿用後端已支援的Firebase登入，不必為第一輪加Firebase Flutter SDK。ID Token/UID/permissions存同一Session；401重新登入，503/斷線不得自動放行或假成功 |
| 共用資料層 | AdminRepository多數請求無Bearer；AuthRepository/LoginResponse仍期望adminId，與新adminUid/username不完全一致 | 統一API client/Session；保留原回傳欄位相容，明確authSource；headers不能分散漏傳，登出清兩處舊Token與VM快取，舊回應不得跨Session發布 |
| SOS | emergency_page.dart與EmergencyViewModel仍使用EmergencyRequest/SQLite emergencyId、markProcessing/markHandled、resolved及offline fallback | 改獨立SosEvent/Action DTO與5支API；expectedVersion/clientRequestId、歷史與重新查詳情。保留表格/篩選/詳情樣式，未知GPS不經舊model變0.0。長ID標題需Flexible/換行，360px再測，不修改拍攝版 |
| 健康 | health_report_page.dart仍getAllReports加getAllUsers補欄位，含血型等敏感資訊 | 改FirestoreHealthReportReader契約，按uid精確查詳情；不合併SQLite身份，不補未授權醫療資料。健康status/sos與案件handling分開；status/keyword為來源頁篩選 |
| 使用者/災民 | user_management_page.dart getAllUsers+本機contains搜尋+sublist分頁、失敗載入demoUserMaps；citizen_page.dart與舊VM另查SQLite關聯 | 改getFirebaseUsers/detail/searchFirebaseUsers與上游Token；name/area精確搜尋、不保留假全庫contains搜尋或未授權電話搜尋。原表格/搜尋欄位置/詳情分頁控制保留，顯示查詢範圍；area不是目前GPS |
| 物資 | supply_page.dart getInventory/getSupplyRequestDetails、部分一般_post無Bearer、batchReserve/batchDispatch/batchComplete與審核流程；失敗本機demo變更；SupplyItem.itemId為int | 使用獨立Firestore字串ID/nullable數量DTO，累加入庫、獨立issueInventory、兩支A模式handling與歷史。移除舊批次預留/出庫/配送完成的操作連結；保留版型及已有選取視覺，不自行新增新批次後端。處理按鈕不扣庫存，居民status不被改fulfilled |
| 捐贈 | 9dc物資畫面尚無已完成中心收貨入庫的真實契約 | 在既有物資布局中呈現getSupplyPledges/detail；qty、原status及未驗收提示；delivered不得當已入庫，不虛構可用收貨按鈕 |
| 通知 | notification_page.dart已呼叫getNotificationRecipients/sendNotification/getSentNotifications、讀prefs.adminToken、保留clientRequestId並顯示published | 不重寫或替換此頁。共用Session/API錯誤，已發布不等於已送達/已讀。Firebase管理模式目前後端仍409 API_NOT_MIGRATED，保留頁面與明確未整合提示，不開正式通知、不新增通知系統 |
| DEMO/取消功能 | core/offline_demo_data.dart、offline_demo_badge.dart；allocation_page.dart/dispatch_page.dart、舊Repository/VM仍存在 | 不因網路失敗自動使用假資料/本機假寫入。既有純設計預覽資料可保留檔案但不得成正式來源。義工/跨中心調度/配送追蹤入口停用，不刪歷史SQLite表/API，不把舊調度呼叫改名當A模式 |

## 一次實作所需檔案清單

這是計畫，尚未修改。優先沿用既有元件，以下新增DTO/Client位置為建議，確認後可在現有架構中合併，不能重複造兩套Repository。

| 類別 | 修改/保留/條件式調整的精確路徑 |
|---|---|
| 入口/環境 | lib/main.dart（Provider與生命週期）；lib/core/api_config.dart（已有API_BASE_URL，保留）；pubspec.yaml與pubspec.lock僅在確實需要依賴/資源時合併，不整份替換 |
| Session/通用API | lib/admin_APP/screens/login_page.dart；lib/core/repositories/auth_repository.dart；lib/core/models/login_response.dart；lib/admin_APP/viewModels/auth_viewmodel.dart；lib/admin_APP/services/api_services.dart；沿用AdminApiSession相容入口，必要時小型共用admin_api_client.dart/admin_session.dart |
| 共用Repository | lib/core/repositories/admin_repository.dart；保留SQLite方法，Firebase方法回傳獨立DTO，不把int itemId改成猜測UID |
| 用戶/災民 | lib/admin_APP/screens/user_management_page.dart、citizen_page.dart；lib/admin_APP/viewModels/citizen_viewModel.dart；獨立FirebaseUser DTO（既有core/models/firebase_user.dart可沿用）、必要的firebase_users_repository.dart |
| 健康 | lib/admin_APP/screens/health_report_page.dart；lib/admin_APP/viewModels/healthReport_viewModel.dart、firebase_reports_view_model.dart；lib/admin_APP/repositories/healthReport_repository.dart與lib/core/repositories/health_repository.dart依實際呼叫調整；現有lib/admin_APP/services/firebase_reports_client.dart、lib/core/repositories/firebase_reports_repository.dart、lib/core/models/firebase_report.dart、lib/admin_APP/widgets/firebase_reports_panel.dart沿用健康用途 |
| SOS案件 | lib/admin_APP/screens/emergency_page.dart；lib/admin_APP/viewModels/emergency_viewModel.dart；建議獨立core/models/sos_event.dart、sos_action.dart與repositories/sos_event_repository.dart；SQLite core/models/emergency_request.dart僅保留相容，不直接用於Firestore案件 |
| 地圖/Dashboard | lib/admin_APP/screens/dashboard_page.dart；必要時full_map_page.dart；lib/admin_APP/widgets/dashboard_firestore_sos.dart由健康旗標改接案件/統計，不能沿用uid去重SOS案件；必要的Dashboard DTO/VM。保留map_toggle_button.dart/user_avatar.dart/吉祥物及版面，WeatherViewModel/weather_service.dart不改其CWA業務 |
| 物資 | lib/admin_APP/screens/supply_page.dart；lib/admin_APP/viewModels/supply_viewModel.dart；保留core/models/supply.dart、supply_request.dart的SQLite相容，獨立Firestore Inventory/Request/Handling/Pledge DTO與Repository |
| 通知/取消入口 | lib/admin_APP/screens/notification_page.dart僅Session/錯誤顯示所需；dashboard導覽與lib/main.dart provider取消義工/調度依賴；allocation_page.dart、dispatch_page.dart、allocation_viewmodel.dart、舊義工類別先保留，不從新模式呼叫 |
| 視覺資源 | assets/images/mascot_safety.png在UI基準中存在，不能因目前Firestore worktree缺檔而丟棄；不重製組員圖示/樣式，不移入拍攝版generated檔案 |
| 測試 | 沿用test/firebase_reports_ui_test.dart、dashboard_firestore_sos_test.dart、report_address_compatibility_test.dart；按新契約調整，新增Auth/字串ID/SOS操作/物資A模式Widget測試。長ID360px測試另建在整合版，不取代拍攝版 |

## 最小風險整合方式

1. 以**現有後端隔離worktree**作為整合承載；保持admin_server/、啟動防護/Schema、所有未提交後端及文件內容。暫不再創建會帶入舊DB的新worktree，不切main，不merge UI整條分支。
2. 確認實作前再存雙方檔案hash/差異清單，檢查dirty path；本輪僅完成盤點，不建立/還原stash或覆寫未提交內容。後續若有新增本機UI變更，以實際新內容為先，不能只信9dc。
3. 下一輪只在明確UI路徑中移植9dc的版面/資源、逐段接入已完成後端契約。**禁止從9dc複製admin_server/、data/、資料庫備份、憑證、Git metadata、未知檔案或generated平台檔案。** 不用整份lib/pubspec覆蓋；保留現有Firestore健康Client/測試，對SOS另接案件模型。
4. 預期內容衝突集中dashboard/emergency/health/citizen/supply/login/user_management/AdminRepository/models與pubspec；它們由UI版本保留視覺，後端契約決定payload/DTO/授權。氣象獨立導航不回退，最新UI已存在通知頁不丟失。
5. 實作順序一次交付：Session/Bearer與錯誤→DTO/Repository→用戶/健康→SOS/歷史/狀態與Dashboard→物資A模式/庫存/捐贈→停用舊入口/自動DEMO→Widget與本機HTTP回歸。通知/逆地理編碼明示後端限制，不擅自解鎖。

## 測試環境實際確認

本輪只做TCP與非敏感HTTP根端點讀取，未啟停服務：

| Port | 結果 | 限制 |
|---|---|---|
| 9098 | 127.0.0.1 TCP可達、HTTP200、authEmulator.ready=true | 未查帳號/角色，不代表已有可用登入帳號 |
| 9099 | 127.0.0.1 TCP可達、HTTP根端點200 | 未讀取任何文件或變更資料，未獨立驗證全部project資料 |
| 8086 | TCP不可達，現況未有可用後端連線 | 未自行啟動；下一輪啟動前重查Port |

既有bin/firebase_business_emulator_server.dart只綁127.0.0.1:8086、只接受demo-hucares-sos/(default)，不初始化SQLite/ADC，不接受hucares-staging。完整啟動條件見firebase_business_phase5.md；同時啟用Supply四個旗標見firestore_supply_phase6.md。Flutter未來使用 `--dart-define=API_BASE_URL=http://127.0.0.1:8086`。

Emulator測試需要其自己的合成Auth管理員、admin_roles及本機業務資料；staging UID/Token不能混入。staging新14份profiles不是Auth帳號，也不會自動出現在本機Emulator。準備本機資料時只能另用合成資料，不下載正式資料或把雲端驗收誤當本機Seed成功。

之後UI讀staging須經明確核准的staging HTTP配置，不能只把8086的project變成hucares-staging。現有正式入口仍有SQLite啟動依賴，物資live寫入有安全鎖；這些保留為部署限制，不再新開後端驗收階段。手機新增/更新/撤回SOS及居民處理進度的端到端仍未驗收。

本輪不執行Flutter analyze/test/build或package解析，以免動到UI/cache/generated檔案；不聲稱組員最新版已與新API編譯整合完成。待確認本方案後再實際修改及驗證。
