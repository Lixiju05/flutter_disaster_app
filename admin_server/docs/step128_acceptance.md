# STEP12.8｜正式放行前最終驗證

2026-12-01（台灣）。HEAD `0f26a3b78b92b773a19124b7c2ca71611d009e8a`。沿用STEP12.7，不修改UI/業務程式，不部署、不建置Linux，不改正式Rules/IAM/gate/Hosting/業務資料，不Commit/Push。

## A 私有候選

|項目|實際結果|
|---|---|
|候選|`hucares-admin-production-business-00001-btq`，固定正式project/default，私有、business gate=false、公告flag=false|
|runtime→Reader/Writer|指定兩個SA-level TokenCreator綁定仍存在；不等於Writer已實際存取|
|運維缺權|本輪testIamPermissions確認運維對runtime沒有getAccessToken/implicitDelegation；前輪委派403發生在運維→runtime，不是已證實runtime→Writer失敗|
|合法管理員私有查詢／gate拒絕|待本人在自己的本機安全輸入一次原帳密執行下列工具；沒有讀一般Chrome憑證、沒有取得或保存密碼/Token|
|Writer實際代入|仍未驗證，沒有為測試擴權；Reader啟動preflight不能當Writer證據|
|來源一致性|沿用前輪Emulator/Mock；下列工具可比較公開Reader與私有候選前3筆SOS核心來源，非全庫/完整處理歷史比較|
|純計數|正式supply_items=18、sos_events=0；未下載或保存正式居民資料。18份品項不代表實體庫存已盤點|
|公開站|仍100% Reader revision00003-h4m；正式ruleset仍d385b20a-6b36-4ef4-984c-449b442cee6a|

本人最短操作，不需Codex Chrome，不要貼回帳密或Token：

```powershell
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
& 'C:\Python314\python.exe' .\admin_server\tool\step128_private_check.py
```

工具先用既有gcloud登入核對固定服務/revision、project/default、runtime/Writer及私有IAM/gate=false，再提示既有正式管理員Email及隱藏密碼；HTTPS cloudAuth由後端驗Firebase ID Token與admins。只在本次程序記憶體保留Token，不讀ADC/DPAPI/Chrome/公告私鑰，不寫任何憑證或結果檔，結束清除可控制參照。

以只有type、**沒有UID/品項/clientRequestId**的4個請求驗證403/PRODUCTION_WRITE_REVOKED，證明合法管理員在參數驗證前被gate阻擋。即使gate意外改變，缺少目標與操作ID也不能形成交易；這不是實際寫入或交易成功。另驗公告capability=false。來源在讀取期間不同會回STEP128_SOURCE_WINDOW_DIFFERENCE，不誤報通過；空資料只算可查。

預期STEP128_PRIVATE_ADMIN_CHECK_PASSED；只需回覆安全結果/錯誤碼。GCLOUD_READ_OR_AUTH_FAILED為CLI權限/登入不足；ADMIN_LOGIN_REJECTED為Auth/角色問題；GATE_FALSE_REQUIRED/CANDIDATE_*表示設定變動，停止，不自改權限。

