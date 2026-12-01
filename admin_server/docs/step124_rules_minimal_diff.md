# Production Rules 最小差異草案（不可直接整份部署）

本文件只描述應取代現有 allow 的條件，不新增平行 allow 來假裝覆蓋舊放行。原始契約為正式 2026/11/24 ruleset；本輪不部署。Server IAM Writer 不受 Rules 約束，因此後端的管理員驗證與交易不能省略。

## supply_items

- 原 `allow create: if request.auth != null ...` 改為 `allow create: if false`：型錄／期初庫存只由核准後的後端管理交易建立，不由 Android 空庫 Seed 或 client 直接建立。
- 原 `allow update` 的 `affectedKeys().hasOnly(['inventoryQty','totalRequestedQty','totalPledgedQty'])` 改為只允許兩個累計欄位，另要求 `request.resource.data.inventoryQty == resource.data.inventoryQty`。保留原非負整數驗證及既有型錄欄位不變。累計欄位權責沿用目前居民契約，不藉本輪任意重定義。
- 不另為管理員 Firebase client 放行 inventoryQty。核准後的後端 Writer 必須以管理員 API 授權、原子交易與稽核處理實際庫存。

## supply_pledges/{pledgeId}

在原 owner／欄位／狀態限制之外，**原有每一條** update/delete allow 都加入：

```rules
!exists(/databases/$(database)/documents/supply_pledge_receipts/$(pledgeId))
```

原 create 限制仍保留；居民不得建立／修改／刪除 receipt（該集合不增加 client allow）。後端目前 `supply_service.dart:904–950` 以同 pledgeId 讀並 create receipt，並與 inventoryQty、supply_operations 同交易提交；需要保留這項路徑不變。

不能只禁止 status=cancelled 而仍允許刪除原 pledge；也不能新加 deny，卻保留另一條 owner update/delete 放行。既有 receipts／其他批次的路徑相容需部署前檢查，不自動搬資料。

## 公告與索引

公告應另以既有 Staging 經驗制定成對 getAfter 條件及原子取代鎖規則；不可把測試 runId／合成 UID／gate 清單直接搬正式。需與 Python 工具配套，按 read-call budget 決定單批上限；五台／每則線路限制不變。所有正式 client 公告寫入仍需 admins 角色，業務 SA 不作替代。

正式 SOS 三個複合索引與 installations collection-group 索引需精確新增清單核准，不部署整份 Staging indexes 文件、不刪既有索引。本輪只規劃，沒有建立正式索引。
