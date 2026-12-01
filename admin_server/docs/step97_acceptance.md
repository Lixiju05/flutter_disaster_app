# STEP 9.7 版本凍結、安全備份及本機Checkpoint準備

## 版本狀態

- 工作樹：`C:\Users\User\AppData\Local\Temp\hucares-firestore-reports-20261117`。
- 分支：`integration/firestore-health-sos-readonly-20261117`；HEAD：`6f4f4ae33cb4bb69de3a70ae80165ced34226ae0`。
- 開始盤點為42個tracked修改、231個untracked，沒有刪除的tracked檔、未解衝突或暫存內容。本輪只新增此驗收文件、提交清單與STEP10規劃，沒有修改業務程式。
- 已唯讀確認遠端來源分支仍6f4f4ae、main為7394b2a、UI分支為9dc536a；沒有fetch或修改其他工作樹。
- committed HEAD相對origin/main為ahead 1／behind 0，相對UI分支為ahead 3／behind 3；大量未提交成果不在此數字內。不得因此直接Merge或整份覆蓋組員UI。

## 安全備份

本輪獨立備份位置：`C:\Users\User\HuCARES_Backups\step97_final_20261125_134627_9086805f`。位於Windows使用者家目錄，非Temp；以日期、時間及隨機尾碼避免覆寫。原工作樹不移動、不刪除。備份工具只讀目前worktree的tracked／未忽略untracked白名單，拒絕reparse/symlink及目錄外路徑，不讀取正式SQLite。

- `snapshot/`：目前有效原始碼、測試、文件、啟動腳本及必要可公開設定，包含前輪未追蹤檔。
- `metadata/source_manifest.json`：逐檔來源、長度、SHA256及是否為遮罩設定副本。
- `metadata/git_state.json`：HEAD、分支、refs、工作樹狀態與commit hash／parents／日期；不複製可能含秘密的Git物件歷史。
- `metadata/working_changes.review.patch`：已掃描／必要時遮罩的tracked差異參考；不是唯一還原來源，不包括untracked，還原以snapshot為準。
- `metadata/exclusions.json`：排除清單；實際SQLite（包含已追蹤db.example）、未開啟的cert.zip、憑證、DPAPI、ADC、Token、私鑰、快取與建置產物不納入。
- `metadata/verification_report.json`：本輪實際複製、全檔案SHA256與新目錄還原演練結果。必須檢查passed=true，不以存在資料夾當成成功。
- `restore_check/`：本輪於新目錄重新複製的還原演練副本，不覆寫任何工作樹。
- `backup_catalog.json`與`SHA256SUMS.txt`：覆蓋快照、Gitmetadata及還原演練內容；checksum檔不自含雜湊。

### 敏感設定例外

既有android/app/google-services.json、lib/firebase_options.dart及weather_viewmodel.dart含API Key；database_service.dart另有舊版示範管理員密碼常數，Dashboard也內嵌同一氣象Key，共5份檔案需要遮罩。原值不寫一般備份、不顯示在報告，也不修改原工作樹。備份中只保存明確標示的遮罩設定副本；source_manifest列出轉換原因。這些副本與原檔不會byte-identical，恢復外部Firebase／氣象設定或示範初始化前需由使用者安全重新設定，不能宣稱秘密也已可還原。

其他正常原始碼以原bytes保存並逐檔比對。已明確標示的synthetic-local-only等Mock常數不是正式憑證；測試產生的金鑰程式保留，但不包含執行時私鑰。未備份執行中的Emulator資料、正式資料庫或本機登入憑證，因此這不是業務資料庫備份，也不是完整離線Git歷史bundle。

## 實際完整性結果

第一份安全快照已完成543檔SHA256及543檔還原演練；在其遮罩清單核對發現Dashboard亦屬提交前Key審查項後，保留第一份不動，另建立上列最終備份，包含修正後完整提交清單。第一份位置：`C:\Users\User\HuCARES_Backups\step97_20261125_134241_a96812c0`。

最終備份亦逐檔核對snapshot與restore_check，實際passed、543份清單與SHA256記錄請讀其metadata/verification_report.json及backup_catalog.json；若檔案不存在或passed不是true，不得當成已完成。此結果僅為檔案層完整性，不包含正式設定／資料庫／Git歷史或重建啟動驗證。

## Checkpoint提交前檢查

完整逐檔清單：[step97_commit_plan.json](step97_commit_plan.json)。保留所有後端、Flutter、測試、API契約、啟動腳本、原透明吉祥物及合成驗收證據，不搬入其他UI工作樹或後端版本。

候選276份，其中274份為待使用者核准納入，2份需先處理既有憑證審查。本輪未暫存任何檔案。

建議訊息：`feat(admin): checkpoint Firestore management integration through step 9.6`。

- 原本已追蹤、未修改的Firebase／氣象Key檔不會被本次新增提交清單加入；但它們仍在既有Git歷史，.gitignore不會移除已追蹤內容，應另行審查。
- DatabaseService包含必要的正式啟動防護修改，也仍含既有示範憑證；Dashboard修改檔亦內嵌氣象Key。這兩檔標為manual_review，不擅自刪改，也不把候選清單當成已通過無敏感資訊；使用者確認處理方式前不應宣稱整批可以直接提交。
- 本輪不執行git add、Commit、Push、Merge或分支切換。下次核准後才以核准的明確路徑逐檔加入，檢查cached stat、cached --check及實際diff，確認沒有資料庫／憑證／不明檔案再Commit。
- 不使用git add .／-A，不使用reset／restore／stash覆蓋未提交修改。審查UI時保留既有版型，不能以整份舊檔覆蓋其他組員後續版本。

## 還原方式與限制

1. 先讀metadata/verification_report.json及source_manifest.json，核對backup_catalog與SHA256SUMS；任何hash不符立即停止。
2. 選全新、空白、非原worktree的還原資料夾，逐檔依manifest複製snapshot並重新比對SHA256。檢查相對路徑不得含..或絕對路徑，拒絕連結／junction。restore_check為本輪同樣步驟的實際演練證據。
3. 不覆寫目前工作樹或已有還原資料夾；先人工比較。遮罩設定需要使用者從安全來源重新設定，正式／staging不得由備份自動啟用。
4. pub get／SDK及Emulator屬重建環境步驟，需另核對版本與網路授權；本輪未重新安裝套件或重啟服務。restore_check只驗證檔案層還原，不宣稱已完整建置或連線正式環境。
5. Git歷史若需還原，使用記錄的來源Repository與HEAD另行取得受審查的Git歷史，再以白名單重建；本輪未複製Git物件，不可宣稱可離線恢復所有commit。

## STEP10準備及目前驗證範圍

完整分工：[step97_step10_handoff.md](step97_step10_handoff.md)。先穩定SOS事件ID與App寫入／讀取管理進度，再健康互助／用戶，再物資／通知，最後DTN。此為交付規劃，未開始STEP10。

沿用STEP9.6既有證據：相關後端178、Flutter66通過；後端0 error／0 warning、Flutter0 error／23 warning。STEP9.5曾跑完整後端692與Flutter108，不能宣稱本輪重新跑過。STEP9.7只做Git／檔案／備份完整性及敏感資訊檢查，不新增業務或重跑不受影響測試。

保留8086／8091展示環境：http://127.0.0.1:8091 。本輪不停止、不重啟任何服務，不操作8085、正式Firebase、staging、IAM、Rules或正式SQLite。
