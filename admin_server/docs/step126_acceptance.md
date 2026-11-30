# STEP12.6｜公告接線與正式放行準備

2026-12-01。基準868f0acd46509e97b4eb6d8280da23b3a4785ab3。未修改UI頁面／版型，step125_ui_followups.md保留。未部署正式Rules、Writer IAM、gate、Hosting或新Cloud Run revision，未發送正式公告、未寫正式業務資料。未建立展示帳號、未碰正式公告私鑰。

## 已完成程式

- `production_notice_policy.dart`：固定正式project/default、metadata/container/admins、獨立DEPLOYMENT_PRODUCTION_NOTICE_ENABLED／APPROVAL／UNTIL，最長7日UTC授權；公告配置期滿只回傳停用，不阻止Reader／業務服務冷啟動；Reader只讀admin_deployment_policies/production-notice。缺少／錯誤／過期／服務錯誤一律停用；沒有接收或執行notice SA commit。
- `firebase_deployment_server.dart`：getProductionNoticeCapability必須先通過Firebase Auth帳號／admins驗證，回應綁定adminUid、authority=production-notice-v1、transport=firebase-user-rules、keyId1、maxMessages2/maxDevicesPerMessage5。公告能力路由不依賴業務Writer gate。公開狀態只提供啟用布林，不洩漏Token或秘密。
- `ProductionNoticeCapability`：Hosted明確ADMIN_PRODUCTION_NOTICE=true且正式project/default才啟用，記憶體存放能力；登入與公告歷史刷新核對、每次commit前重讀，登出／能力錯誤／Rules403清除。公告關閉仍可讀歷史；既有Emulator／Staging路徑不改。
- `NoticeRepository`：正式Hosted公告**直接**帶Firebase ID Token向Firestore :commit，仍經Security Rules；不呼叫業務Writer、不使用SA、不傳私鑰。沿用V1簽章、X25519/AES-GCM、成對建立、取代鎖、冪等、並行與回條。正式profile也啟用原guardedReplacements及2則／每則5台上限。
- 業務gate撤銷的getDeploymentCapabilities拒絕不再使已驗證的正式管理員整個登出：保持讀取、清除業務能力。業務授權過期僅拒絕寫權驗證，仍驗簽／驗帳號／admins才可讀及取得獨立公告能力；沒有SQLite或假資料fallback。寫入仍由ProductionWritePolicy每請求／交易gate及Service permission拒絕。
- 新完整候選Rules加入獨立notice gate：wire、record及replacement create均要求enabled/schema1/合規approvalId/尚未過期且不超過七日；gate禁止client寫入。關gate阻止新發布／更正／撤回，不刪除或自動撤回已簽公告，歷史與回條讀取保留。Rules不執行Ed25519驗簽。

私鑰手動選檔、僅分頁RAM、每次prepare簽章後finally清參照、logout/session變更/dispose/刷新清除機制未更動；GC不能保證即刻抹除。本輪只使用公開合成測試seed，沒有搜尋／讀取／備份任何正式私鑰。正式公鑰與Android main fa03aea的keyId01沿用，新APK／手機仍待驗。

## 放行阻礙：管理端SOS來源與模式耦合

Android現用SOS在health_reports，沒有獨立sos_events生命週期。CloudAdminRepository.sos（lib/core/repositories/cloud_admin_repository.dart:61–67）依ApiConfig.liveReadonly選getReadonlySosReportById(uid)或getSosEventById(eventId)；emergency_page.dart:265、602–605、773及dashboard_page.dart:628亦有相同模式分支。切production-readwrite會令liveReadonly=false，不能假設仍會讀到手機的健康SOS。LiveReadonlyUi.snapshot（live_readonly_ui.dart:60–89）目前明確readOnly=true、handling=untracked，不可當作已接上正式救援處理。

因此**不能直接重建讀寫Web並切Hosting**。最小管理端修正是將「正式資料來源」與「寫入能力」分離；保留health_reports實際快照、同頁已驗簽Mesh，操作依sourceCollection對接既有HealthAssistance/HealthHandlingService，只有可靠關聯才共用歷史，不造新SOS eventId或把手機改寫sos_events。此需另核准必要資料／操作接線（保留版型），本輪依「不修改UI」限制不改頁面、Repository或按鈕。它不是要求通訊組新增功能，但阻擋公開完整Writer畫面切換。

