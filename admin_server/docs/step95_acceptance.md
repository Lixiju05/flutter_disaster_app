# STEP 9.5 管理端介面及流程驗收

本文件只記錄本輪實際執行證據。工作樹 `hucares-firestore-reports-20261117`，分支 `integration/firestore-health-sos-readonly-20261117`；保留前輪未提交修改，沒有 Commit、Push、Merge、Reset。僅操作本機 Auth 9098、Firestore 9099、`demo-hucares-sos / puli-demo`、8086與8091，未操作8085、正式或staging資料。

## 完成項目

| 範圍 | 本輪修改及驗證 |
|---|---|
| 原始吉祥物 | 9dc536a同一透明資源、height=210、right=12、bottom=0；僅指揮中心，移除全域預留底部，Dialog在上層。 |
| 災情地圖 | SOS圓形、輕重傷十字；有效SOS與有效傷患座標才標記。相同UID、相同GPS優先SOS且右欄保留健康資訊；不同位置／UID不合併。無GPS仍列入適用統計與清單。 |
| 右側資訊 | 分區卡片、狀態標籤、回報時間／來源、健康關聯、返回全部及前往對應功能頁面入口。入口導向功能頁，並非宣稱已自動開啟指定案件Dialog。 |
| 緊急事件 | 已撤回獨立分類與標籤，不再顯示待處理或處理操作。後端拒絕所有新撤回案件轉換，保留原handling及操作歷史。 |
| 健康回報 | 主要四卡：全部回報、重傷、輕傷、安全。SOS-only原始資料另有入口，未知資料另查；協助進度獨立篩選。有效進度由後端判定，安全無需求、共用已撤回SOS與獨立有效傷患流程分開。 |
| 救難管理 | 白／淺灰交錯、彩色頭像與健康／協助標籤、粗體姓名、詳情；同UID分頁資料合併已知欄位，保留來源分頁與載入更多。 |
| 物資及捐贈 | 共同統計卡、滿版搜尋、有效狀態篩選、彩色標籤。卡片明示已載入資料，非全庫。已收貨優先分類，不重複計待收貨；一次實收可少於承諾，不假造部分收貨跨端狀態。 |
| 庫存異動 | createdAt DESC、文件ID DESC，游標下捲載入、去重、重複游標及重複請求保護；顯示台灣時間、管理員與關聯申請／收貨。 |
| 申請完成 | 移除強制完成；交易內讀最新累計出庫，剩餘未零拒絕。開始及完成均不扣庫存；出庫獨立、可分次。舊完成但未全數出庫的歷史保留並警示，不補造交易。 |
| 用詞及留白 | 面向管理員用「用戶」、UID與台灣時間；短列表不再強迫填滿白色容器，移除吉祥物全域底部空白，保留捲動與分頁。 |

## 本機實際操作交易

來源：[去識別化本機交易收據](step95_browser_transactions.json)。數量為同一泡麵品項，未混加不同單位。

| 步驟 | 庫存 | 累計出庫／剩餘 | 處理狀態 |
|---|---:|---|---|
| 操作前 | 58 | 0／3 | pending |
| 開始處理 | 58 | 0／3 | processing |
| 出庫1 | 57 | 1／2 | processing |
| 直接HTTP完成 | 57 | 1／2 | 409 SUPPLY_REQUEST_NOT_FULLY_ISSUED，無新操作 |
| 再出庫2 | 55 | 3／0 | processing |
| 正常完成 | 55 | 3／0 | completed |
| 捐贈承諾4、實收2 | 57 | 不變 | 收貨received |

原申請仍為pending、totalRequestedQty仍為3；原捐贈qty=4、status=delivered保留，receivedQty=2。三筆實際庫存異動為 -1、-2、+2，各一次。實際清單新至舊，沒有因完成再扣一次。最後恢復puli-demo後重新登入並唯讀查詢，庫存仍57、申請已完成／剩餘0、實收仍2，持久化驗證收據保留於afterBackendRestart。

另透過瀏覽器完成既有獨立輕傷協助，關聯已撤回SOS的原handling仍pending、version=0，沒有重寫SOS歷史；已開始後再撤回的合成SOS直接完成回409 SOS_WITHDRAWN，原handling=processing、version=1、歷史1筆仍保留。這些是本機合成來源更新及管理端操作，不是真機撤回測試。

## 測試與靜態分析

最終結果：[機器可讀測試摘要](step95_validation_summary.json)。

| 實際執行 | 結果 |
|---|---|
| 完整後端 `dart test --concurrency=2`，SOS_TEST_EMULATOR_HOST=127.0.0.1:9099 | 686通過、0失敗；此輪Auth環境未啟用的6項另外補跑。 |
| 明確指定Auth9098與Firestore9099，firebase_auth_live_emulator_test.dart | 6通過、0失敗；合計692項實際通過，不把略過計為通過。 |
| 完整Flutter `flutter test --no-pub --dart-define=STEP9_LOCAL_EMULATOR_TEST=true` | 108通過、0失敗，包含實際本機HTTP登入／授權／SOS／出庫／收貨流程。使用隔離default測試入口，finally恢復puli-demo8086。 |
| 後端dart analyze | 0 error、0 warning、49 info。 |
| Flutter analyze --no-pub | 0 error、23 warning、231 info；未為消除非阻斷提示而刪除功能。 |
| 本輪31個Dart檔案format檢查 | 0變動。 |
| git diff --check、git diff --cached --check | 通過；另對32個本輪程式／測試檔檢查行尾空白，全部通過，含未追蹤檔。 |

