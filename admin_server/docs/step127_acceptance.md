# STEP12.7｜SOS來源修正、獨立Writer與私有停用候選

2026-12-01（台灣）。基準 HEAD `48425095bc3b0fe0dec59f66539705e74daa16d3`。本輪依條件核准A執行；沒有啟用正式業務寫入、公告或公開Writer。未修改UI版型，UI-01～04保留。

## 根因與修正

- 原前端以 `ApiConfig.liveReadonly` 同時決定資料來源與寫入模式，production-readwrite 因而改讀 Android 未使用的 `sos_events`。新增 `productionSources`，兩種正式模式統一沿用 `getReadonlySosReports/getReadonlySosReportById/getReadonlyDashboard`；Emulator既有canonical事件路徑保留。
- 正式後端兩種模式均注入相同 `LiveReadonlyUi + HealthHandlingService`。健康SOS仍是 `health_reports/{uid}` 最新快照；原 `id` 是回報UUID，**不是手機穩定SOS事件ID**。管理處理沿既有 `health_report_handling`／`health_report_operations`，鍵為UID加精確回報UUID，不以UID單獨識別事件。
- 列表、詳情、地圖與指揮中心沿同一projection；開始／完成路由到健康處理API，帶 `uid/reportRevision/expectedVersion/clientRequestId/requireActiveSos=true`。完成保留既有救援確認方式與備註。健康及救難頁沿相同effective state。未宣告且sos=true可協助；SOS旗標不以健康安全狀態推定撤回。
- 交易內重新讀原回報與角色、檢查SOS仍有效及revision，原始健康/SOS/互助欄位不變。冪等重放取原稽核結果，不作第二次寫入；新回報UUID不繼承舊完成狀態。詳情與歷史改走正確來源，讀失敗顯示unknown/錯誤，不偽裝未處理或空資料。
- 既有 canonical 只有UUID及reporterUid**均吻合**才共用讀取狀態；不同事件或僅UID相同不合併。若同時存在此種舊canonical資料，正式快照操作明確拒絕 `LINKED_SOS_TRANSACTION_GUARD_REQUIRED`，避免以事前讀取冒充跨來源原子檢查；canonical獨立API未改。這個安全限制仍是對應案件寫入前的待辦，不宣稱所有舊canonical混合案例已可寫。
- Mesh保持既有驗簽快照指紋、壓縮驗證、Handle與公鑰證據；Reader也可讀相同處理狀態／歷史，操作仍受模組gate。多Gateway同一已簽快照不重複進度，新的有效快照不繼承舊完成；不將Gateway當求救者、不將Handle當UID。
- Dashboard在共同readTime下聚合全庫SOS旗標數，最多2000筆受限join管理進度，明列原始 `residentSosSnapshotCount` 與排除已完成後的 `activeSosCount`。無GPS仍計數；超出上限、格式/權限/讀取失敗標statistics unavailable，不拿分頁筆數或0冒充全庫。

## 保留的手機快照限制

最新快照無法重建完整撤回/再次求救歷史。最新sos=false會移出有效SOS清單與統計，不代表獲救；既有稽核文件保留，健康協助可依獨立狀態繼續。歷史API仍以目前回報UUID為範圍，並非所有舊事件檔案。

相同UUID下已完成回報若revision更新且仍sos=true，顯示待核對、停用新操作，不把新求救永久標已完成。相同UUID未被觀察到的撤回/再次求救或完全相同內容，仍無法可靠辨識；處理進度的範圍是健康回報UUID或已驗簽Mesh快照，**不是完整SOS lifecycle**。進行中健康協助不因健康／互助變更自行結案。可靠ADR-0010雙來源對照沿原驗章、唯一UID、時間/狀態/SOS/E7座標條件；此對照不自動創造共同SOS事件ID或跨集合共享完整歷史。未證實相同週期時仍保留不同來源，統計不宣稱唯一真實救援事件數。

## 實際部署與安全

