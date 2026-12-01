# STEP12.12｜正式公告部署，gate=false待真機確認

依使用者2026/12/1集中授權執行。只部署配置與安全規則，不代理發送任何正式公告、不建立正式測試業務資料，不改UI或Android。不提前延長業務/公告期限。

## 實際變更與驗收

- 現行業務Rules、配置與候選先外部備份，3檔SHA256及獨立還原通過，位置見step1212_change_inventory.json。
- create-only建立`admin_deployment_policies/production-notice`：schemaVersion=1、enabled=false、approvalId=prod-notice-20261201-demo、expiresAt=2026-12-02T15:59:59Z（台灣12/2 23:59:59）。沒有覆寫業務gate。
- 部署STEP12.11已驗證完整公告候選，ruleset `279c6f8c-bfe6-47fa-b98c-c9cb2d4867de`，LF SHA256 `5a80732c29cbfbd46c883224c94af954cb2ff98642e811b6a9d63f5cac1036c2`。相對舊業務版16個非公告區塊相同，庫存/實收取消保護、居民/Gateway與回條契約保留。
- 沿用image `sha256:67b8de5b44b24d13a8eefad7a4976a302ae2ed4b8f8709935150edcae673ed58`，沒有Linux/Cloud Build；既有business服務建立`hucares-admin-production-business-step1212-notice`零正式流量候選、短tag n1212（服務沿原IAM公開，不宣稱tag私有），通過22項HTTPS後切至100%。
- 只新增公告env：DEPLOYMENT_PRODUCTION_NOTICE_ENABLED=true、DEPLOYMENT_NOTICE_APPROVAL=prod-notice-20261201-demo、DEPLOYMENT_NOTICE_UNTIL=2026-12-02T15:59:59Z。legacy ADMIN_NOTICE_PUBLISHING_ENABLED仍false。其餘env逐項比對原值，CWA Secret僅保留既有引用、runtime/Writer/Reader身分與IAM不變。
- 僅hucares-admin Hosting發布STEP12.11的38檔公告Web候選；公告編譯旗標true不代表有發布權，能力與Rules仍要求notice gate。release `sites/hucares-admin/releases/1796111001145000`、version `sites/hucares-admin/versions/01344ecea55e5bd7`；遠端bundle SHA與候選相同，不部署其他站台/Rules/索引。

## 安全證據的範圍

本輪4項本機Rules案例通過，0失敗/跳過，涵蓋成對/header/孤兒與覆寫拒絕、取代鎖、Python-Dart真正並行、原子回滾、多裝置分批、非管理員、庫存/實收保護，以及gate關閉/過期拒絕、本人回條同步/管理員讀取/不能冒寫其他UID。實際部署Rules讀回與受測候選SHA完全相同；未在正式環境試寫公告、回條或業務資料，也未改正式gate時間模擬過期。

沿用STEP12.11後端Policy/Auth17、Flutter/Rules/加密23、Hosted公告profile17及最終局部重驗證據，不重跑完整大回歸。程式無新修改，不重新分析/建置未變來源；本輪文件/配置做JSON、格式/diff與去敏掃描。

實際候選22項、Hosted21項及額外狀態/SPA/請求大小6項HTTPS檢查通過，驗證未登入/無效Token、公告能力及提交路由拒絕、CORS正反向、readyz/方法限制；公開getServiceStatus的noticePublishing=false。正常使用者直寫公告不能繞過新Rules gate；不依靠CORS或按鈕。Rules不驗Ed25519、不辨識同一Token來自Flutter/Python，也不約束IAM特權帳號或私鑰直接BLE注入。

Python main fa03aea仍未同步取代鎖；一般pair在gate開時相容，舊更正/撤回缺鎖會403原子拒絕。gate關閉則正常Firebase使用者工具的新pair與鎖都拒絕。沿step126_python_handoff.md，不改他組repo或放寬Rules。

公開keyId01/公鑰與main核對沿STEP12.11；實際APK仍待今晚。私鑰手動選檔、分頁RAM、簽章批次後立即清除的修正隨Web候選發布，沒有讀/搜尋/複製/備份正式私鑰，沒有SA公告發布。

## 過程中的局部工具問題

第一次Rules建立遇WinError10054；未盲目重送，唯讀查release與最近5個ruleset確認未建立候選後才續做，未重建gate。Cloud Run update-traffic已成功，但本機工具將list JSON當service讀取而報錯；用唯讀describe確認100%新revision後補收據，沒有重送流量。第一次Hosting入口因缺traffic收據在發布前安全停止，未上傳/發布；確認後才執行一次實際Hosting部署。實際Hosting CLI首次另因public路徑跨隔離project目錄被拒絕（上傳前）；逐檔SHA比對複製相同38檔到本輪目錄後重試成功，未重新建置。實際CLI2次嘗試、1次成功release，另有一次缺收據在CLI前停止。這些不是已忽略的服務安全驗證失敗。

## 保留與待辦

正式業務gate原內容/updateTime應完全相同、期限台灣12/2 23:59:59；canonical=false。Reader原站/revision、Staging Reader、8091～8094與127 artifacts均保留，未操作8085。氣象程式/Secret引用/權限不變；新版實際CWA畫面由本人正常登入查看，不假稱已取得受保護氣象回應。

本輪沒有操作合法管理員正式公告頁面或真Token非管理員發布，相關帳號/端到端項目由本人今晚驗收，不要求專用Chrome或提供憑證。正式頁面停用一致性以Web候選測試、遠端bundle SHA、實際服務能力false與gate/Rules核對提供證據，不冒充真人瀏覽器操作。

保留UI-01～04及今日待辦：救難個人詳情卡片/物資欄位分隔、詳情樣式與捲動；物資列表滑動、庫存出庫入口、待發放需求量/尚缺數量。本輪只記錄、不修改。部分出庫後取消政策仍未定，不放寬。

停止於**notice gate=false**。需本人確認實裝APK/正式專案/測試裝置帳號及接收範圍，優先定向且非收件裝置不可解密；廣播先確認不影響非測試使用者。確認後才可另行執行條件核准的gate=true至12/2同期限，不自動延長、不代理發公告。今晚流程沿step1211_device_test_plan.md，精簡操作見step1212_handoff.md。
