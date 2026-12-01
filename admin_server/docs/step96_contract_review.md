# STEP 9.6 用戶端互助契約核對

本輪唯讀 `git ls-remote https://github.com/dioispen/cares-mesh-app-android.git refs/heads/main`，回傳 main `8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a`，與本機既有唯讀快照相同；未修改、fetch或checkout該Repository。只能確認此commit程式，不代表目前APK實際建置或正式Rules已部署。

| 實際證據（flutter_ui/lib相對路徑） | 已確認契約 | 管理端行為 |
|---|---|---|
| services/mutual_aid_task_board.dart:64、296 updateTask / updateStatus | Firestore health_reports/{reporterUid} 更新 taskStatus、helperId；接案accepted＋currentUserId，放棄waiting＋null，完成done＋currentUserId。 | 只讀取原值及helperId，顯示協助者UID；不由accepted/done自動完成管理處理。 |
| screens/health_screen.dart:416 _showTaskDetail | onAccept、onDone、onRelease均已接到board，完成／放棄限制原接案人；BLE走本機override。 | 將done呈現為協助者完成回報，需管理員另外確認；未找到「被協助者確認」獨立資料欄位或流程。 |
| firestore.rules health_reports | helper更新只允許taskStatus/helperId；waiting→accepted、accepted→done或waiting且helper身分符合。本人另有健康文件更新權。 | 不修改Rules。這是Repository規則證據，不是雲端部署驗收；helperId是來源資料，不代表管理端已取得不可否認的接案簽章。 |
| services/sos.dart:62 withdrawSos | 撤回會產生status=安全、sos=false；reportResetsTask依健康狀態／傷勢改變或done再次SOS決定replace，否則patch。 | 顯示最新健康資訊，但不由安全推定管理員已完成；撤回SOS顯示已撤回並保留原handling與歷史。 |
| services/sos.dart:129 cloudSosFields | replace產生新UUID、taskStatus=waiting、helperId=null；patch保留既有ID，更新reportTime及可用座標。缺GPS不清除舊座標。 | 精確reportId關聯，不以UID、姓名或時間猜同一事件；舊GPS僅為回報位置，不能當即時位置。 |
| services/health_report_publisher.dart:78 write、_upload | 寫health_reports/{uid}，敏感資料另寫health_report_sensitive/{uid}；雲端佇列與BLE分路，可能延遲／失敗。 | 沿用Reader與現有敏感資料契約；不把BLE本機進度當已同步管理端。 |
| models/health_report.dart / services/mutual_aid_tasks.dart | helperId為Firestore任務協助者UID；BLE使用reporterHandle，不能反推Firebase UID，BLE helperId永遠null。 | helperIdentifierType=firebase_uid僅表示已確認來源欄位的識別碼語意；未知來源只標識別碼類型未確認，不提供UID猜測。 |

## 語意獨立

- 健康status、用戶sos、互助taskStatus及管理員handling各自保留。管理完成不改健康、sos或taskStatus。
- 共用SOS處理僅在health_reports.id == sos_events.sosEventId且reporterUid精確相符、Schema有效時成立。不同事件不得只因UID相同而共用紀錄。
- 新獨立健康handling以UID＋精確回報UUID定位，reportRevision仍用於拒絕過期操作；同UUID的GPS／時間／健康更新不抹除已開始的管理進度。新UUID是新事件，不自動繼承。
- 舊版revision定位的資料只在可精確核對目前revision與reportId時相容讀取；未掃描、猜配或搬移歷史。舊回報已換UUID／revision而沒有可靠對照時，需要另行審查，不能宣稱已自動串回歷史案件。

## STEP 10 需要跨組確認

居民main仍未直接寫管理端新sos_events協議，也未證明手機讀取管理員handling。需共同定義穩定SOS ID、撤回後新事件、GPS補送、健康更新與互助對應事件的生命週期；現有helperId/taskStatus只在最新健康文件上，不是完整互助歷史事件表。需確認是否要被協助者確認、是否需要可靠的接案／完成時間及稽核來源，不能在管理端虛構欄位。BLE/DTN進度目前本機，不代表已橋接到管理端或雲端。
