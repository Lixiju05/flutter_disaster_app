# STEP 9.1 訊息通知整合（本機）

## 已完成及邊界

沿用 NotificationService / FirestoreNotificationStore 的三支 POST API。8086 只有 `LOCAL_NOTIFICATIONS_ENABLED=true` 才註冊服務；仍要求 Firebase ID Token、每次重新查詢帳號及 admin_roles。`NOTIFICATIONS_ENABLED=false`、`FIREBASE_READ_ONLY=true`、`FIRESTORE_WRITER_ENABLED=false` 保持原值。此旗標只允許 127.0.0.1:9098/9099、demo-hucares-sos、明確核准的 Emulator DB；不使用 ADC，不開啟正式通知。

| type | 必要權限 | request | data |
|---|---|---|---|
| getNotificationRecipients | notifications.read | limit 1–100（預設50）、可選 pageToken | recipients、nextPageToken、scope |
| sendNotification | notifications.send；broadcast 另需 notifications.broadcast | audience、recipientUids（指定人員時）、title、body、category、expiresAt、clientRequestId | messageId、status=published、replayed、createdAt、expiresAt、audience、recipientCount、deliveryStatus、readStatus |
| getSentNotifications | notifications.read | limit、pageToken；或 messageId | notifications、nextPageToken；只回自己的紀錄 |

HTTP endpoint `POST http://127.0.0.1:8086`，Header `Authorization: Bearer <Firebase ID Token>`。不傳入 adminId 代替驗證。

```json
{"type":"sendNotification","audience":"users","recipientUids":["<Emulator居民文件UID>"],"title":"物資領取提醒","body":"本機合成展示通知，請依中心聯繫時間領取。","category":"supply","expiresAt":"<未來UTC ISO8601>","clientRequestId":"<同一次操作固定UUID>"}
```

兩人通知使用相同格式、recipientUids 放兩位；全體則 audience=broadcast，省略 recipientUids。每批最多100人。後端從 users/{uid} 驗證，不能用姓名配對或相信內層 id。

```json
{"success":true,"data":{"messageId":"<64位雜湊識別碼>","status":"published","replayed":false,"createdAt":"<UTC ISO8601>","expiresAt":"<UTC ISO8601>","audience":"users","recipientCount":1,"deliveryStatus":"not_tracked","readStatus":"not_tracked"}}
```

401 無效／過期登入；403 權限拒絕；400 欄位／UID／期限錯誤；404 查無自己的紀錄；409 冪等內容衝突或交易競爭；503 服務停用／交易結果未確認。不得因錯誤在 UI 先插入成功紀錄。前端保留同一 clientRequestId **及 expiresAt** 重試；資料內容或收件者改變才建立新操作。後端提交確認後才回 published。

## 持久化、排序及個資

- 同一交易 create-only 寫 notification_sends/{messageId} 與 broadcasts/{messageId}，或 users/{uid}/notifications/{messageId}。失敗回滾；重送不重複發布。
- Firebase 操作紀錄使用 createdByAdminUid + authSource=firebase，createdByAdminId=null；不把 UID 當 SQLite 整數。
- Firebase 收件者只回 uid/name/area；有 users.contact.read 才回 email/phone，不回醫療或緊急聯絡人。
- 保留既有 SQLite 通知 API 契約；雲端通知預設關閉。
- 本機 Emulator ListDocuments 採文件 ID 穩定分頁，UI 僅將**已載入紀錄**按 createdAt 排序，不宣稱跨頁全庫時間排序。空頁仍可能有 nextPageToken，需繼續下一頁。
- Emulator 缺少文件的交易 GET 會停住，僅本機改用 transaction batchGet，明確處理 missing。雲端路徑保留。通知使用獨立有限請求池，不阻塞 SOS 的處理佇列。

## Android / DTN：尚未接通，不能宣稱手機收到

唯讀檢查居民 Repository 最新 main `8967e912e8b7cf123c0c1b264fbe7a0c0d54fa7a`：

- `app/src/main/java/com/bitchat/android/gateway/FirestoreAdminNoticeFeed.kt` 實際監聽 **admin_notices**，讀取 `wire` Blob 與 expiresAt；不是上述 broadcasts 或 users/.../notifications。
- `app/src/main/java/com/bitchat/android/adminnotice/AdminNoticeInbox.kt` 驗證簽章、TTL、去重，亦處理 mesh 0x31。
- `docs/ADMIN_NOTICE_V1.md` 定義 Ed25519 簽章封包、8-byte messageId、issuedAt/expiresAt、keyId、level/kind。指定裝置通知另有 X25519／加密需求與 installations 公鑰。
- `AdminKeyTable.kt` 有既定可信公鑰；不能臨時產生簽章就假設 App 信任，也不能把公開測試向量當正式金鑰。
- 該文件仍將真機端到端驗收列為待辦。本輪未使用 FCM，未驗證 App 被系統終止時可喚醒。

需要 App／通訊組共同確認：可信簽章者及私鑰保管、keyId／公鑰輪替、本機 debug build 的 Emulator／named DB 設定、admin_roles 與對方 admins 權限對應、指定裝置公鑰、送達／已讀回執契約。確認後才建立協議 Adapter；不修改其他 Repository，不自行產生私鑰、不發布偽造 wire、不部署 Rules。

目前畫面清楚標示「本機測試發布」與「不代表手機已收到或已讀」。published=資料庫發布紀錄，delivery/read=not_tracked。