- 私有服務 `hucares-admin-production-business`，revision `hucares-admin-production-business-00001-btq`。
- URL `https://hucares-admin-production-business-zrpz33lsma-de.a.run.app`（Cloud Run IAM保護；不是公開管理端網址）。
- 映像 `sha256:542d2d11c500b4b41e2846f89a29dd66282233284d114b033f64cf2968eb04a8`；Build `3541ebf2-7b7e-40df-838b-193a445c7585`。
- 新runtime只獲指定Reader及Writer SA上的TokenCreator，無project資料角色。Writer自訂角色只有datastore.databases.get及entities.get/list/create/update，無delete/Owner/Editor/Rules/索引/Auth權限。原Reader/runtime沒有升權，不建立JSON key。
- 只create-only建立核准的 `admin_deployment_policies/production-writer`，enabled=false、approvalId prod-20261201-evening、expiresAt 2026-12-02T15:59:59Z，綁定新runtime/Writer；沒有新增或修改SOS、健康、庫存或捐贈業務資料。
- 私有候選配置business模組與交易保護，但每請求/交易仍受false gate阻擋。公告flag=false、舊公告發布false，無正式私鑰或CWA Secret。min0/max1、1CPU/512Mi、request-based，沒有allUsers或Hosting接線。
- 原正式主站100%維持Reader `hucares-admin-production-00003-h4m`；Staging Reader/公告停用；8091～8094 HTTP200；未操作8085。
- Firestore IAM無法以集合/欄位限縮此Writer角色；應用allowlist/授權/交易gate是必要安全邊界，不能把角色稱為集合層級授權。被竊取的SA憑證仍是風險，沒有宣稱IAM本身禁止寫所有控制文件。

## 測試與未驗證項目

|類別|結果|
|---|---|
|後端scoped Mock/Emulator|84通過、0失敗/跳過；新增來源案例後再跑該檔5通過（含真並行管理員只有一次成功；與84有重疊，不相加當唯一總數）|
|Flutter既有受影響Widget/Rules|21通過、0失敗/跳過；含business候選Rules庫存及實收後取消保護、居民/互助/Gateway相容|
|Hosted production-readonly|2通過、0失敗/跳過|
|Hosted production-readwrite|9通過、0失敗/跳過；來源不隨gate改變、實際健康操作路由與刷新|
|私有雲端HTTP|17通過；無Cloud Run IAM為403，有IAM readyz為200，未登入/錯Token及9項未登入寫入/公告請求401，CORS正反向及方法限制|
|管理員正式雲端讀取／gate=false交易拒絕|未驗證；沒有存取一般Chrome憑證、未要求重複登入。未登入401不是合法管理員gate測試|
|新Writer代入實際存取|未驗證；運維嘗試delegation鏈被iam.serviceAccounts.implicitDelegation拒絕，沒有為測試擴權。實際容器啟動Reader database preflight成功，Writer IAM及runtime綁定已讀回|
|靜態分析|受影響後端0error/0warning/45info；前端原scope0error/0warning/13info，最後健康widget/test範圍0error/0warning/8info（範圍重疊）；最後後端新測試0error/0warning/1info；低風險風格提示保留|
|建置|Linux AOT/映像稽核成功，本輪1次Cloud Build；Hosted RW Web release成功，未發布。健康按鈕條件最後補正後只重建本機Web，未重建Linux|
|正式業務、公告、Android/BLE|未執行；真機待人工，不以Emulator代替|

新增測試最初有測試import、DTO fixture與Map型別錯誤，已修正並重跑，未把失敗執行列為通過。沿用既有891/193完整結果，不重跑無關完整套件。

## Rules與放行

正式原ruleset `d385b20a-6b36-4ef4-984c-449b442cee6a`，LF SHA256 `25c65ec24544fceb2da6f247de37425de820de771b366db4c3ffcf9696318c60` 未變。本輪已備份來源與release metadata，**沒有部署業務或公告Rules**。Android main仍 `fa03aea4cf81e1387b71b9848d83d20805f39bf1`，既有空型錄 `_initSupplyItems` Seed仍會嘗試建立含inventoryQty的品項；新business Rules會拒絕，尚需確認實機權限錯誤與既有型錄回復流程，依條件授權暫緩，不要求新增手機契約。

公告接線STEP12.6程式已納入本輪映像但停用；正式公告Rules/gate未部署。Python更正/撤回仍需同步create-only取代鎖與成對原子commit，或先確認僅用新版Flutter；見step126_python_handoff.md。新版APK/keyId01信任公鑰、手機收件/解密/更正/撤回/回條仍待真機，未接觸正式私鑰。

最後公開Writer清單見step127_public_writer_release.md；本輪完成後停止，不啟用gate或公開流量。精確修改與備份收據見step127_change_inventory.json。
