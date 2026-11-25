# STEP 9.6 安全備份與Git checkpoint建議（本輪未執行）

1. 保留目前工作樹與分支，先確認git status、diff及未追蹤檔。現在不適合僅保存git diff：大量前輪新檔尚未追蹤，patch不含它們。
2. 核准備份後，以明確白名單備份整合所需原始碼、assets、pubspec與lock、啟動腳本、AGENTS.md、API／驗收文件及測試，保存至Repository外新資料夾並記錄SHA256。STEP96清單只是本輪範圍，不能替代STEP9～9.5完整整合清單。
3. 排除 .git、build、.dart_tool、node_modules、資料庫／備份、.env、ADC、憑證、私鑰、Token、DPAPI密碼檔與原始含秘密日誌；範例檔逐一檢查。不要複製正式admin.db，也不要把整個Temp當備份來源。
4. 程式備份不等於Emulator資料備份。若需保存目前puli-demo的操作結果，另核准只限本機的精確匯出範圍與儲存位置；本輪不清空或重建展示資料。
5. 取得Git提交核准後，再依STEP9～9.6整合白名單逐檔git add，檢查cached stat、check及實際diff，掃描敏感資料；避免git add .或-A。完成一筆checkpoint後，確認hash及未提交清單，Push／PR／Merge仍需另外核准。

本輪未建立備份、未暫存、未Commit／Push／Merge，HEAD與分支保持原值。不要為整理checkpoint使用reset／restore／stash覆寫既有修改。
