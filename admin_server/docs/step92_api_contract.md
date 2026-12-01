# STEP 9.2 API 變更

所有業務API仍為 POST + type；本機 `http://127.0.0.1:8086`。Header為 `Authorization: Bearer <Firebase ID Token>`。Project/Database/Collection由後端固定，不接受前端指定。資料來源 `demo-hucares-sos / puli-demo`，本輪沒有驗證正式雲端。

## 身分與角色

Firebase Authentication ID Token必須通過簽章或隔離Emulator驗證、issuer/audience/UID/有效期限/帳號停用與撤銷檢查，並每次查 `admin_roles/{uid}`：schemaVersion=1、role=admin、enabled=true。一般居民或不存在/停用角色拒絕。

正常啟動採單中心管理員模式：有效管理員取得全部已核准業務能力，不按管理員或居民另分業務權限。既有permissions欄位保留相容，但不作目前管理員業務分級；庫存、SOS、通知仍保留原功能開關與各自交易限制，不會因管理員角色而開啟正式Writer。SQLite登入仍是獨立相容模式，Firebase失敗不降級。原有細粒度能力驗證保留供既有相容程式與明確的測試建構使用，不是正常啟動策略。

401：登入失效；403 FIREBASE_ADMIN_REQUIRED / ADMIN_ROLE_INVALID：角色不符，UI統一清除Session並提示重新登入。Firestore服務授權/網路錯誤保留503/504及錯誤碼，不偽裝成欄位未填。

## getFirebaseUsers / searchFirebaseUsers

原本分頁、精確姓名/area搜尋、cursor及source保留。一般已驗證管理員的列表/搜尋新增email、phone、contactSource；不在列表載入醫療或緊急聯絡資料。

```json
{"type":"getFirebaseUsers","limit":10}
```

```json
{"type":"searchFirebaseUsers","searchField":"area","keyword":"南投縣埔里鎮南門里","limit":10}
```

```json
{"success":true,"source":"firestore","data":{"users":[{"uid":"<文件UID>","name":"合成居民","area":"南投縣埔里鎮南門里","registeredAt":"<UTC ISO8601 或 null>","email":"resident@example.invalid","phone":"09XX-00-01（示意）","contactSource":"users"}],"nextPageToken":null}}
```

缺欄位/明確null回null；空字串在UI顯示未提供；不以未授權代替資料缺漏。錯誤型別/讀取錯誤回明確錯誤，禁止回原始Firestore JSON。列表/搜尋仍是limit 1–100、upstream/cursor分頁，不掃全庫做模糊搜尋。

## getFirebaseUserById

```json
{"type":"getFirebaseUserById","uid":"<Firebase 文件UID>","includeCases":true}
```

includeCases選用，救難管理內嵌居民詳情使用true；一般用戶詳情省略。UID為文件路徑識別，禁止斜線/控制字元，不查SQLite、不依姓名/電話/Email配對。

data在原欄位外提供nullable String：email、phone、emergencyContactName、emergencyContactPhone、emergencyContactRelation、bloodType、medicalInfo；contactSource=users。

另有 `rescueHealth`（nullable Map，只含電話、血型、病史/過敏與緊急聯絡白名單），`rescueHealthSource=health_report_sensitive`。兩份資料各標來源，不能把個人檔案/敏感最新回報說成SOS事件當時狀況。缺少敏感文件回null；服務讀取失敗回錯誤，不混成未提供。沒有回傳password、ID/refresh token、裝置/加密金鑰、avatarPhoto或整份surveySensitive。

includeCases=true時另提供：

```json
{"residentSummary":{"uid":"<同一文件UID>","source":"firestore","identityJoin":"exact_document_uid","readTime":"<Firestore快照UTC ISO8601>","health":{"status":"重傷","sos":true,"reportTime":"<事件時間或null>"},"sosEvents":[{"sosEventId":"<案件文件ID>","residentState":"active","handlingStatus":"processing"}],"supplyRequests":[{"requestId":"<申請文件ID>","itemName":"合成飲水","quantity":2,"unit":"瓶","residentStatus":"pending","handlingStatus":"processing"}],"sosHasMore":false,"supplyHasMore":false}}
```

