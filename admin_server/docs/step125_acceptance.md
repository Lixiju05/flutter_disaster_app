# STEP12.5｜部署準備與安全放行狀態

2026-12-01，基準94f7c47567f2d2a28029042074ab9252dcd9b02a。原正式主站及備援、Staging Reader、8091～8094與8085保留；不新增業務功能或UI設計。正式Writer IAM、Rules、gate與流量切換尚未放行；公告維持停用。

## 人工證據及UI

使用者確認：hucares-admin.web.app可開啟及登入，救難管理和健康詳情可開啟。其餘八頁／篩選／狀態／CWA實際讀取因資料不足保持待驗，不再開專用Chrome、不讀一般瀏覽器憑證。UI-01～04及極大數量QTY-01只記錄在step125_ui_followups.md，未改畫面或既有資料。

## 健康雙來源精確邏輯

1. 後端 `admin_server/lib/services/firebase/mesh_report_reader.dart:project`（約253、283–326）：讀mesh_reports/{reporterHandle}、查reporter_handles/*/installations宣稱；先verifyMeshProof驗原封包及公鑰，再要求語意有效、唯一UID、唯一32-byte signing key、每個宣稱均與已驗簽key相符。只有此時uidVerified=true，identityStatus=signed_packet_unique_registry；gatewayUid獨立保存，不作Reporter。
2. `sameMeshCloudEvent`（235–249）在已驗證UID下，比較該UID的health_reports最新文件：reportTime同UTC秒、status相同、sos相同、lat/lng正規化至E7相同（兩者都無GPS也可相等）；成功標cloudRelation=same_report_adr0010，否則different_report／not_verified。ReporterHandle負責來源及身分登記，不單獨作事件ID。
3. 前端 `lib/core/models/mesh_report.dart:meshMatchesVisibleCloud`（105–119）再要求uidVerified、上述cloudRelation、uid相同，重新比時間／status／sos／E7。`health_report_page.dart:_loadReports`（118–133）將符合項放入meshSources，匹配的Mesh不重列；已驗簽但未匹配者獨立列出。只涵蓋已載入來源頁，不宣稱全庫事件歷史。
4. `CloudHealthReport.hasMeshSource/sourceLabel`（cloud_admin_models.dart:110–121）依sourceCollection=mesh_reports顯示離線中繼，線上row有meshSources才顯示「一般網路・離線中繼」，否則一般網路。不是單純同一居民不同來源就合併。
5. 健康詳情 `_showDetail`（health_report_page.dart:662–675）會重讀線上健康文件並重核meshSources；「查看離線中繼來源」（797–801）呼叫 `mesh_reports_panel.dart:showMeshDetail`（57–79），再以getMeshReportByHandle讀該Handle最新快照，失敗則明示先前資料。它不是不可變歷史事件；若期間Handle已上傳新快照，查看的是最新來源，不得以此證明原事件歷史。

上述是ADR0010雙路徑快照等價，沒有穩定SOS eventId；不同時間／內容不合併，同秒且全部欄位相同仍無法分辨不同求救週期。這是現行契約資訊量限制，不能保證完整lifecycle，不用UID／時間接近猜合併。本輪未發現需要改來源欄位的明確錯配，故不改UI。相關Reader與Flutter精確匹配／不同事件測試通過。

## Rules及Android

重新唯讀取得正式Rules：ruleset d385b20a-6b36-4ef4-984c-449b442cee6a，SHA256 25c65ec24544fceb2da6f247de37425de820de771b366db4c3ffcf9696318c60，與STEP12.4原來源一致；已保存規則備份，未部署。本輪Reader實際Aggregation：supply_items=18、supply_pledge_receipts=0。未讀出／保存居民個資，沒有盤點或更改庫存；空receipt集合不代表交易已驗收。

Android最新遠端main仍fa03aea4cf81e1387b71b9848d83d20805f39bf1（2026-11-30T15:24:51Z），本輪無新差異，沿用既有凍結證據及step124_android_handoff.md。_submitRequest/_submitPledge僅更動totalRequestedQty/totalPledgedQty；空型錄_initSupplyItems:94–106會Seed含非零inventoryQty，但已有catch後續仍監聽型錄；現有18品項不觸發空庫Seed，不能因此宣稱將來可保留居民庫存寫權。新Rules會拒絕client型錄create/stock修改；管理中心先確認型錄與盤點，App必要時應提示拒絕，不新增功能。捐贈qty／pledged，無使用者送達操作；管理端pledged/delivered實收相容，receipt獨立保存，候選Rules實收後update/delete拒絕。

為分階段放行新增business-only候選，保留公告原規則；完整公告成對/鎖候選保留。8個關鍵原規則區塊（admins、users、health、sensitive、installations、Mesh、Mesh供給、supply_requests）逐字比對未變，並於兩份候選各跑26個居民／互助／Gateway正反向檢查，另跑庫存／收貨拒絕及完整公告／Python-Dart並行測試。合成rawPacket僅測Rules欄位契約，不冒充真機或驗章；真正驗章另由既有Reader向量測試覆蓋。

## 候選建置

修正實際部署缺陷：原擬runtime ID有35字元，超過IAM上限；改為29字元hucares-prod-business-runtime，新增固定runtime/writer合法名稱回歸測試。尚未建立該身分，也未授權Writer。

本輪2次Linux Build：第一個建置成功、Reader候選安全檢查通過，但發現上述未來Writer名稱缺陷後保留並由最後版本取代；第二個是必要的修正重建，沒有無限制重跑。每次67檔明確import閉包最小來源，上傳前掃描／SHA256、來源包回讀比對；沿用既有step123b來源桶前綴以維持原BuildSA限權，runId隔離，不上傳完整repo、ADC、DPAPI、私鑰、資料庫或個資。

Linux AOT、無設定負向啟動、non-root scratch runtime／映像稽核均成功。最後候選只驗證Reader模式，不宣稱Writer執行身分、正式交易、gate撤銷或正式Notice已實測。主站100%仍指向00003-h4m；原Hosting及rewrite均未重新發布。

|項目|最後結果|
|---|---|
|Build ID|29249c9d-fe41-45d6-a043-deb75fbca82f|
|映像digest|sha256:c7b52d41480365e760eeca6acef47233238217559e31b9b04f77ca245bb96374|
|零流量候選|hucares-admin-production-step125-ready|
|候選tag URL|https://step125-readercheck---hucares-admin-production-zrpz33lsma-de.a.run.app|
|主流量|hucares-admin-production-00003-h4m，100%|
|Runtime|原Reader runtime，沒有Writer權限|


最終候選22項限定HTTPS安全檢查通過：readyz、正確project/default與readOnly/notice flags、未登入讀／寫拒絕、無效Token拒絕、CORS正反向。未對正式資料發送實際測試寫入；未登入寫入拒絕不冒充合法管理員交易成功。正式Reader SA唯讀取得型錄及receipt計數成功，與候選runtime metadata啟動證據分別記錄。

## 本輪測試與安全結論

- 後端51通過：Policy固定身分／IAM ID長度、交易gate／欄位／稽核／回滾、本機Auth、Mesh驗簽及來源關聯；0失敗、0跳過。
- Flutter／Rules19通過：兩份Rules居民相容性各26個內部檢查、庫存與實收後限制、公告成對／Python-Dart真正並行、Mesh UI與公鑰；0失敗、0跳過。內部檢查不另冒充獨立test數量。
- STEP12.4的238／21／8及完整891／193沿用未受影響證據，不在本輪重跑或相加聲稱新完整回歸。
- 本輪Dart/Flutter修改來源與測試analyze無error/warning；保留低風險2項info。format與diff check最後確認。
- 公鑰keyId01與最新main一致，APK與手機尚未驗；私鑰從未接觸。Python V1一般發布相容，更正／撤回取代鎖尚需工具同步；Hosted正式Notice亦仍有刻意拒絕的接線門檻，不能只開flag。
- Billing enabled/open唯讀再確認；沒有帳戶升級。NT$100預算沿用，不是費用上限。本輪2個Build／2個零流量revision／2份映像及來源存放可能計費，主服務min0/max1未變，沒有新增付費資源類型／IAM／Secret。

正式變更清單、分階段規則與回滾、展示帳號操作見step125_release_changes.md；今晚清單見step125_device_test_plan.md。Writer IAM／Rules部署／流量與Notice各有未滿足的放行條件，現在不宣稱全部已就緒，不自行啟用。增量備份、實際Git與服務最終狀態另由本輪交付收據記錄。

## 本輪交付與備份

本輪僅明確12檔allowlist供Commit/Push，127份既有未提交artifacts不加入、不刪除。增量備份：`C:\Users\User\HuCARES_Backups\step125_incremental_20261201_022906_e73ad7bc`，含本輪來源與安全摘要、正式原Rules原文，排除Token、ADC、DPAPI、私鑰、密碼、正式個資及業務資料；SHA256與獨立還原記錄放備份verification.json。實際Git SHA與PR狀態由最終交付收據記錄，不把未完成Push當成功。既有931份及STEP12.4備份均保留。
