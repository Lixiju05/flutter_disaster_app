# STEP 12.4｜Production Writer 最小準備（未啟用）

本輪僅 Reader 部署授權；不建立 Writer SA／權限，不部署 Rules，不修改正式型錄／庫存／角色，不套用 Staging 合成 manifest。

已確認業務規則：單一管理中心；型錄與實物期初庫存由管理端建立；居民不可改 inventoryQty；開始／完成處理不改庫存；實際出庫扣、實際實收加。捐贈 pledged／delivered 均可由管理員確認實收，receipt 保留實收與承諾數量，收貨後不可取消。

## 最小差異

1. Runtime 保留無 project-level 資料權，另核准獨立 Writer SA 自訂所需 get/list/create/update/transaction 權，runtime 只對該 SA 代入；現有 Reader 不升權。IAM 無法逐欄位強制業務，需每次 Firebase Token＋admins 驗證、固定 API／交易集合及稽核；禁止角色／Notice 寫入走 Writer。
2. production-readwrite 現仍 fail closed；必須以明確正式持續授權策略取代測試 gate／operation slot 後，另執行受影響驗證才可開啟，不能移除檢查就上線。
3. 型錄新增與期初盤點需由管理員 create-only 品項＋獨立冪等盤點交易／稽核；既有品項不得自動補 Seed 或覆寫庫存。既有庫存差異由持有人盤點批准，不對正式資料試跑。
4. 正式 supply_items 的原 allow 必須被收斂（不是另加 deny）：居民禁止 create 非零庫存及 inventoryQty 變更，型錄由 admin 建立；保留經確認的累計申請／承諾行為。Android 空庫 Seed 呼叫與 Rules 拒絕的錯誤處理需通訊組確認，管理端不修改 Android repository。
5. supply_pledges/{id} 的居民 update/delete 都須在 supply_pledge_receipts/{id} 不存在才允許，並保留原 owner／欄位／狀態限制。收貨 transaction 讀 pledge 同一版本、create-only receipt、庫存與 supply_operations 原子提交；取消先成功則收貨拒絕，收貨先成功則 Rules 拒絕居民取消或刪除。需核對 receipt 的實際 document ID／既有資料映射後才生成完整可部署 Rules；不要只靠 UI 隱藏。
6. 部分出庫後剩餘量取消與全出庫後取消／刪除需明確政策，不自動回補庫存；不能把「完成收貨不可取消」推廣成未核准的所有取消政策。保留 expectedVersion、clientRequestId、交易 read-before-write／conflict、重試冪等與實際操作 UID／時間／數量。
7. 正式 SOS 三個索引：handling.status ASC + resident.reportedAt DESC；resident.state ASC + resident.reportedAt DESC；兩 status ASC + reportedAt DESC，__name__ DESC，Collection scope。Reporter Handle installations collection-group 所需欄位／query scope 依 Reader 實際查詢覆核，不能把全部 Staging 索引直接部署。
8. Notice 成對 Rules＋取代鎖與 Python 工具須共同驗原子性／並行，僅 Firebase 使用者 Token 發布；不能用業務 SA。保留五台／每則 V1 上限，Production 原子數量需按 Rules getAfter 呼叫預算決定，Staging 2 則／10 台不是 Production 已授權的大量策略。
9. 新正式公鑰需 Android APK 同步 keyId 0x01／公鑰；至少三機、多跳、廣播與定向、非收件者拒解、更正撤回、離線回條補送。正式私鑰持有人自行選檔，不讀入後端或 Secret，未驗前保持公告停用。

上述是本機準備與最小差異，不是已部署 Rules 或已完成真機驗收；不新增無關 UI／業務功能。
