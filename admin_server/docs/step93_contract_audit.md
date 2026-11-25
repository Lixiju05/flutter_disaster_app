# STEP 9.3 使用者端契約核對（2026-11-25）

唯讀核對 Repository：dioispen/cares-mesh-app-android。最新 main 已重新 fetch，採用 `8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a`。沒有修改居民端工作樹、Firebase 或 Rules。

## 分支採用依據

另唯讀下載並比較下列分支，不能把尚未採用的分支當作已安裝 APK：

| 分支 | 本次取得的 Commit |
|---|---|
| feat/health-survey-ux | bd70f2a08c82e0ae7fef9b20d66b41d572d5c827 |
| fix/mutual-aid-task-board | cce442078e4f54240560769a3969b8ddcfff044b |
| Enhancement/supply_items_BLE_Mesh | af08e73de6ce546e3b02d0b0ab7ca707b357f4f3 |
| feat/admin-notice | cfda27e33c54590b9b1cf60e665cd284a7aab0be |

這些分支與 main 並非祖先快進關係，模型/服務存在差異。例如 main 相較 health-survey、supply-BLE 分支另有 mutual_aid_task_board 的 Store/Firestore taskStatus/helperId 路徑；admin-notice 與 main 的健康位置契約註解亦有差異。本輪以最新 main 的序列化與實際寫入函式為準，沒有混入分支程式或推定手機 APK 版本。

## 資料契約

以下路徑相對於居民端 Repository。

| 功能 | 程式證據 | 實際雲端/線路欄位 | 管理端採用及限制 |
|---|---|---|---|
| 用戶 | flutter_ui/lib/models/user.dart | users/{Firebase UID}；id/email/name/phone/area/registeredAt、emergencyContactName/Phone/Relation、bloodType/medicalInfo nullable | 文件 UID 為識別；只回核准白名單，居住地不是目前位置 |
| 健康 | models/health_report.dart，services/health_report_publisher.dart | health_reports/{uid} 最新文件；id/reporterId/name/status/description/sos/lat/lng/reportTime，area/survey 可存在 | Reader DTO不直接沿用SQLite；UTC字串或Timestamp正規化；缺座標不補0,0 |
| 敏感健康 | HealthReport.toSensitiveJson | health_report_sensitive/{uid}；phone/bloodType/medicalInfo、emergencyContact*、surveySensitive | 只取救援核准欄位，不回整份調查或裝置金鑰 |
| SOS | services/sos.dart、health_report_publisher.dart | 健康文件的 sos=true；replace生成UUID，patch可保留id；撤回以健康安全+sos=false回報 | 新管理端 sos_events 是獨立案件契約，main尚未直接寫這個集合；兩者不等同，不能宣稱手機已完成新案件端到端 |
| 物資型錄 | models/supply items.dart，screens/supply_screen.dart | supply_items；name/unit/category/inventoryQty/totalRequestedQty/totalPledgedQty | 單一中心庫存；累計申請/承諾不是管理端可任意覆蓋的目標 |
| 申請 | models/supply request.dart，SupplyRequest.toMap | supply_requests/{requestId}；userId/userName/itemId/itemName/unit/**quantity**/status/createdAt | Dart qty屬性實際存quantity；pending/fulfilled/cancelled與中心handling分開 |
| 捐贈 | models/supply pledge.dart，SupplyPledge.toMap | **supply_pledges**/{pledgeId}；userId/userName/itemId/itemName/unit/**qty**/status/pledgedAt | pledged/delivered/cancelled；delivered不等於中心已收到，不自動加庫存 |
| 社區互助 | services/mutual_aid_tasks.dart、mutual_aid_task_board.dart | health_reports.taskStatus=waiting/accepted/done、helperId=協助者UID/null | 唯讀依文件UID與helperId查姓名；沒有接受/完成時間欄位，不捏造；不是義工註冊或派工 |
| 離線健康 | models/health_report.dart BroadcastHealthReport；原生 gateway/FirestoreMeshReportUploader.kt | reporterHandle、狀態/sos、座標/回報時間；mesh_reports為另一來源 | 不把handle當FirebaseUID，不以姓名/近似GPS猜合併；本輪未合併mesh |
| 離線物資 | services/supply_delivery.dart、原生 gateway/FirestoreMeshSupplyUploader.kt | mesh exchangeId對應線上request/pledge文件ID；mesh_supply_packets留原始封包 | 只有明確exchangeId才可討論去重；本輪不建立猜測橋接 |
| 通知 | docs/ADMIN_NOTICE_V1.md；原生 gateway/FirestoreAdminNoticeFeed.kt | admin_notices/{messageId} 包含簽章wire/ expiresAt，指定通知涉及加密與裝置識別 | 既有管理端發布/持久化保留，與Android新協議仍不同；無簽章金鑰/加密/手機驗收，不宣稱送達 |
| 避難 | screens/shelter_screen.dart | WebView連結kiang.github.io/air_raid_shelter與adr.npa.gov.tw | 不是現成Firestore場所集合或可匯入座標檔；沒有憑空新增避難標記。須跨組提供可信結構化來源及更新資訊 |

## 未宣告與未知

main 的 `models/health_report.dart` 明確定義 `statusUndeclared='未宣告'`，註解限定與SOS一起出現。因此保留安全、輕傷、重傷，以及**未宣告（SOS）**；缺欄位/未知值/未宣告但sos=false另視為待確認，不宣稱用戶主動回報未知。

原埔里Seed有「安全+sos=true」及「未宣告+sos=false」的不一致。此次僅對owned合成文件修正，並補互助欄位；不改真實App或資料。現在合成健康18筆：安全8、輕傷6、重傷3、SOS未宣告1、未知0。

## 需要跨組確認

- APK實際建置Commit及執行時Firebase.app().options.projectId仍需真機驗證；程式快照不等於目前手機APK。既有使用者已確認正式專案bitchat-android-disaster-app，本輪完全未連線該專案。
- 居民main尚未發布管理端正式sos_events事件，UUID可能於replace更新；需App組與通訊組落實穩定事件ID、撤回/重送及SOS進度回讀契約。
- GPS patch若同時改reportTime，本輪健康revision視為新快照；未有獨立定位時間時不得假設GPS擷取時刻。只有同ID+同UID+合法SOS Schema才共用處理。
- 互助任務更新只有taskStatus/helperId；需App組另提供接受/完成時間及歷史事件契約，才能顯示這些時間。BLE任務本機進度不在雲端，不能說已同步。
- 本機可讀救援資料不代表正式IAM/Rules已核准；居民端規則程式目前允許supply_items部分計數/庫存欄位更新，正式庫存管理權責需另審查。本次未更改Rules；主頁未發現以fulfilled自動扣庫存的寫入鏈，不推測已存在雙扣。
- 通知仍需Android簽章/定向加密/接收回條與真機驗證；Firestore發布不是手機送達。