分析提示以本輪實際輸出為準，不宣稱全部原有或全部修完；含未使用舊元件／參數、過時API等，留後續獨立整理。完整測試沒有降低原有timeout、沒有略過SOS或交易測試。

已完成的相關穩定性測試26項通過：SOS Emulator測試改用每輪獨立demo專案，修正共用集合第一頁不含自身事件的錯誤假設；PowerShell索引工具原2分鐘timeout未放寬，獨立序列重跑通過。先前高併發並同時編譯UI時出現的timeout已記錄，不能只以無限重跑掩蓋。

## 瀏覽器實際驗收

最新8091已重新編譯並以ignoreCache硬重新載入，再以本機測試帳號登入。八頁×1280×720、1366×768、1920×1080，共24次開啟檢查，0頁面缺失、0次捕捉到RenderFlex Overflow；這不代表所有未測Dialog或正式資料內容都不存在排版邊界。

- 地圖重疊選單實際顯示10筆：同UID同GPS的SOS/健康只保留SOS選項，不同用戶仍可選；SOS右欄顯示原案及關聯健康，醫療標記切至健康頁籤，返回全部可恢復清單。
- 已撤回卡片實際篩出3筆，只有詳情，沒有開始／完成按鈕。已撤回但有效獨立傷患協助的本機案例已透過原健康API完成，未改寫SOS處理狀態。
- 安全卡片8筆，再套無須協助7筆；另一筆有SOS關聯所以未被錯算無需處理。安全用戶詳情顯示無互助需求，沒有不適用操作；缺失資料仍另外處理。
- 捐贈取消卡片篩出2筆，收貨8筆互斥；這是操作後實際結果，不重設或補造待收貨數量。
- 異動視窗實際顯示收貨+2、出庫-2、出庫-1的新至舊順序；下捲實際觸發2次較舊來源頁查詢。Widget測試另外涵蓋游標、重複資料與重複請求保護。
- 救難詳情的物資取消顯示已取消，與SOS已撤回分開；fulfilled顯示用戶已結案，不假稱中心已完成。

## 截圖及證據

| 畫面 | 截圖 |
|---|---|
| 指揮中心 | [Dashboard](step95_screenshots/dashboard.png)、[SOS右欄](step95_screenshots/map-sos.png)、[健康右欄](step95_screenshots/map-health.png)、[重疊選擇](step95_screenshots/map-chooser.png) |
| 緊急事件 | [全部](step95_screenshots/emergency.png)、[已撤回](step95_screenshots/withdrawn-list.png) |
| 健康回報 | [列表](step95_screenshots/health.png)、[安全／無須協助](step95_screenshots/health-safe.png)、[安全詳情](step95_screenshots/health-safe-detail.png) |
| 救難管理 | [列表](step95_screenshots/rescue.png) |
| 物資需求 | [狀態及列表](step95_screenshots/supply-requests.png)、[部分出庫](step95_screenshots/partial-request.png) |
| 捐贈登記 | [實收與來源登記分開](step95_screenshots/pledges.png) |
| 庫存異動 | [最新紀錄](step95_screenshots/inventory-history.png)、[捲動載入較舊紀錄](step95_screenshots/inventory-older.png) |

[瀏覽器尺寸矩陣](step95_browser_summary.json)、[API補充](step95_api_contract.md)、[資料契約核對](step95_contract_review.md)、[本輪32個程式／測試檔案清單](step95_modified_files.json)。截圖位於 `step95_screenshots/`，全部為本機合成展示資料。

## 尚未完成及正式限制

- 未驗證Android新增／更新／撤回SOS到新sos_events案件的手機端到端；不能把本機來源更新視為已完成跨端。
- 通知只保留管理端發布／持久化驗證，簽章、指定通知加密、實際手機送達與已讀仍需App及通訊組配合。
- 本輪新版完成條件尚未重新雲端驗收；舊14文件staging manifest未擴大，舊工具明確回報新版完成流程未驗證，不可引用舊passed冒充。
- 庫存新時間排序的正式索引尚未雲端驗證，不在本輪部署。
- 角色、Rules、正式啟動、Schema及資料遷移仍依前輪文件另行審查，不因本機展示成功而自動啟用正式寫入。
- 各列表的來源分頁／載入範圍統計限制仍保留；Dashboard沿用全庫統計，不用分頁筆數冒充總數。

## 本機操作

網址：http://127.0.0.1:8091 ，後端：http://127.0.0.1:8086 。測試帳號 `puli.admin@example.invalid`，密碼沿用本機受DPAPI保護的憑證，不印出或寫入文件。最終已確認8086／8091只監聽127.0.0.1，最新前端登入成功；既有服務留存，勿重複啟動佔用連接埠。

必要時，在本工作樹兩個PowerShell視窗分別執行（既有同服務確認停止後）：

```powershell
Set-Location -LiteralPath 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
.\tool\start_step91_local.ps1 -Mode Backend
```

```powershell
Set-Location -LiteralPath 'C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117'
.\tool\start_step91_local.ps1 -Mode Flutter
```

不需重建或清空展示資料；不要為重跑而刪除已有交易。Seed腳本仍保留，驗收後不要重設已處理案件。