若要由運維驗Writer鏈，最小待核准方案是：單一runtime SA上的臨時自訂角色，**只有iam.serviceAccounts.implicitDelegation**，只授目前運維身分；既有runtime→Reader/Writer綁定不變。只mint短期Token在記憶體、database GET及權限檢查，完成即移除臨時綁定。不授Owner/Editor或project-wide TokenCreator；本輪未建立。委派鏈證據仍應區分容器真正執行證據。[官方委派權限](https://docs.cloud.google.com/iam/docs/service-account-permissions)、[多段委派](https://docs.cloud.google.com/iam/docs/create-short-lived-credentials-delegated)。

## B Android Seed 已由程式與Emulator回答

最新main仍`fa03aea4cf81e1387b71b9848d83d20805f39bf1`，提交2026-11-30T15:24:51Z；本輪取得單一supply_screen檔案，與既有來源相同。

- [`initState` :62–71](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/flutter_ui/lib/screens/supply_screen.dart#L62)：呼叫_loadUser、_initSupplyItems、_watchConnectivity，不等待Seed才允許進頁。
- [`_initSupplyItems` :94–120](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/flutter_ui/lib/screens/supply_screen.dart#L94)：limit(1)查型錄，只在空集合batch.set(kSeedItems)；讀/commit有8秒timeout；所有錯誤catch/debugPrint後，仍掛orderBy(category).snapshots。快照與onError均結束loading；但listener讀錯目前只debugPrint，畫面空資料/錯誤區分不足。
- [`_submitRequest` :145、`_submitPledge` :174](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/flutter_ui/lib/screens/supply_screen.dart#L145)：依選定品項及_currentUser登記，只increment申請/承諾累計，不依賴Seed成功旗標、不改inventoryQty；BLE與雲端路徑分開。
- 18筆既存型錄：不執行Seed，正常監聽並可申請/捐贈。Emulator證明兩種原子登記成功、inventoryQty不變。
- 空型錄：Seed被新Rules拒絕，catch後仍可讀空型錄；沒有品項可選，需管理中心先建，不可開回居民庫存寫權。

本輪是Emulator REST重現控制流程，**不是Android Firebase plugin/UI真機測試**。Seed本身不再是未知程式阻礙，仍等組員確認對應APK實機。最小建議：停用client Seed寫入、保留監聽，listener錯誤獨立提示；不要求新功能或欄位，不修改其他組repository。

## C 混合來源限制與本輪新發現

觸發條件：健康文件UUID有效；sos_events/{UUID}存在，reporterUid等於健康文件UID、sosEventId完全相同、schema/status/version有效；且effectiveSource=sos。canonical撤回但有獨立健康處理時，可能仍是effectiveSource=health，不必然走canonical。

證據：`health_handling_service.dart` link/linkedState :68–118、effective :134–165；`live_readonly_ui.dart` project :103–145；`EmergencyViewModel.transition`與`emergency_page.dart` :574–584。

|案件|業務另放行後|
|---|---|
|有效Android健康SOS、無canonical有效連結、無lifecycleReview|pending可開始、processing可完成；交易驗revision/版本/角色，原手機欄位不改|
|已驗簽Mesh、requiresAssistance=true、snapshotKey有效|依快照開始/完成，不是完整SOS lifecycle；新快照不繼承舊完成|
|effectiveSource=sos的混合案件|緊急事件快照入口handlingSupported=false，可讀共享狀態/歷史|
|來源不可靠、競爭更新、完成後revision改變待核對|不可因想啟用按鈕而放寬；撤回sos=false移出有效求救，不等於獲救|

**修正STEP12.7廣義描述：不是所有入口均已封鎖混合寫入。** `HealthAssistance.act` :123–150仍可對linked資料呼叫canonical API；`SosEventService.transition`只原子驗canonical，不在同一交易驗健康revision。gate開啟且DEPLOYMENT_SOS_WRITES=true時仍有跨入口競爭邊界。目前正式canonical為0，Android main不寫該集合，不影響現存主要Demo；但0筆不是永久安全防護。

最小安全替代（提案、未部署）：下一輪令`DEPLOYMENT_SOS_WRITES=false`，HEALTH/SUPPLY保留true。後端dispatch全入口拒絕canonical開始/完成，原健康快照及Mesh操作不受影響。配置解析測試通過；不需改UI/重建Linux，但需要另核准候選env revision及驗證。健康詳情對linked案件仍可能顯示操作，後端會403，不能稱完整支援。

若要支援混合寫入，必須同一交易讀健康與canonical，驗UUID+UID、reportRevision、仍SOS、canonical active及expectedVersion，綁定冪等/稽核，只改管理handling/actions。需共用交易guard/allowlist與並行/回滾測試、新映像；不能只事前GET。依指令先列方案，待真機後決定，本輪不實作。

## D 公告：可強制一致性，不能識別客戶端品牌

- 正式管理端公告flag/capability停用；正式production-notice文件目前**不存在**，notice候選Rules未部署。舊Rules不讀新gate，因此管理端停用**不等於從Firestore阻止所有舊Python工具發布**。本輪無發送。
- 最新main Python工具與既有向量參考檔案相同。以合成key驗候選Rules：正常broadcast/targeted pair為200；舊工具缺鎖更正403；相容Python與Flutter並行只有一方成功，原子性保留。
- 日後另核准的成對Rules＋create-only取代鎖＋公告gate能技術拒絕缺鎖更正/撤回、單獨wire/record、覆寫及部分建立；正常且相容的Python pair仍可能發布成功。
- 相同管理員Token及合法請求不能讓Rules證明「Flutter而非Python」；client='flutter'字串或口頭約定不算控制。嚴格排除Python需另設可信身份/發布邊界，超出本輪，不能以SA繞過。
- 最小可行策略是接受所有工具共同受相同Rules一致性限制，由本人操作Flutter；舊Python不安全更正/撤回在Rules層拒絕，更新後同樣安全。若要求絕對排除Python正常發布，仍是阻礙。

精確修改見step126_python_handoff.md；新APK/keyId01信任、手機解密/回條仍待真機。正式私鑰未接觸，公告不隨業務Writer放行。

## E 展示管理員Console最短步驟（僅提供，不執行）

1. 本人先確認可掌管的Email。Firebase Console選**bitchat-android-disaster-app** → Authentication → Users → Add user；本人設定獨立密碼，不回傳代理、不重設既有帳號。[官方建立方式](https://firebase.google.com/docs/auth/web/manage-users)
2. 從該帳號詳細資料複製Firebase UID；不是Email、SQLite ID或Handle。
3. Firestore確認**(default)** → admins → Add document，Document ID貼UID。最小可用空文件；若Console要求欄位，可填displayName（string）=展示管理員，僅辨識用途，不是新增權限契約。不建admin_roles、不改SA IAM/Rules。
4. 現行正式契約是admins/{uid}**存在即授權**，role/enabled不是限制條件；enabled=false不足撤權。此為正式管理員資格，需持有人確認；業務/公告仍受gate。需要撤權由持有人處理該文件，不刪其他管理員。
5. 本人於主站正常登入/登出，只回報成功/錯誤碼。Email未確認前不建立帳號或文件。

## 結果與放行條件

Emulator/Flutter **3通過**（Seed兩案例、Python/Flutter公告相容並行一案例）；Python工具Mock **8通過**；Dart配置 **1通過**，均0失敗/跳過。沒有實際執行正式登入、Writer存取或Android/BLE，未重跑大型回歸/建置。新增檢查工具與測試的format/analyze/diff結果見本機step128收據。

仍需：本人一次私有管理員檢查、Writer委派/實際存取證據、關閉canonical寫入配置或原子guard、APK確認及業務Rules放行。公告另需候選Rules/gate與工具相容性策略、新APK及手機驗收。不能無條件開公開Writer；本輪完成後停止。


## STEP12.9 本人實測補登

下列本人回報覆蓋上文「待本人驗證」狀態；不要求重跑/重登。原腳本固定舊候選btq，保留為歷史工具，勿用於新revision。

```json
{
  "status": "STEP128_PRIVATE_ADMIN_CHECK_PASSED",
  "project": "bitchat-android-disaster-app",
  "authenticatedRead": true,
  "sourceParity": true,
  "sourceScope": "first_3_current_snapshots",
  "queryCoverage": "no_data",
  "gateBeforeArgumentValidationDenied": 4,
  "noticeEnabled": false,
  "businessDataWrites": 0,
  "writerImpersonationVerified": false
}
```

這證實舊候選合法管理員讀取及前置gate拒絕；來源比對為前3筆且無資料，不等於真實案件完整覆蓋。當時Writer未驗證的false保留原意；STEP12.9另由新候選runtime啟動收據證實實際Writer代入及控制文件讀取，見step129_acceptance.md。
