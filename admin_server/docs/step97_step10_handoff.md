# STEP 9.7 凍結後的 STEP 10 跨端交付規劃（尚未執行）

證據基準：[STEP9.6驗收](step96_acceptance.md)、[最新可取得用戶端契約](step96_contract_review.md)、[統一API](backend_ui_api_contract.md)。本輪不開發STEP10，不修改居民Repository或雲端。

| 模組 | 已驗證 | 跨端契約／缺口 | 責任組及驗收門檻 |
|---|---|---|---|
| 管理員身分 | 本機Auth Emulator、有效角色、停用及居民拒絕、Session／Token失敗不降級 | 正式Firebase ID Token project/issuer/audience及admin_roles角色；SQLite登入為獨立相容模式，不混用整數ID與Firebase UID | 後端＋管理端：先在隔離測試專案驗證正式認證與最小IAM；不得直接建立正式帳號或擴權。 |
| 用戶資料 | Firestore分頁、單筆與精確name/area搜尋；管理員聯絡資訊 | users/{firebaseUid}；居住area不是災時位置；不得依姓名／電話／Email猜SQLite身分 | App組確認真實模型與資料所有權，管理端組驗證nullable、搜尋、分頁、授權失效。 |
| 健康與互助 | Reader、管理協助、精確事件歷史、UID查閱；互助不自動結案 | health_reports/{uid}：id/reporterId/status/sos/lat/lng/reportTime/taskStatus/helperId；敏感資料health_report_sensitive/{uid}。waiting/accepted/done與管理pending/processing/completed獨立 | App組確認取消協助、協助者done與是否需要被協助者確認；目前無可靠接案時間／完整歷史／被協助者確認契約。以真機更新與重新登入實測。 |
| SOS案件 | Mock／Emulator原子交易、版本、冪等、撤回拒絕、人工確認與共用處理；staging舊驗收結果另見原文件 | sos_events/{sosEventId}＋actions/{clientRequestId}；reporterUid、resident.state active/withdrawn、handling.status及version、confirmationMethod/note；當前居民main仍以health_reports最新文件為主 | 第一優先：App＋後端共同定義穩定事件ID，補GPS/重送同ID、撤回後新ID；App實際寫sos_events並安全讀handling。新送→管理接收→開始→確認完成→手機可見→重新登入保留，全部需真機證據。 |
| 共用案件 | 僅精確report ID＋UID＋Schema相符才共用SOS歷史，不因UID相同合併事件 | 新健康UUID代表新事件；舊revision失去對照的歷史不可猜配。安全、撤回、互助done不代表管理完成，完成不改傷勢 | 後端＋App：確認版本／ID生命週期及競爭情境；不同事件、補GPS、換帳號、撤回重送不得誤合併。 |
| 單中心物資 | 本機物資A模式、實際出庫才扣、全數出庫才完成、實收入庫及ledger；本輪相關回歸通過 | supply_items主檔／庫存、supply_requests quantity及pending/fulfilled/cancelled、supply_pledges qty及pledged/delivered/cancelled；中心handling、receipt、issues、operations獨立 | App＋後端：核對原collection與狀態所有權；delivered不是實收；需另核准新版完成條件與排序索引雲端驗收。不恢復義工／跨中心調度／配送追蹤。 |
| Dashboard／地圖 | 本機全庫統計、有效GPS、未知座標保留統計、UID精確關聯及前景輪詢 | health_reports、sos_events及已知避難來源；事件時間與位置來源不可抹除；列表載入量不是總數 | 管理端＋App：新／改／撤回案件後統計、清單與地圖一致；斷線保留錯誤／過期提示，不改用假資料。 |
| 通知 | 管理端單人／多人／廣播發布及持久化；先前staging寫入／Rules證據依各文件限定版本 | broadcasts/{messageId}、users/{uid}/notifications/{messageId}及發送紀錄；messageId、clientRequestId、TTL、權限與發布／實收／已讀分開 | App＋通訊＋後端：接收collection/監聽、簽章與指定加密、手機背景／前景行為、實際送達／已讀。Firestore發布不是FCM或DTN已送達。 |
| DTN | 尚無本輪手機端到端證據 | reporterHandle不是Firebase UID；BLE互助進度現僅本機。需要messageId、事件ID、來源驗證、加密、TTL、去重及重送 | 通訊組定封包及上雲橋接；App確認欄位及時區；後端驗證離線重送不重複建案、不同事件不合併。 |

## 建議順序

1. 先確認STEP9.7備份／提交清單與既有硬編碼設定風險，再核准本機checkpoint；不在本輪提交或整合UI分支。
2. 先共同凍結SOS穩定事件ID／狀態／Rules責任；居民組修改其Repository，管理端只在獨立已授權環境驗證。
3. 先以Emulator跨端驗收，再由使用者核准獨立測試專案的Auth／IAM／Rules／索引及最小合成資料；正式資料與專案不自動切換。
4. 驗證SOS真機完整流程及重送／撤回／多人競爭／重新登入；再健康互助與用戶資料；再物資跨端與通知接收；最後DTN多跳／恢復同步。
5. 最後另審正式啟動、Migration、歷史事件處理、備份與災難復原、負載／資安測試及部署。必要雲端變更一律另外核准。

目前可確認管理端本機業務流程，不可宣稱正式部署、手機SOS新協議、通知實收或DTN多跳整合已完成。所有組別需交付commit、APK建置版本／執行時Project ID、最小JSON、Rules版本與去識別化端到端證據。
