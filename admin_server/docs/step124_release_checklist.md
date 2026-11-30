# Production Writer／Notice 放行清單（本輪未啟用）

## 獨立業務服務，而非替現有 Reader 升權

未建立的候選身分：hucares-production-business-runtime@bitchat-android-disaster-app.iam.gserviceaccount.com、hucares-production-writer@bitchat-android-disaster-app.iam.gserviceaccount.com。保留現行 hucares-production-runtime 只代入 Reader；不得讓它取得 Writer TokenCreator。另建受控私有業務候選服務，初始 min0/max1；經安全驗收後才另核准公開入口及 Hosting rewrite。

Writer 候選最小權限：datastore.databases.get、datastore.entities.get/list/create/update，不含 delete、角色管理、Rules／索引管理或 Auth 管理；IAM 無逐集合／逐欄位保證，需隔離服務、後端 allowlist、審計。新 business runtime 僅在指定 Reader／Writer SA 取得代入權，不授予 Owner／Editor。這些是候選，不是本輪執行指令或已建立權限。

## 政策及回滾

明確配置 DEPLOYMENT_MODE=production-readwrite、DEPLOYMENT_CONTAINER=true、DEPLOYMENT_CREDENTIAL_MODE=metadata、固定專案／(default)、FIREBASE_ADMIN_ROLE_COLLECTION=admins、FIRESTORE_RUNTIME_SERVICE_ACCOUNT／FIRESTORE_WRITER_SERVICE_ACCOUNT 為上述精確值；DEPLOYMENT_PRODUCTION_WRITER=true、DEPLOYMENT_WRITER_ENABLED=true。模組分別由 DEPLOYMENT_SOS_WRITES／HEALTH_WRITES／SUPPLY_WRITES 控制。全域 FIREBASE_READ_ONLY=true 與既有 legacy flags=false 保留，並非修改全域 Reader 安全設定。

DEPLOYMENT_PRODUCTION_APPROVAL 須 prod- 前綴及合規識別；DEPLOYMENT_PRODUCTION_UNTIL 必須明確 UTC、未過期且最長七天。另經使用者批准建立 admin_deployment_policies/production-writer，欄位：enabled:boolean、schemaVersion:1、approvalId:string、expiresAt:Timestamp、writerServiceAccount:string、runtimeServiceAccount:string；時間／身分必須與部署政策完全一致。這不是把測試 manifest 改成正式，也不是只有旗標就能解鎖。

回滾優先：由獲核准的運維身分將 gate.enabled=false，再切回 Reader revision hucares-admin-production-00003-h4m／Reader Hosting。服務每請求和每交易讀 gate，交易競爭時衝突，不單靠尚未過期 OAuth Token；後續另撤銷新 business runtime 的 Writer 代入權。Reader 本身維持原來身分與權限，不受 Writer 停用影響。不得只移除 IAM 後假定已發出的 access token 立即失效。

現有 Reader CORS 版如需回滾：gcloud run services update-traffic hucares-admin-production --project=bitchat-android-disaster-app --region=asia-east1 --to-revisions=hucares-admin-production-00002-24l=100 。這會失去新網域 CORS，原站仍可用；本文件不執行回滾。Hosting 保留原站 release，新增站台不刪除；需要回滾時只操作指定站台／版本，不廣泛部署 Rules 或索引。

## 正式資料與 Rules 門檻

1. 持有人審查完整候選 Rules 與原部署差異，不直接覆蓋其他組設定；先檢查既有 receipt ID 與 pledge ID 相容性，只讀核對，不回填假 receipt。
2. 型錄與期初庫存由管理中心盤點批准；新增品項採 create-only 與稽核，既有庫存不得歸零／覆蓋／重 Seed，調整需明確原因、expectedStockQty、clientRequestId 及交易紀錄。
3. 居民 inventoryQty 寫權與空型錄 Seed 必須由候選 Rules 收斂；Android 已有 Seed 拒絕 catch，不因此要求新增 UI 功能。須檢查正式型錄存在且 App 讀取可用。
4. 已實收不可取消／刪除由 Rules 強制。部分出庫後取消剩餘量的政策仍待確認，不能推導為可回補已出庫庫存；不自動回補，不擅改居民 status。
5. 版本、冪等、並行取消、原子回滾、未登入／居民／跨專案／停用管理員拒絕及 gate 關閉需在新服務先驗；不能用正式合成 manifest 直接照搬 Staging。

## 公告獨立放行

本輪 Production Writer 政策與 capability 明確排除公告，ADMIN_NOTICE_PUBLISHING_ENABLED=false。正式 Notice 必須另經 Firebase 使用者 Token＋admins＋正式 Rules 發布；不走業務 Writer SA。不讀取正式私鑰到後端、環境變數或 Secret Manager。

候選採保守單次最多兩則 wire、最多十台去重有效裝置，每則仍遵循 V1 五台；更大批次須另測 Rules getAfter 呼叫預算，不宣稱無限制。成對 wire/record、取代鎖 current、create-only、並行更正／撤回及冪等由 Emulator 驗證；不能只部署 Rules 就假定原 Python CLI 可用。

Python 參考 wire／加密仍相容，但現有 CLI 未同步 replacement guard：新 Rules 下直接舊 CLI 更正／撤回會拒絕。管理端提供的合成 adapter 已與 Dart 真正並行測試通過；它是測試 adapter，不是通訊組工具已正式採用。需要持有人確認採用相同原子鎖寫入／冪等協議，不能用 SA 繞過。

新公鑰已在 Android main，同 keyId 換鑰不相容舊公告簽章。正式發布仍須新 APK 實機：廣播、定向、非收件者不可解密、更正／撤回、回條／恢復網路同步、BLE 多跳；先取得正式發送授權。合成回條不是手機送達。
