# STEP12.5｜分階段正式變更清單（待確認，不是執行授權）

專案固定 bitchat-android-disaster-app／(default)，asia-east1。不把Staging合成manifest轉用正式，不開放公告。原Reader與原Hosting備援保留。

## 第一階段：業務Writer候選與安全門檻

1. 沿用已建置最後映像（digest見驗收文件），建立獨立私有服務 hucares-admin-production-business。新runtime ID為 **hucares-prod-business-runtime**（29字元），Writer ID為 **hucares-production-writer**；兩個SA尚未建立。STEP12.4原擬35字元runtime ID已修正，不得照舊執行建立。現行 hucares-production-runtime 不升權。
2. 僅為新Writer設自訂角色 hucaresProductionBusinessWriter：datastore.databases.get、datastore.entities.get/list/create/update；不含delete、Auth、Rules／索引管理。新runtime只在指定Reader／Writer SA獲代入權；無Owner／Editor、無JSON key。這些Firestore權限不能逐集合限制，角色仍有超過業務集合的潛在能力；後端allowlist與隔離、日誌稽核不可省略，須明確接受該IAM邊界。
3. 若新服務承接所有API，僅對既有 hucares-production-cwa Secret授該新runtime Accessor，不新增／外傳Key；也可暫不啟用其氣象，由原Reader保留氣象。不得傳入ADC或DPAPI。
4. 規則先部署 **drafts/step125_business.rules.candidate**（LF SHA256 `43045fb14aed96def7bd49d616e3a0daa0b178d950a47a5b3f7982b66268f647`）。它只修改supply_items create／inventoryQty update、實收後pledge update/delete，增加gate及receipt client拒絕；**保留現行公告Rules**，不因此宣稱公告已安全放行。部署前再次核對原ruleset d385b20a-6b36-4ef4-984c-449b442cee6a／來源SHA256 25c65ec24544fceb2da6f247de37425de820de771b366db4c3ffcf9696318c60 未變，保存備份；如有其他組改動，先重新合併審查，不覆蓋。
5. 建立單一運維gate admin_deployment_policies/production-writer，初始enabled=false；schemaVersion=1、approvalId提案 `prod-20261201-evening`、expiresAt提案 `2026-12-02T15:59:59Z`（台灣12/2 23:59:59）、writerServiceAccount／runtimeServiceAccount為上述精確身分。這個文件不是居民或業務API可寫入的資料。
6. 新私有候選配置 production-readwrite／metadata／admins、固定project/default、獨立runtime/writer；DEPLOYMENT_PRODUCTION_APPROVAL／UNTIL與gate完全相同；DEPLOYMENT_PRODUCTION_WRITER=true、DEPLOYMENT_WRITER_ENABLED=true，依核准分開開SOS/health/supply模組。全域FIREBASE_READ_ONLY與legacy Reader設定維持。ADMIN_NOTICE_PUBLISHING_ENABLED=false。先驗證gate=false所有寫入拒絕、Token/角色/身分/跨專案拒絕、readyz及Reader查詢，不建立正式合成業務紀錄。
7. 只有前述驗證通過，才核准gate=true、業務API入口與指定Hosting改接；公開invoker如必要只授新單一服務，不授專案層級，Firebase Auth＋admins仍強制。新Hosted build須production-readwrite、server capability身分與期限一致；原站保留Reader。正式操作僅本人／組員批准的實際測試案例，不無限寫入、不大批Seed。
8. 型錄已有18筆，只讀結果不代表庫存正確。由管理中心逐項盤點批准，不歸零、不覆寫；新增品項create-only及稽核，出入庫保留expectedStockQty/clientRequestId/版本。已實收捐贈不得更新或刪除；部分出庫後剩餘量取消仍待業務政策，不可回補已完成出庫、不自動結案。

本輪未執行1～8的IAM／Rules／gate／Writer放行。公告、部分出庫取消政策和實際手機證據未完備，不應宣稱全部放行條件均已具備。

## 第二階段：公告另行放行

