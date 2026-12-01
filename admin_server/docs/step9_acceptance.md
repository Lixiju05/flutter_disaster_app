# STEP 9 管理端 UI 本機整合驗收

## 範圍與環境

- 工作樹：`C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117`。
- 分支：`integration/firestore-health-sos-readonly-20261117`；既有後端未提交修改保留，沒有 Commit／Push／Merge。
- UI 版型基準：`integration/ui-polish-merge / 9dc536a37b418a158c1b865eb0597742981fd504`，僅逐檔取 UI；沒有搬入該分支舊後端、資料庫或拍攝修改。
- 只用 `demo-hucares-sos`，Auth9098、Firestore9099、隔離後端8086、Flutter Web8091，皆127.0.0.1。沒有 SQLite 初始化、ADC 或雲端 fallback。
- 本輪沒有操作正式／staging Firebase、Rules、IAM、索引、居民端、拍攝工作樹或8085。

## 實作結果

| 模組 | 本輪實際串接 |
|---|---|
|登入|保留登入版型；本機 Firebase Auth Email/Password → ID Token → 後端 login；每次 Bearer、角色重查；記憶體 refresh token、到期前合併更新、401登出、登出清除資料。不使用離線登入／假資料。頁面重載需重新登入|
|指揮中心|保留 Sidebar／地圖／吉祥物／卡片／獨立 _DisasterInfoPage；getFirestoreDashboard 的全庫 SOS 統計；使用者／物資沒有全庫計數 API，卡片標示詳見列表，不編造總數。地圖僅已載入有效GPS，未知GPS仍進清單與全庫統計|
|SOS|sos_events 列表／詳情／操作歷史、開始／完成處理；版本及 UUID 冪等；居民 active/withdrawn 與管理 pending/processing/completed 分開；後端失敗顯示錯誤、保留重試 ID。前景30秒輪詢不是即時推播|
|使用者|getFirebaseUsers/detail、全庫精確 name/area 搜尋、上游游標上一／下一頁；聯絡資訊僅後端授權欄位；未回傳醫療／緊急聯絡人不補造|
|健康|getFirebaseHealthReports/detail，nullable狀態／時間／GPS，列表續頁、刷新及已載入頁篩選；不改 taskStatus／健康狀態，不把健康紅色等同 SOS 案件|
|物資|Firestore庫存、累加入庫、新增、獨立出庫、異動歷史；居民需求 A 模式開始／完成及歷史；居民 status 與 totalRequestedQty 不被處理動作改寫|
|捐贈|原 supply_pledges.qty/status 唯讀；管理員確認實收數量後，同一交易建立獨立收貨紀錄、加 inventoryQty、存異動。一次驗收、冪等與版本防重複。詳見 supply_pledge_receipt_api.md|
|通知|保留組員通知頁與既有契約，統一 Bearer；本機 Firebase業務入口尚未提供通知，顯示不可用並禁送，不新增成功紀錄、不宣稱送達或已讀|
|舊功能|新導覽不掛義工／跨中心調度／配送追蹤；不再掛舊批次預留、舊出庫／配送完成按鈕。舊 SQLite API／歷史與未導覽程式碼保留，不刪表|

所有來源頁計數標示已載入／本頁；只有 Dashboard 明確標示的 SOS aggregation 是全庫。查詢失敗不當成0，不回退 Seed。地圖中心及行政區參考範圍不是居民位置。時間由 UTC API 轉為瀏覽器本地時間；詳情部分操作歷史保留原 ISO8601時區字串。

### 必要修正與測試發現

1. Emulator 的 listDocuments 在顯式 `__name__ asc` 加 pageToken 時回500。只在 Emulator 使用同樣的預設文件名稱順序，正式雲端查詢保持顯式排序；Mock及真實本機分頁測試驗證。
2. 實際出庫 Dialog 原本在退出動畫尚未結束就 dispose controller，且 pop 後重建 Dialog；瀏覽器發現 framework assertion。改為 DialogRoute.completed 後釋放，避免已關閉 Dialog 的 setState，新增完整頁面出庫 Widget regression。
3. 遲到庫存／使用者查詢不覆蓋較新的刷新。未確認寫入保留 clientRequestId，不允許以同一未確認庫存操作偷偷換數量；SUPPLY_RETRY_REQUIRED 保留 ID。
4. 單中心同品項的認證交易競爭：原線性退避總等待太短，可能在勝出交易完成角色查核前耗盡。保留5次嘗試、retryTransaction優先序及錯誤拒絕，改為有限指數退避＋jitter；永久衝突仍明確409，不跳過測試。
5. 舊SQLite重啟驗收一個案例內重啟4次，每次已有30秒 readiness上限，整案原也只有30秒。只將該案例外層改為有限3分鐘，保留各次啟動上限；不是延長正式API或忽略交易錯誤。
6. 舊計數器樣板測試換成真實登入畫面測試。兩個既有 sample/helper 檔補合法空 main，**不把空 main 計為測試案例或業務驗證**。

## 已執行的瀏覽器操作

使用新 profile 的獨立 headless Chrome，未操作原本 Chrome。

- 實際登入及 CORS/Bearer；使用者列表／下一頁；健康列表；SOS詳情／操作歷史／開始／完成。
- 物資 A 模式 pending→processing→completed，居民原狀態仍pending，庫存不變。
- 合成捐贈實收1，庫存5→6；中心收貨成功，原承諾／狀態不改；一次暫時認證失敗被擋下後，以原ID重試成功。
- 另按實際出庫1，SQLite未使用，Firestore庫存6→5；totalRequestedQty仍2。此操作曾暴露前述Dialog錯誤；修正後另以合成品項實際出庫，已確認正常返回列表，沒有紅畫面。
- 以上皆合成資料，不代表居民Android手機端到端、正式Auth或正式雲端UI驗收。

