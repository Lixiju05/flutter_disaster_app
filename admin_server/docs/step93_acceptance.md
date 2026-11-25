# STEP 9.3 驗收紀錄（2026-11-25）

工作樹 `C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117`，分支 `integration/firestore-health-sos-readonly-20261117`。已先讀根目錄AGENTS.md；保留既有未提交修改。只有本機Emulator、puli-demo與8086/8091；自動化測試另使用既有隔離(default)/合成SQLite，未碰正式SQLite。沒有修改其他Repository、正式/staging Firebase、IAM/Rules/索引或8085；沒有Commit/Push/Merge/Reset。

## 已完成

| 項目 | 結果 |
|---|---|
| 契約核對 | 重新取得居民main及四個功能分支；依main實際序列化，未憑APK或分支名稱猜測 |
| 健康分類 | main確實有未宣告（只限SOS）；與缺資料/未知分開。修正owned埔里Seed的矛盾組合 |
| 用詞與日期 | 管理端介面改用用戶/求助者/UID/個人救難總覽；主要詳情、歷史、列表統一台灣UTC+8顯示，不改原始時間 |
| 指揮中心 | 四卡維持全庫機制；右側災情資訊分緊急事件、健康、待處理；移除地圖下大型重複摘要，保留吉祥物與Sidebar |
| 地圖互動 | SOS仍圓形SOS紅/橘；傷患醫療十字。以畫面像素距離提供重疊選擇，縮放後重新分組；選擇後顯示原始GPS，不改座標 |
| 地圖詳情 | SOS/健康選取可切換右側；健康顯示時間、描述、協助進度及已知互助者。無GPS仍納入適用統計及清單 |
| 物資申請 | A模式保留；從申請直接確認實際出庫，顯示累計/剩餘，版本、冪等、原子庫存與異動紀錄；未全數發放結案需再次提示 |
| 捐贈 | 一筆一次實收確認，承諾與實收分開；收貨/庫存/異動原子交易；用戶delivered不加庫存 |
| 物資UI | 表格卡片滿版寬度、橫向捲動、彩色標籤、搜尋、刷新/分頁；出庫/收貨後重新載入表格與庫存 |
| 健康協助 | pending→processing→completed，備註/管理員UID/時間/歷史；按回報revision隔離。更新健康不覆寫舊紀錄，完成不改傷勢 |
| SOS關聯 | 只認同文件ID+UID+合法SOS Schema；共用SOS進度，不另開矛盾健康流程；SOS詳情新增既有操作歷史查閱 |
| 社區互助 | 唯讀health_reports.taskStatus/helperId，按UID查協助者；沒有捏造時間或BLE同步，沒有義工註冊/分派 |
| 救難管理 | 只列有回報/申請的用戶，跨頁UID去重；個人總覽與功能跳轉，不再內嵌完整管理頁。協助總覽為唯讀，操作留在對應功能 |
| 相容性 | SQLite API保留；正式Writer仍停用；原通知、SOS交易、收貨與獨立出庫保留，無跨中心/義工/配送追蹤新增 |

契約完整證據：[step93_contract_audit.md](step93_contract_audit.md)。API與Schema：[step93_api_contract.md](step93_api_contract.md)。

## 真實本機瀏覽器交易證據

以下是Emulator合成資料，不是居民手機傳送或真實救援/配送：

| 操作 | 飲水庫存 | 已關聯出庫 / 剩餘 |
|---|---:|---|
| 驗收前 | 82 | 0 / 2 |
| 瀏覽器開始處理 | 82 | 0 / 2 |
| 瀏覽器確認實際出庫2瓶 | 80 | 2 / 0 |
| 瀏覽器完成處理 | 80 | 2 / 0 |
| 瀏覽器捐贈實收3瓶 | 83 | 2 / 0 |

使用create-only的 `puli-step93-request` 與 `puli-step93-pledge`；Seed只新增登記與累計申請/承諾，不增加可用庫存。實際交易後來源申請仍pending、捐贈仍delivered，管理端completed/received獨立保存。API查到出庫(-2,82→80)及收貨(+3,80→83)各一筆可信關聯異動。完成後後端曾重啟/測試切換再還原，資料仍保留。

另從瀏覽器操作一位無關聯SOS的合成輕傷用戶：開始/完成後管理進度completed、version=2、歷史2筆皆有管理員UID及時間；原傷勢仍輕傷。沒有將完成處理改成安全，也未修改互助者taskStatus。

匿名化結果：[step93_browser_transactions.json](step93_browser_transactions.json)。

## 最終統計快照

- 用戶18、SOS求救中5、傷患9、待處理物資申請6、待收貨捐贈3。
- 健康安全8、輕傷6、重傷3、SOS未宣告1、缺資料/未知0。
- 數字會隨管理員操作改變，不是UI常數；SOS仍包含缺GPS案件。
- 統計為專案完整資料，不宣稱為埔里即時人口。地圖僅已載入的有效回報位置。

## 測試與分析

