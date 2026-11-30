# STEP 12.1 驗收

本輪僅本機整理與唯讀查證，沒有雲端交易、部署、IAM／Rules／索引變更。正式及Staging維持唯讀，公告停用。Android／BLE仍待人工，合成回條不等於手機已讀。

原HEAD為09ae221d46d8592a742cc54499aaf53cfdf92f8d；分支integration/firestore-health-sos-readonly-20261117。提交只限inventory明列來源，保留其他產物；本文件為提交前快照，實際checkpoint SHA由包含本文件的commit與外部commit收據查證，避免自參照雜湊。

完整後端891 passed／0 failed／0 skipped；Flutter一般模式193 passed／0 failed／18模式或授權限定skip。Hosted另行執行，不把重疊測試重複累計。模式、建置及分析最終結果見final_regression與本機原始紀錄。

第一輪曾有過時UI斷言、錯誤測試模式及子程序複合時限問題；修正測試而非放寬業務安全。公告Rules改純合成fixture與相對到期時間，不依賴實際staging manifest。未重新設計UI。

本機checkpoint與Push分開：歷史氣象碼、TLS key及SQLite歷史必須由持有人處理，不擅自改寫歷史或輪替。STEP12.2仍被阻擋。