## 驗證結果

最終執行結果由本輪最後測試日誌填入下方；未跑的項目不記為成功。

- 完整後端：**652 項通過**（本機 Emulator 啟用，`dart test --concurrency=2`）。
- 完整 Flutter：**60 項通過**（含 `STEP9_LOCAL_EMULATOR_TEST=true` 的真實本機 HTTP 整合）。
- 針對競爭／角色／回滾：19項本機Auth／Firestore及REST測試通過；出庫生命週期、晚到回應、收貨與Token更新失敗已納入Flutter完整套件。
- 後端 analyze：0 error、0 warning，保留舊檔名 healthReport.dart 的 1 項 info。
- Flutter analyze：0 error，19 warning、147 info。包含保留舊功能未使用程式、命名及樣式；不把它們全部稱為原有警告，不為清警告大幅刪除相容程式。
- dart format 已執行於本次主要整合檔；git diff --check 通過。兩個空main/helper不算通過案例。
- PowerShell 5.1腳本實際Seed及啟動測試成功，僅本機；完整步驟見下方。

瀏覽器最後確認登出回到登入頁，受保護資料不再顯示；通知頁明確呈現 ROUTE_NOT_AVAILABLE，不假裝發送成功。

主要檔案清單：[step9_modified_files.json](step9_modified_files.json)。不將原有大量未提交後端檔案全數算成本輪新增修改。

## 可直接複製的 Windows PowerShell 5.1 啟動方式

目前服務已在執行時，直接開 http://127.0.0.1:8091，不要重複啟動。腳本會拒絕佔用中的8086／8091，不會停止既有服務。

**視窗一：僅在9098／9099尚未執行時**

```powershell
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
firebase.cmd emulators:start --only auth,firestore --project demo-hucares-sos --config admin_server/test/emulator/firebase_business.json
```

請看到9098與9099 ready；禁止使用正式專案設定。不要關閉已運作中的 Emulator，也不使用 import/export/cleanup。

**視窗二：建立自己知道密碼的本機合成管理員，再啟動8086（若已執行就只做Seed）**

```powershell
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\start_step9_local.ps1 -Mode Seed -AskPassword
# 記下輸出的 Login email；密碼是剛才安全輸入的值，不會印出。
# 如果8086已在執行，不要執行下面這一行：
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\start_step9_local.ps1 -Mode Backend
```

Seed只連127.0.0.1，建立唯一前綴合成資料及新Auth Emulator帳號／admin_roles；create-only，不覆寫、不清理現有資料。一次建立16份文件（14份合成範例＋管理角色＋另一筆有效GPS SOS）。只在本機加入5單位合成庫存供出庫；不建立雲端帳號。自選密碼至少6字元。

不帶AskPassword會產生安全亂數密碼，只以當前Windows帳號DPAPI保存於Repository外 `$env:TEMP\hucares-step9-local\credential.xml`；state.json包含合成帳號Email與前綴，沒有Token／明碼密碼。一般使用者視窗執行，勿啟用 PowerShell transcript 記錄秘密。SDK固定使用 `$env:USERPROFILE\Flutter\flutter`。

Backend腳本一次設定所有本機 flags；READY必須顯示 `sqlite=not_initialized`。FIREBASE_READ_ONLY=true、NOTIFICATIONS_ENABLED=false、FIRESTORE_WRITER_ENABLED=false；SOS/SUPPLY寫入僅在明確Emulator模式透過既有本機Store執行。沒有ADC連線或正式資料庫路徑。

**視窗三：Flutter（若8091已在執行，直接開網址）**

```powershell
Set-Location 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\start_step9_local.ps1 -Mode Flutter
```

```powershell
Start-Process 'http://127.0.0.1:8091'
```

等價Flutter指令：

```powershell
& "$env:USERPROFILE\Flutter\flutter\bin\flutter.bat" run --no-pub -d web-server --web-hostname 127.0.0.1 --web-port 8091 --dart-define=API_BASE_URL=http://127.0.0.1:8086 --dart-define=ADMIN_FIREBASE_PROJECT=demo-hucares-sos
```

登入輸入Seed輸出的合成Email＋自己安全輸入的密碼。測試操作：緊急事件→詳情／開始處理／完成；物資管理→物資需求→開始／完成（庫存不變）→庫存管理→實際出庫；捐贈登記→確認收貨→填實收量→查看庫存異動。

## 未完成／正式切換限制

- 居民Android新送SOS、補GPS、撤回、再求救及進度監聽尚未端到端驗證；不能把本機 sos_events 與既有 health_reports 最新狀態混合當同一案件。
- 本輪UI Auth明確只允許本機demo專案；正式Auth供應商、HTTPS API及部署設定需另行核准，不會自動切到正式／staging。
- 新收貨功能尚未核准雲端Writer／Rules驗收；居民不得寫管理端收貨／處理／異動資料，既有供應品項居民可寫權限需正式收斂。未部署Rules、IAM、索引。
- 通知Firebase業務模式未整合，地理編碼在本機業務入口沒有啟用；均不以Mock當成功。
- 使用者／健康敏感欄位未由API提供；不填造資料。捐贈分批收貨、退貨與補償不是本次功能。
- 舊義工／調度／配送UI程式及SQLite API為相容保留，已從新導覽停用；仍有相關未使用程式警告，不代表新模式可操作。


## STEP 9.1 後續更新

本頁保留 STEP 9 當時驗收紀錄；目前埔里展示、通知本機發布、啟動腳本及最新限制請以 [step91_acceptance.md](step91_acceptance.md) 與 [step91_notifications_integration.md](step91_notifications_integration.md) 為準。8086／8091目前使用獨立 puli-demo 本機資料庫。
