# STEP 9.4 管理端 UI 最終調整驗收

日期：2026-11-25。工作樹 `C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117`，分支 `integration/firestore-health-sos-readonly-20261117`。保留 STEP 9～9.3 的未提交修改；未暫存、Commit、Push、Merge、Reset。

## 範圍與結果

僅使用本機 Auth 9098、Firestore 9099，專案 `demo-hucares-sos`、展示資料庫 `puli-demo`、後端 8086、Flutter Web 8091。沒有操作正式／staging Firebase、SQLite、Rules、IAM、8085 或其他工作樹。沒有修改後端 API、Schema 或交易；這輪沒有建立額外業務模組。

| 項目 | 實際完成 |
| --- | --- |
| 健康列表 | 與緊急事件共用按鈕樣式，待處理「詳情／開始處理」、處理中「詳情／完成」、已完成只有詳情；彩色進度標籤與操作靠右排列。安全、撤回及不適用資料不提供處理操作；進度讀取失敗不提供假按鈕。 |
| 健康詳情 | 協助進度、社區互助、處理時間、備註、操作紀錄分成卡片；欄位與值留間距，管理員 UID 放在各筆歷史中。保留可捲動內容、關閉與處理操作。 |
| 關聯 SOS | 列表與詳情均沿用原 SOS 的 expectedVersion/clientRequestId；讀取原 getSosEventActions，不建立獨立健康處理紀錄。成功或 409 後重查，並觸發指揮中心重新載入。未知結果重試保留原請求 ID。 |
| 物資申請 | 白色圓角容器、標題及筆數、搜尋／狀態篩選／重新整理、交錯列、清楚欄位標籤、彩色狀態與右側按鈕；保留分頁與空白／錯誤狀態。 |
| 捐贈 | 保留捐贈者、物資、承諾數量、實收數量、居民與中心收貨狀態；可確認實收。居民 delivered 顯示「用戶已送出」，不再與「已收貨」同列時仍寫待中心驗收。 |
| 庫存 | 保留原庫存表格、補貨／獨立出庫／異動紀錄，出庫按鈕統一「確認出庫」；歷史改用資訊卡片。預留欄標題改為「預留量」，未增添預留功能。 |
| 指揮中心 | 移除右側健康頁籤重複純文字分類統計；保留四張卡、綜合地圖、圖層、災情詳情與待處理摘要。健康回報本頁統計未刪除。 |
| 吉祥物 | 沿用原圖片與浮動動畫，移出主要捲動區，改由 AdminViewport 固定在右下方預留區；720/768 高度使用 80px 區域，1080 使用 104px。內容區不與吉祥物重疊，Dialog 仍位於上層。 |

搜尋提示明示只搜尋已載入資料，下一頁仍可繼續載入；未把畫面筆數當全庫統計。原 A 模式、申請關聯出庫、獨立出庫、確認收貨交易及資料語意全部保留。開始／完成處理不會自動出庫、不改居民狀態。

## 實際瀏覽器／Emulator 證據

以下均為合成居民及本機操作，不是 Android 手機或雲端驗收：

- 許家豪：直接從健康列表開始、完成，最後 version=2、兩筆健康操作歷史，健康狀態仍為輕傷。
- 李承恩：從健康列表開始、完成已關聯的 SOS；健康與緊急事件頁一致顯示已完成；SOS 操作兩筆、獨立健康紀錄零筆。指揮中心隨重查顯示 3 件求救中，健康分類仍是 18 筆（安全8、輕傷6、重傷3、未宣告SOS1）。
- `puli-request-6`：確認出庫3張睡墊，庫存12→9；再完成申請，仍9，居民 pending 未改，累計出庫3／剩餘0，版本正常更新。
- `puli-pledge-6`：承諾4張，管理員實收3張，庫存9→12；原 delivered、承諾4未改。異動紀錄只有出庫−3及收貨+3各一筆。
- 三尺寸1280×720、1366×768、1920×1080，八頁共24次開啟，均無捕捉到的 RenderFlex/overflow 訊息；頁面包含指揮中心、災害資訊、緊急事件、救難管理、物資、健康、用戶、通知。此結果是本次已操作內容，並非所有資料及任意縮放的保證。
- 詳情已實際捲動至處理時間、備註、操作紀錄；關閉按鈕仍固定可見。最後強制重新載入前端，確認新「預留量」等文字已套用；初載中文字型／圖片可能短暫延遲，載入後擷取。

紀錄：[交易摘要](step94_browser_transactions.json)、[24次尺寸檢查](step94_browser_summary.json)。本機操作保留供展示，不重設為待處理；重跑 Seed 不代表新的真實救援。

