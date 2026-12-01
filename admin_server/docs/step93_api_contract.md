# STEP 9.3 API 契約

仍使用 POST `http://127.0.0.1:8086`，Content-Type application/json，Authorization Bearer Firebase ID Token。每次驗證Token/帳號/啟用admin角色，不接受客戶端管理員ID取代驗證。Source=firestore。此輪僅本機demo-hucares-sos/puli-demo，未啟用正式Writer。

## 健康協助與救難總覽

健康讀取使用既有Report Reader，管理端進度獨立保存在health_report_handling與health_report_operations。共用既有Firestore交易傳輸，不寫health_reports、taskStatus/helperId或傷勢。

```json
{"type":"getHealthReportHandling","uid":"<用戶UID>"}
```
```json
{"success":true,"source":"firestore","data":{"healthStatus":"輕傷","handling":{"uid":"<用戶UID>","reportId":"<健康UUID>","reportRevision":"<後端雜湊>","status":"pending","version":0,"startedAt":null,"completedAt":null,"actorFirebaseUid":null,"note":null},"linkedSos":null,"mutualAid":{"taskStatus":"accepted","helperUid":"<協助者UID>","helperName":"合成協助者","source":"health_reports","timeAvailable":false,"reportId":"<健康UUID>"}}}
```

若health.id與sos_events文件ID相同、reporterUid相同且Schema合法，linkedSos回傳案件ID、白名單處理欄位與求救狀態。所有時間轉成UTC ISO8601/null，禁止原始Timestamp物件直接JSON序列化。UI改用原SOS API處理，不再建立獨立健康處理狀態。

```json
{"type":"startHealthReportProcessing","uid":"<用戶UID>","reportRevision":"<讀取取得的revision>","expectedVersion":0,"clientRequestId":"<唯一且重試沿用>","note":"已確認協助需求"}
```
```json
{"type":"completeHealthReportProcessing","uid":"<用戶UID>","reportRevision":"<同一revision>","expectedVersion":1,"clientRequestId":"<另一個操作ID>","note":"已協助完成"}
```

成功data包含uid/reportRevision/status/version/replayed；流程pending→processing→completed。只接受輕傷/重傷，安全不強制處理；缺合法reportId或事件時間則拒絕寫入。notes選填≤500字，expectedVersion為非負整數，clientRequestId為1–128英數/底線/連字號。

revision由UID、健康id、reportTime、健康status與sos組成，回傳給前端，不由前端猜算。新revision預設pending，舊處理與歷史保留。僅變更GPS而其餘內容與時間未變，不換revision；App若同時改reportTime則視為新回報快照。舊revision操作409，重新讀取後由管理員決定，不覆寫新回報。

案件狀態與操作紀錄同交易，管理員UID取自已驗證身分。clientRequestId同參數重送回replayed=true；換參數/換管理員重用則409。與同一SOS有可信關聯時寫入回409 HEALTH_USE_LINKED_SOS。

```json
{"type":"getHealthReportActions","uid":"<用戶UID>","limit":25,"pageToken":"<選填>"}
```

回data.actions / nextPageToken / pagination=source_page。操作欄位operationId、reportRevision、action、actorFirebaseUid、createdAt（UTC字串）、note。來源頁可能沒有該人的操作但仍有下一頁，UI保留更多紀錄；跨revision歷史不刪除。按載入來源順序查閱，不宣稱一次已取全部歷史。

```json
{"type":"getRescueUsers","limit":25,"pageToken":"<選填>"}
```

回data.users、nextPageToken、scope=users_with_reports_or_requests、pagination=source_page_deduplicate_uid。游標依序查health_reports/sos_events/supply_requests，每頁limit1–100；前端跨頁依UID去重，只搜尋已載入用戶。不把所有users註冊資料都當受災名單，不按姓名合併。詳情沿用getFirebaseUserById(includeCases=true)，精確關聯健康、SOS、申請；互助資訊由getHealthReportHandling讀取。

開關：HEALTH_HANDLING_ENABLED預設關閉，只有Emulator且既有Supply writes enabled才准寫；Reports Reader與Supply Reader須已配置。此輪正式雲端健康寫入不提供自動啟用方式。