- 完整後端 **686項通過**，含Mock、Auth/Firestore Emulator、隔離SQLite及既有staging工具的本機橋接（無真實雲端操作）。
- 完整Flutter **86項通過**，包含明確啟用的本機Auth/HTTP/Firestore整合測試，沒有略過該測試。
- 最後物資操作文案與唯讀總覽相關回歸 **22項通過**。
- 後端analyze：0 error、0 warning、46 info。
- Flutter analyze：0 error；warning/info詳見本頁末尾最終檢查摘要。保留舊相容功能的未使用宣告與樣式info，未為清警告刪功能。
- git diff --check與新增文件格式檢查結果見最終摘要。
- 八大頁面×1280×720、1366×768、1920×1080，共24組Browser驗收；最後摘要/截圖於文件末尾。

### 測試期間發現並修正

- 舊測試仍期待居民/未宣告與未知混合文案；已依新需求更新測試，保留「未宣告+sos=false應待確認」情境。
- 新搜尋欄位令原收貨Widget測試同時找到兩個TextField，改鎖定Dialog欄位，不改收貨業務邏輯。
- 健康進度不完整回應會空值錯誤：新增回應型態檢查與明確錯誤，未假裝pending成功。
- Store歷史/救難列表白名單漏讀集合，已補固定已核准集合並增真實Emulator查閱測試。
- 關聯SOS原始Timestamp不能直接JSON：改為欄位白名單與UTC時間，增序列化回歸。
- 新關聯出庫讀取與舊staging manifest範圍衝突：採opt-in SUPPLY_REQUEST_ISSUES_ENABLED，不擴大舊staging白名單。
- 本輪Emulator案例漏SOS schemaVersion造成共用測試列表409：補完整合法案例與SosEvent驗證；只修復2份本輪自建(default)合成文件，不刪資料、不改puli-demo。完整HTTP測試已重新通過。
- 標記初版僅依座標小格分組，低縮放仍重疊；改按畫面60px分組，保留各原始座標與選擇清單。

## 仍未完成／正式限制

1. **可信避難座標來源仍缺**。居民端只是外部防空避難WebView；圖層/選取/解析保留，沒有造假場所。需App/管理端組提供可信結構化資料、服務範圍、更新時間及授權。
2. **居民main尚未直接寫sos_events**。目前SOS新事件與健康處理的正式跨端穩定ID、撤回/重送、進度回讀，仍需App與通訊組落實；沒有宣稱手機端到端完成。
3. **互助歷史時間與BLE本機進度未同步**。只顯示雲端確實存在的taskStatus/helperId；不能以位置/名字猜測離線人員。
4. **通知手機實收未驗收**。原管理端published與持久化保留，但Android簽章wire、指定通知加密、FCM/DTN送達及已讀未完成，不把發布當送達。
5. **正式IAM/Rules/索引與資料來源權責未驗收**。新health_report_handling/operations與supply_request_issues需正式Writer、居民拒寫與讀取政策；居民端型錄庫存可寫規則需跨組審查。本輪沒有部署或放寬。
6. **歷史獨立出庫無法自動歸屬申請**。累計只計精確關聯紀錄，不憑同物資/姓名/時間自動配對；不得據此宣稱歷史已全數發放。
7. 救難清單/個人詳情為有界來源頁及同UID關聯，還有游標時需繼續；不是一次取盡所有歷史。健康revision與GPS patch時間語意見API文件。

## 啟動與登入（PowerShell 5.1）

目前保留服務可直接開 **http://127.0.0.1:8091**。若仍開舊畫面，重新整理並重新登入。以下供重新開機後啟動；已占用Port時腳本拒絕，不會停止未知程序。

Emulator視窗（只在9098/9099尚未執行時）：

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
& "$env:APPDATA/npm/firebase.cmd" emulators:start --only auth,firestore --project demo-hucares-sos --config admin_server/test/emulator/firebase_business.json
```

Seed及後端視窗：

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Seed -AskPassword
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Backend
```

Flutter視窗：

```powershell
Set-Location 'C:/Users/User/AppData/Local/Temp/hucares-firestore-reports-20261117'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ./tool/start_step91_local.ps1 -Mode Flutter
```

帳號 `puli.admin@example.invalid`。既有Seed重跑不重設密碼或案件；首次可安全輸入密碼，已有DPAPI憑證則沿用。需要目前隨機密碼時僅複製剪貼簿，不列印：

```powershell
$c = Import-Clixml -LiteralPath "$env:TEMP/hucares-puli-demo/credential.dpapi.xml"
Set-Clipboard -Value $c.GetNetworkCredential().Password
Remove-Variable c
# 登入後清空剪貼簿：Set-Clipboard -Value ''
```

腳本固定本機Project/Database/Endpoint；全域READ_ONLY=true、Writer=false、NOTIFICATIONS_ENABLED=false。HEALTH_HANDLING_ENABLED與SUPPLY_REQUEST_ISSUES_ENABLED只在本機明確開啟，不能藉此啟用正式雲端。Seed的兩筆驗收紀錄create-only，重跑不還原已完成狀態或重複加計庫存。

## 總審截圖建議