Android庫存/Seed、實收後取消與正式現有資料影響沿用step125核對：型錄18、receipt0是當時唯讀結果，不是本輪重數。居民只能改累計欄位、不能改inventoryQty；空庫Seed需被Rules拒絕而App已有catch。已實收拒絕更新／刪除已通過本機Rules；部分出庫後剩餘取消政策仍未定，不擅自回補庫存。本輪沒有修改原正式資料或其他組repository。

## 驗證分類

|種類|結果|
|---|---|
|後端Mock／配置／Auth／Policy|80通過，0失敗／跳過|
|一般Flutter／Rules／Repository／加密向量|25通過，0失敗／跳過；包含原候選與新gate候選、Python-Dart真正並行|
|Hosted production-readonly公告profile|16通過，0失敗／跳過|
|Hosted production-readwrite公告profile|17通過，0失敗／跳過；另證明業務gate撤銷仍可驗證登入及取得公告能力|
|完整Hosted→本機User Rules|合成key／demo專案／使用者Token發布pair、相同wire重送冪等；前端仍有能力但gate關閉後Rules拒絕，wire/record均無部分文件|
|靜態分析|後端0 error/0 warning/11 info；Flutter0 error/0 warning/43 info。低風險風格提示保留，format/diff檢查|
|Web release|公告profile建置成功，38檔掃描無私密憑證格式，未發布|
|Linux|本輪兩次必要Build，AOT、非root映像稽核與無設定啟動拒絕成功，未部署|
|真實正式公告／Writer交易|未執行，不宣稱通過|
|Android/BLE/新APK|待人工，不以Mock/Emulator取代|

新測試最初缺NoticeError import造成載入失敗，已補正並重跑；未把該失敗執行當成功。各profile分開計數，不相加冒充唯一完整測試數；既有891/193完整結果沿用，不重跑。沒有實際發送正式公告。

最終新映像：`sha256:1875ac561eb9deab8950eb28826590bfc93f25bc2db765c26e3fa1d7bfa760eb`；Build `c52fdb5b-393c-4364-89b6-8b4b2a4f0482`，68檔最小來源，來源包SHA256 `f5dad9b3a27613354b5a1918034377ce7266a07cd54d91b58dfc5cef80f230fe`。第一次Build成功後，期滿測試發現公告配置會阻止整體冷啟動，已修為只停用公告、補回歸後做第二次必要重建；原映像保留但不作最後部署版本。新公告程式尚未部署；新Rules LF SHA256 `5a80732c29cbfbd46c883224c94af954cb2ff98642e811b6a9d63f5cac1036c2`。

## 交付狀態

1. 已實作：獨立公告gate、Hosted User-Rules發布路徑及針對性驗證。
2. 已部署但未啟用：只有STEP12.5的零流量Reader候選（業務程式在映像內，沒有Writer權限）；本輪新公告程式及Rules未部署。
3. 現在可用：原正式Reader及本人已確認的登入／部分詳情。可供核准的是「私有Writer與安全規則準備、gate=false」，不是無條件公開業務寫入。
4. 需完成：上述SOS管理端來源接線、Python鎖同步或暫限Flutter協議、新APK/手機證據、部分出庫取消政策。公告實際發布須另有明確授權。
5. 集中變更與精確確認範圍見step126_release_request.md，Python技術交付見step126_python_handoff.md；今晚操作補充已附step125_device_test_plan.md。

現行hucares-admin.web.app仍Reader，原站備援保留；主revision00003-h4m，候選step125-ready零流量。Staging Reader與公告UI停用，未操作8085。注意：現行正式Rules還沒有新公告gate，UI停用不能冒充已限制其他管理工具；必須在跨組同意後部署新候選才生效。

費用：Billing連結/open再確認，沒有升級帳戶／改預算；兩次Cloud Build及映像/來源儲存可能計費。沒有新增SA、服務、Secret或公開入口，min0/max1未改。NT$100通知不是費用上限。備份／實際Commit/Push及最終環境由本輪交付收據記錄。

增量備份預定位置：`C:\Users\User\HuCARES_Backups\step126_incremental_20261201_031921_cbeb1fce`。明確21檔清單見step126_change_inventory.json，排除原127份artifacts、憑證、正式資料、私鑰與執行資料；SHA256、獨立還原及最終Commit/Push收據記於備份verification/delivery。既有備份不覆蓋。