錯誤：401/403身分或角色；404 HEALTH_REPORT_NOT_FOUND；409 HEALTH_REPORT_CHANGED、HEALTH_HANDLING_CONFLICT、HEALTH_IDEMPOTENCY_CONFLICT、HEALTH_IDENTITY_MISMATCH、HEALTH_LINK_SCHEMA_INVALID、HEALTH_REPORT_IDENTITY_REQUIRED、HEALTH_ASSISTANCE_NOT_REQUIRED、HEALTH_USE_LINKED_SOS；503 HEALTH_WRITES_DISABLED/HEALTH_SERVICE_DISABLED；交易未確認沿用原操作ID重試。UI不可把錯誤當零筆或無需協助。

## 申請關聯實際出庫

仍保留A模式。startSupplyRequestProcessing/completeSupplyRequestProcessing只更新handling，**不扣庫存**；未全數發放完成前UI需再次確認，不宣稱全數發放。用戶status、totalRequestedQty不因開始/完成/出庫而更改。

getSupplyRequestById及getSupplyRequestDetails在啟用關聯出庫時增加issuance：

```json
{"issuedQty":2,"remainingQty":1,"version":1,"requestedQty":3,"overIssued":false}
```

```json
{"type":"issueInventory","requestId":"<申請文件ID>","itemId":"<物資ID>","unit":"瓶","qty":2,"expectedIssueVersion":0,"clientRequestId":"<重試沿用ID>"}
```

申請必須pending、中心processing、itemId/unit相符；正整數數量不可超庫存或剩餘需求。原子交易讀取申請、handling、supply_request_issues與庫存，更新累計issuedQty/version、扣庫存、建立supply_operations(requestId)，同批提交。競爭取消/版本/出庫會衝突重讀，不部分提交。

寫入回應沿用現有物資API的 **data包裝**；stockQty/inventoryQty/availableQty及requestId/issuedQty/remainingQty/issueVersion/replayed都在data內，不在根層。讀取API則依既有result展開資料與分頁欄位，勿混用。格式範例（不是另一筆實際寫入）：

```json
{"success":true,"source":"firestore","data":{"itemId":"<物資ID>","unit":"瓶","stockQty":80,"inventoryQty":80,"reservedQty":0,"availableQty":80,"stationId":"OFFICE001","requestId":"<申請ID>","issuedQty":2,"remainingQty":1,"issueVersion":1,"replayed":false,"semantics":"operation_result"},"message":"操作已確認，請重新查詢最新庫存"}
```

庫存與申請詳情須在成功後重新查詢，冪等回應是原操作結果，不代表目前庫存快照。

新增本機opt-in `SUPPLY_REQUEST_ISSUES_ENABLED=true`；預設false以保留既有staging manifest與舊API資源範圍，沒有擴大白名單。未啟用時帶requestId出庫回503；獨立issueInventory（不帶requestId）仍保留原契約。新查詢以申請文件ID精確關聯，不推測歷史獨立出庫屬於哪筆申請；沒有關聯紀錄不等於證明線下未發放。

錯誤409 SUPPLY_REQUEST_ISSUE_CONFLICT、SUPPLY_ISSUE_VERSION_CONFLICT、SUPPLY_REQUEST_OVER_ISSUE、SUPPLY_ISSUE_SCHEMA_INVALID、INSUFFICIENT_STOCK；版本衝突先重查詳情，不自動再扣。相同clientRequestId結果未知時沿用參數重試。

## 捐贈、庫存、SOS與通知相容性

confirmSupplyPledgeReceipt沿用pledgeId/receivedQty/expectedVersion/clientRequestId，一筆一次驗收；承諾qty與實收receivedQty分開，交易同時收貨/入庫/異動。用戶delivered不自動入庫，confirmed後前端重新載入捐贈及庫存。

SOS五支API、獨立出庫、通知發布/歷史與單人/多人/廣播保留；舊義工/跨中心/配送API仍409。新增SOS歷史畫面沿用getSosEventActions，不改既有API。手機通知送達與已讀仍未驗收，不視為發布成功的同義詞。

## UI顯示

UID只改標題不改識別欄位；所有管理員可見時間以台灣UTC+8顯示YYYY/MM/DD HH:mm:ss，資料庫與HTTP仍保留UTC。缺值顯示未提供，錯誤另顯示。地圖分群只依畫面像素距離提供選擇，不修改或平均原GPS；SOS圓標、傷患十字，紅/橘區別狀態。地圖來源頁不當作全庫總數。

總覽healthCounts.undeclared只計status=未宣告且sos=true；不一致或未辨識值保留在unknown範圍，不視為用戶主動聲明。