完整成對Rules候選仍是 drafts/step124_production.rules.candidate，LF SHA256 51c95ba1e69dfc4053a86b35a25dc1621dda5005f5aa5ad4ddd62dca581c543b（Windows CRLF位元hash不同，語意未變）。wire/record原子配對、create-only replacements/current取代鎖、欄位一致與最長24h；Rules不執行Ed25519驗簽。每則最多5台，管理端保守單次2則／10台與Rules讀呼叫預算維持。

正式公鑰keyId01已在Android main fa03aea同步，但實際APK／checksum／手機驗章仍待確認。不得讀正式私鑰；持有人手動選檔、分頁RAM、每次新簽章prepare後清參照、登出／刷新清除，不上傳SA或後端，不能承諾GC立即零化。

Python工具待辦：tools/admin-notice/admin_notice_tool.py:142 notice_writes、:388/479建立批次、:564 replace_problem、:581 check_correction、:621 cmd_revoke及:686提交。一般成對發布的V1格式相容；更正／撤回現僅事前檢查，未原子建立 `admin_notice_records/{originalId}/replacements/current`。需同commit寫鎖與新wire/record，create-only前置條件；同原公告只能一個replacement，只有完全相同的既有結果才算冪等；不同結果衝突不可覆蓋。整批撤回所有配對與鎖同commit。沿用既有 `admin_server/tool/step112d_python_notice_adapter.py` 與Python/Dart真正並行測試案例作參考，不移除其測試環境限制、不將adapter當作通訊組已採用。新規則下舊CLI更正／撤回會被拒絕，不能用Service Account繞過。

**Hosted還有獨立放行接線門檻**：現行 NoticeRepository.request 對Hosted寫入只允許已核准staging capability→commitHostedNotice；ProductionWritePolicy／HostedCapability刻意排除notice，部署入口正式commitHostedNotice亦拒絕。所以不是把Rules與旗標打開就能正式發送。另行放行前須完成獨立的正式Notice能力／期限檢查與Hosted使用Firebase使用者Token的發布路徑測試，維持原子鎖／冪等／Rules拒絕；不增加SA資料寫入路徑。本輪未改此安全拒絕。

先完成新版APK、Python同步方案（或明確暫限Flutter工具）、完整Rules審查、獨立Notice接線與測試，再取得正式發送授權；未滿足前僅讀歷史，不能把發布成功當成手機送達。

## 回滾

- 業務放行後首要由獲核准運維身分設gate.enabled=false；每請求及每交易讀gate，不單靠撤銷尚有效OAuth token。
- Hosting回Reader既有release `sites/hucares-admin/releases/1796059462423000`，其version `9ca3891a8f443259`；Cloud Run主Reader保留 `hucares-admin-production-00003-h4m`／舊Reader digest不變。
- 候選tag如需移除：`gcloud run services update-traffic hucares-admin-production --project=bitchat-android-disaster-app --region=asia-east1 --remove-tags=step125-readercheck`，只移tag、不刪revision。此輪未執行回滾或Cleanup。
- Rules若已按未來授權部署，依本輪已備份原來源重新建立ruleset、再改release指回原規則；不得認為Writer關閉可自動復原Rules，也不得回滾真實庫存交易。事故時先關gate，保留稽核及資料，再調查。

## 展示專用帳號（等待Email）

本人選擇確認可用的Email → 正式Firebase Console Authentication新增Email/Password（密碼本人自行設定，不傳給Codex）→ 複製該新UID → 持有人核准後在Firestore admins/{UID} 建空文件。現在admins以文件存在授權，不認enabled欄位；不要複製admin_roles測試格式或SQLite整數ID。保留既有帳號，無須重設其密碼；Auth disabled／撤銷登入可停用帳號。Email未確認，本輪未建帳號或角色。

參考：[Service Account ID為6–30字元](https://docs.cloud.google.com/iam/docs/service-accounts-create)、[Cloud Run --no-traffic與tag](https://docs.cloud.google.com/sdk/gcloud/reference/run/deploy)、[Rules原子getAfter與呼叫限制](https://firebase.google.com/docs/firestore/manage-data/transactions)。SA後端繞過Rules的IAM限制與Firebase使用者規則路徑必須分開驗證。