## 測試與靜態分析

| 實際執行 | 結果 |
| --- | --- |
| 完整 Flutter，含 STEP9_LOCAL_EMULATOR_TEST=true 的真實本機 HTTP 測試 | 99通過、0失敗、無略過；含新增12項 STEP9.4 測試。 |
| 最後捐贈文案調整後的 step94_ui_test、step93_ui_test、step9_api_test | 35通過；未再把先前整套99項說成文案調整後又重跑。 |
| 後端相關回歸：step93_workflows、step93_emulator、step92_admin_overview、supply_pledge_receipt、firestore_supply_handling、sos_event_service、step91_notifications | 79通過。沒有改後端，未重跑整套686項，也未聲稱本輪已跑完整後端。 |
| Flutter analyze --no-pub（最後文案後） | 0 error、22 warning、222 info；包含既有警告及程式風格提示，不宣稱零問題。 |
| 後端 dart analyze | 0 error、0 warning、46 info；已補驗STEP9.3最後統計條件修改。 |
| dart format（本輪檔案）、git diff --check | 已執行；diff檢查通過，Git另有既有LF/CRLF提示。 |

新增測試覆蓋：固定吉祥物與捲動內容幾何不重疊（含360px）；健康各狀態按鈕、撤回、安全限制；關聯SOS版本與同ID重試；成功回呼；360px捐贈卡片的承諾／實收與分頁。既有測試只更新對應UI文案與元件斷言，保留交易、冪等、版本、權限及來源隔離斷言。

完整 Flutter HTTP 測試短暫使用原有 `(default)` 隔離fixture後端；finally恢復puli-demo，沒有清空展示資料。只在核對程序來源後更新本工作樹8086／8091，未操作8085。

## 截圖（全部為本機合成展示）

- [健康列表](step94_screenshots/health-list.png)
- [健康詳情](step94_screenshots/health-detail.png)、[時間與操作紀錄](step94_screenshots/health-detail-history.png)
- [物資申請](step94_screenshots/supply-requests.png)
- [捐贈登記](step94_screenshots/supply-pledges.png)
- [指揮中心](step94_screenshots/dashboard.png)
- [庫存管理](step94_screenshots/inventory.png)

## 使用方式

目前服務保留；直接開啟 http://127.0.0.1:8091 ，帳號 `puli.admin@example.invalid`。密碼不寫入文件或終端輸出。若不知道先前的本機展示密碼，可在同一Windows使用者的PowerShell私下複製受DPAPI保護的展示密碼，貼入登入畫面後清除剪貼簿：

```powershell
$c = Import-Clixml -LiteralPath "$env:TEMP\hucares-puli-demo\credential.dpapi.xml"
Set-Clipboard -Value $c.GetNetworkCredential().Password
Remove-Variable c
# 貼入本機登入畫面後執行：
Set-Clipboard -Value ''
```

只有服務未執行時才使用下列啟動命令；腳本遇到已佔用Port會停止，不會自行結束未知程序。每段使用不同PowerShell視窗。

```powershell
Set-Location -LiteralPath 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
# 若兩個Emulator都未啟動，另開視窗執行；勿重複啟動：
firebase emulators:start --project demo-hucares-sos --only auth,firestore --config admin_server/test/emulator/firebase_business.json
```

```powershell
Set-Location -LiteralPath 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
# 只在需要補建既有合成資料時使用；不會作為前端fallback：
.\tool\start_step91_local.ps1 -Mode Seed
.\tool\start_step91_local.ps1 -Mode Backend
```

```powershell
Set-Location -LiteralPath 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
.\tool\start_step91_local.ps1 -Mode Flutter
```

以上腳本固定本機專案／資料庫，設定API_BASE_URL=http://127.0.0.1:8086。既有Emulator仍在運作時不必重啟；不要為了重跑測試刪除puli-demo。

## 修改範圍與未完成事項

本輪程式／測試清單見 [step94_modified_files.json](step94_modified_files.json)。清單不代表工作樹僅有這些修改；原STEP9以前全部未提交檔案均保留。使用共用按鈕元件的是緊急事件、健康、物資，不重新設計組員版型。

沒有新增API、資料庫欄位或Firebase設定。Android新送／更新／撤回SOS、通知簽章／指定加密／實機接收與DTN仍非本輪完成項目；發布成功不代表手機收到。可信避難場所資料來源仍待提供，本輪不補假標記。既有22個Flutter警告及風格info未為消除提示而大幅重構。未承諾未操作的所有Dialog／無界限字級及極小桌面尺寸均無溢出。
