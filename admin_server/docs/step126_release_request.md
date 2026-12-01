# STEP12.6｜一次正式確認清單

本文件是提案，不代表已取得正式Rules／Writer IAM／公開流量授權。專案只限bitchat-android-disaster-app／(default)，asia-east1；不建立業務合成manifest，不改既有庫存或正式公告。

## A：可確認的限縮準備階段（不啟用真實寫入）

|資源|精確變更|
|---|---|
|Writer SA|新增hucares-production-writer@bitchat-android-disaster-app.iam.gserviceaccount.com，無JSON key|
|獨立runtime|新增hucares-prod-business-runtime@bitchat-android-disaster-app.iam.gserviceaccount.com；原Reader runtime不升權|
|Writer IAM|自訂hucaresProductionBusinessWriter：datastore.databases.get、datastore.entities.get/list/create/update；不含delete/Auth/Rules/索引管理。只授新Writer；不給Owner/Editor。Firestore IAM不是逐集合allowlist，須接受資料庫能力較寬的風險，應用仍強制操作/欄位限制與稽核|
|代入|只在指定Reader及新Writer SA上授新runtime TokenCreator；不授專案廣域TokenCreator|
|業務Rules|先部署step125_business.rules.candidate，LF SHA256 43045fb14aed96def7bd49d616e3a0daa0b178d950a47a5b3f7982b66268f647；禁止居民改inventoryQty／建型錄，實收receipt存在後禁止改/刪pledge，保留原公告Rules。先備份並確認原ruleset d385b20a-6b36-4ef4-984c-449b442cee6a、SHA256 25c65ec24544fceb2da6f247de37425de820de771b366db4c3ffcf9696318c60 未變；若變，停止重審|
|Writer gate|create-only建立admin_deployment_policies/production-writer：enabled=false、schemaVersion=1、approvalId=prod-20261201-evening、expiresAt=2026-12-02T15:59:59Z（台灣12/2 23:59:59）、精確runtime/writerServiceAccount。只由核准運維身分設定，不是業務Writer可任意改的欄位|
|私有候選|新服務hucares-admin-production-business，使用本輪新digest（見acceptance）；production-readwrite/metadata/admins，固定project/default；approval/until與gate一致，獨立Writer env、相應模組設定；公告flag=false。min0/max1、1 CPU/512Mi、request-based。初始CWA停用、不需新增Secret授權；既有Reader天氣不受影響|
|驗證|確認metadata runtime→Reader/Writer、readyz、Reader、未登入/錯Token/非管理員拒絕及gate=false拒絕。無正式合成業務寫入；未取得合法管理員實測證據的項目如實保留|
|不在A範圍|不設gate=true、不授新服務allUsers、不切公開流量、不重發Hosting、不部署公告Rules/公告gate，不發布任何正式公告|

此階段的業務Rules會改變client庫存與已實收取消權限，必須取得本次明確確認，不沿用前輪Staging授權。未確認前本輪沒有執行任何上述正式變更。

## B：公開Writer放行前尚缺

管理端prod-readwrite目前會切換SOS資料來源到sos_events；Android仍寫health_reports。需先完成來源與操作接線的管理端修正及必要回歸，保留現有UI版型，不要求Android新增欄位；詳見acceptance原始碼位置。本輪不以UI隱藏或假事件ID繞過。

完成後才另核准：gate=true、必要單一business服務allUsers run.invoker（不授專案層級）、限定CORS、hucares-admin專用Hosting /api及production-readwrite build接線。原站／00003-h4m Reader保留。新服務若承接氣象，僅加既有hucares-production-cwa單Secret Accessor，不複製Key。實際出庫/收貨由本人批准的案例與管理員操作，禁止歸零／覆寫／大批Seed；物資期初盤點與部分出庫後取消政策未定不能擅作。

## C：公告獨立放行

程式已有新DEPLOYMENT_PRODUCTION_NOTICE_ENABLED、NOTICE_APPROVAL、NOTICE_UNTIL；明確正式metadata/admins配置，可在production-readonly服務運作，**不需要Writer SA**。前端ADMIN_PRODUCTION_NOTICE=true，仍需經驗證的getProductionNoticeCapability與User Rules。舊ADMIN_NOTICE_PUBLISHING_ENABLED維持false（legacy禁用），不是新gate。兩種功能的核准ID及期限不共用。

擬建admin_deployment_policies/production-notice：schemaVersion=1、enabled=false、approvalId=prod-notice-20261201-demo、expiresAt=2026-12-02T15:59:59Z；伺服器env須相同，最長7日UTC，gate由運維管理。完整step126_notice.rules.candidate含business保護＋成對公告/取代鎖＋notice gate，LF SHA256 5a80732c29cbfbd46c883224c94af954cb2ff98642e811b6a9d63f5cac1036c2。

部署公告Rules會影響通訊組舊Python更正／撤回、而gate=false會拒絕其新發送；必須先取得工具同步或「期間僅用新版Flutter」協議，不能直接打斷其他組實驗。新APK/checksum/新公鑰需實際確認；手機驗收與首次小量正式發送需明確授權。未滿足前不部署C、不開gate、不自動發送。

Gate關閉只阻止新發布／更正／撤回，既有公告仍照簽章/有效期顯示，回條及歷史可讀；不以刪除替代撤回。cached UI能力無法繞過Rules，403會清除前端能力。重新啟用後可刷新公告歷史重新取得能力。

## 回滾及安全

Writer放行後先關writer gate，停止新交易，再恢復Reader Hosting release1796059462423000/version9ca3891a8f443259及revision00003-h4m。Notice可只關notice gate，業務gate不受影響；必要時回原Reader Web與設定。撤權不保證既有OAuth token立刻失效，故保留每請求與交易gate。

保留本輪與STEP12.5原Rules安全備份；若已部署Rules再需回滾，重新建立原來源ruleset並改release，不刪資料、不回滾真實庫存交易。請勿自動執行本文件指令。展示Email未定，不新增帳號／角色或重設密碼。

**本次集中確認建議僅為A**：安全Rules收斂＋獨立Writer私有候選、gate=false；B被管理端來源接線阻擋、C被工具與APK條件阻擋，公開站及公告仍關閉。不能把A稱為完整正式功能上線。