每類案件最多25筆，另查第26筆判斷hasMore；不是全庫/全人歷史數量。健康取health_reports/{uid}，案件各依reporterUid/userId精確查詢。Firestore文件ID為真實ID，忽略內層偽造documentId/sosEventId。居民撤回與中心處理狀態獨立，不寫回任何狀態。案例查詢/健康/處理欄位以相同readTime讀取，健康快照採read-only batchGet，避免Emulator不支援GET readTime。

## getFirestoreDashboard

原request、SOS列表/markers/分頁/統計欄位保留，新增activeCounts與overview。

```json
{"type":"getFirestoreDashboard","limit":25}
```

```json
{"success":true,"source":"firestore","data":{"activeSosCount":6,"activeCounts":{"pending":4,"processing":2},"countsScope":"collection","statisticsStatus":"ok","markersScope":"page","overview":{"metrics":{"registeredResidents":18,"injuredResidents":8,"pendingSupplyRequests":7,"pendingPledgeReceipts":4},"healthCounts":{"total":18,"safe":6,"injured":5,"critical":3,"unknown":4},"scope":"collection","readTime":"<Firestore快照UTC ISO8601>","status":"ok","errors":{},"healthMap":[],"healthMapScope":"bounded_first_100","healthMapHasMore":false,"sheltersStatus":"external_source_not_configured"}}}
```

上例省略原有events、markers及其他欄位。healthMap實際包含有/無座標的來源頁資料：uid/name/status/latitude/longitude/reportTime/source=health_reports/locationSemantics=last_reported_not_live。座標/時間可null；UI只將有效GPS放地圖，其餘仍計入狀態統計。

| 指標 | 真實來源/語意 |
|---|---|
| registeredResidents | users Collection Aggregation COUNT，不是Auth帳號數或目前頁數 |
| injuredResidents | health_reports最新每UID一份文件；輕傷+重傷的Aggregation COUNT |
| healthCounts | 安全/輕傷/重傷已知狀態分組；未知=全庫總數扣已知，不預設安全 |
| activeSosCount | sos_events居民active且中心pending/processing，含缺GPS案件 |
| activeCounts | 只計active的pending/processing；與包含撤回歷史的counts不同 |
| pendingSupplyRequests | 居民pending，且中心handling缺少或pending；取消/處理中/完成不算 |
| pendingPledgeReceipts | pledged/delivered且中心收貨未建立或pending；delivered不代表入庫 |

Aggregation與跨文件查詢使用SOS來源readTime快照。跨文件join上限2000來源文件；超過上限、缺索引、IAM/網路/Schema錯誤時，該metric缺席且errors保留代碼，UI顯示未確認，**不回部分數量當全庫或失敗當0**。status可partial，已成功指標仍可顯示。

地圖是有界來源頁：SOS為原分頁，健康首100筆，hasMore時提示去列表。地圖不宣稱全庫位置/即時定位、不合併health與SOS的案件ID。已有政府避難Service仍未設定資料URL；此輪只接上圖層/解析/空與錯誤狀態，不回傳假場所。

正式雲端索引/IAM/Rules本輪未驗收或變更。新增單欄IN/EQUAL查詢依賴對應欄位索引，索引停用時須按錯誤碼處理，不自動部署。

## 既有寫入契約

SOS start/complete與expectedVersion/clientRequestId、歷史保留。物資A模式start/complete不動庫存；confirmSupplyPledgeReceipt原子收貨入庫；issueInventory獨立出庫；居民狀態與totalRequestedQty不自動覆寫。舊義工/調度/配送API仍安全拒絕，沒有因角色統一而重新啟用。

通知仍為管理端published，不是Android送達/已讀；保留原本clientRequestId及expiresAt重試語意。