- 指揮中心：四張真實統計卡、SOS/醫療十字分群、右側三種災情資訊；選取健康回報展示時間/描述/唯讀進度。
- 救難管理：有回報清單及個人總覽、已知互助者、前往專責功能；不要把所有註冊用戶說成受災者。
- 健康回報：安全/輕傷/重傷/未宣告SOS分開；詳情顯示健康狀態仍輕傷，但管理協助已完成與歷史。
- 物資申請：puli-step93-request已發2/剩餘0/已完成；庫存飲水83；捐贈實收3與承諾3及紀錄。
- 用戶管理：遮罩電話、緊急聯絡資訊、精確搜尋與分頁。
- 緊急事件：缺GPS案件仍在清單、用戶求救與中心處理獨立、SOS歷史。
- 通知：發布與持久化紀錄及未宣稱送達；災害資訊保留既有獨立頁面。

檔案清單及畫面於最終摘要附上。所有截圖均為合成展示資料，不是實際居民或實際手機求救證據。


## 最終檢查摘要

- 完整後端：686通過，最終日誌Windows TEMP/step93-backend-acceptance.log；後端analyze為0 error／0 warning／46 info。
- 完整Flutter：86通過（TEMP/step93-flutter-verified-final.log）。最後地圖詳情切換/唯讀總覽/物資文案相關回歸另23通過（TEMP/step93-map-final-regression.log，含新增避難資訊切換Widget案例）。
- 最近一次完整Flutter analyze：0 error／22 warning／215 info（TEMP/step93-final-flutter-analyze.log）。最後全螢幕地圖補充後的analyze重跑權限請求被拒絕，未繞過或重新要求，因此**不宣稱最後補充已重跑靜態分析**；相關Widget測試有執行，瀏覽器補驗見下方。warning主要包含保留中的舊相容函式/元件未使用，info含格式風格，未任意刪除功能。
- 24組Browser頁面/尺寸檢查全部開啟，RenderFlex Overflow=0：[匿名摘要](step93_browser_summary.json)。此為主要頁面與必要互動驗收，不是所有可能視窗/對話框狀態的數學保證。
- 後端完整測試期間與Flutter HTTP fixture短暫使用既有(default)隔離測試入口；均還原puli-demo，沒有清空展示資料。8085從未操作。
- git diff --check通過，只有既有LF/CRLF提示；沒有暫存、Commit或Push。

### 已保存畫面

皆為本機合成資料，不是居民端真機或雲端證據：

- [指揮中心1920×1080](step93_screenshots/dashboard-1920.png)
- [健康回報1366×768](step93_screenshots/health-1366.png)
- [救難管理1920×1080](step93_screenshots/rescue-1920.png)
- [庫存管理1366×768](step93_screenshots/inventory-1366.png)

另可按前述截圖建議開啟申請/收貨/健康詳情；目前合成驗收案件已完成，不會在重跑Seed時被重設，請勿將已完成展示紀錄說成新的真實救援。

範例JSON：[step93_mock_responses.json](step93_mock_responses.json)，只供文件/測試，不作前端fallback。修改檔案：[step93_modified_files.json](step93_modified_files.json)。


### 最後互動補驗

- 已在重新載入的最終8091，實際點擊全螢幕、重疊13筆回報選擇清單、同一用戶的健康標記；彈出健康詳情成功，顯示台灣時間、原GPS、描述、已關聯SOS處理進度、已知協助者。沒有寫入或更改SOS/健康狀態，console觀察期間未出現Overflow。
- [全螢幕健康詳情截圖](step93_screenshots/fullscreen-health.png)。指揮中心與救難總覽只讀，不重複提供案件處理操作；健康回報/緊急事件頁保留操作。
- 避難資訊切換僅Widget Mock驗證；實際可信避難資料仍未提供，不宣稱真實避難標記已載入。
- 最新版本的最後補充未再跑analyze（權限請求被拒絕）；實際Flutter Web編譯/開啟與23項相關測試已完成。使用者若要重跑，可於本工作樹手動執行 flutter analyze --no-pub。

最終Port檢查：8086、8091、9098、9099均監聽127.0.0.1；Chrome已回到登入後指揮中心。檔案清單49份均存在，JSON合法，新增/修改文件另查無尾端空白。未暫存任何內容。


最後統計邊界補驗：未宣告的Aggregation條件已明確要求status=未宣告且sos=true，不把未宣告+sos=false當成用戶聲明。已增加布林型別查詢回歸，8項通過；同一條件在puli-demo唯讀Aggregation實際回HTTP200/count=1，沒有寫入。完整後端686項是此最後條件補充前的整套結果，補充後執行相關8項，未再重跑整套或宣稱已重跑analyze；8086已核對程序並載入補充條件。

## STEP 9.4 後續靜態分析補驗（2026-11-25）

本輪已重新執行先前未完成的分析：後端0 error／0 warning／46 info；Flutter0 error／22 warning／222 info。詳見[STEP9.4驗收](step94_acceptance.md)。前文保留原本當時的測試與權限狀態，不以後續結果改寫歷史證據。
