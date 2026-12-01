# STEP12.9｜業務Rules部署、Writer實際身分驗證與最後確認

2026-12-01（台灣）。基準HEAD 0f26a3b78b92b773a19124b7c2ca71611d009e8a。沒有啟用正式業務gate、公開Writer/Hosting或公告，沒有執行正式SOS/健康/庫存/捐贈交易。沒有改UI、Android repository或帳號密碼。

## 已完成

1. 本人既有STEP128_PRIVATE_ADMIN_CHECK_PASSED已補登step128_acceptance.md，不要求再登入或重跑。authenticatedRead/sourceParity=true；scope=first_3_current_snapshots、coverage=no_data；4項前置gate拒絕、notice=false、businessDataWrites=0。無資料不能算實際案例覆蓋。
2. 補足Writer啟動驗證缺口：既有googleapis_auth 2.3.7在createRuntimeWriter時就實際generateAccessToken，先前「僅lazy未代入」描述不精確。新ready前以rawWriter對**固定既有gate文件GET**，驗project/default canonical name、schema、Writer/runtime欄位，不寫gate或業務資料。沒有新增診斷API，只有不含Token/個資的啟動事件。Reader與Staging啟動流程不新增此正式Writer探測。
3. Cloud Run新revision實際輸出production_writer_access_preflight_passed，metadata runtime為原獨立runtime，Writer為hucares-production-writer，fixed_gate_document_get成功後才READY。不是IAM binding或Mock推定；精確收據見step129_cloud_changes.json。本輪**沒有新增任何IAM權限**。這證明代入及文件GET，不冒充正式建立/更新交易驗收。
4. 私有候選DEPLOYMENT_SOS_WRITES=false；HEALTH/SUPPLY true（含Mesh），business gate仍false。HTTP dispatch與SosEventService.writesEnabled兩層阻擋canonical開始/完成，健康詳情舊linked路由也不能繞過。兩項service測試證明拒絕前不讀/寫canonical storage。Android健康SOS與已驗簽Mesh仍沿既有來源與管理紀錄，非canonical模式，沒有拿UID虛構事件ID。
5. 混合canonical完整支援保留後續；目前正式canonical集合前輪計數為0。其按鈕可能仍顯示但伺服器拒絕，不稱完整UI支援。獨立健康/Mesh流程與原始資料不變。完整手機快照lifecycle、同UUID未觀察到的撤回/再SOS仍有原限制。
6. 業務Rules條件通過並部署；新規則禁止居民型錄建立/inventoryQty修改，已實收receipt存在後pledge update/delete拒絕。正常申請/捐贈累計仍允許；12個其他集合（含健康/Gateway/公告）block逐一比對不變。沒有改18筆品項或庫存，沒有部署公告Rules。

## 雲端收據

- 私有候選：`hucares-admin-production-business-step129-final`，原btq及失敗revision均保留；公開Reader仍00003-h4m。
- 映像：`sha256:67b8de5b44b24d13a8eefad7a4976a302ae2ed4b8f8709935150edcae673ed58`。
- 最終Build：`b831eaca-dc2a-4c30-b64c-e041b1d924db`；69檔最小來源，沒有Git/ADC/DPAPI/私鑰/SQLite/Emulator資料。
- 業務ruleset：`projects/bitchat-android-disaster-app/rulesets/83d9fa97-0526-4f4d-946e-78bd7bfc0eb9`，原ruleset仍可回復：`projects/bitchat-android-disaster-app/rulesets/d385b20a-6b36-4ef4-984c-449b442cee6a`。
- 規則備份：`C:\Users\User\HuCARES_Backups\step129_rules_before_20261201_101306_2fb8f018`，5檔SHA256與獨立還原通過。

## 安全檢查及兩次必要建置的實際紀錄

|分類|結果|
|---|---|
|後端受影響測試|55通過，0失敗/跳過；Auth/角色、gate/交易、Writer預檢、canonical禁寫；未跑完整回歸|
|Flutter/Emulator Rules及Seed|6通過，0失敗/跳過；含26項居民/Gateway路徑、庫存與收貨後取消保護、Seed拒絕後監聽及公告既有向量相容|
|既有手動工具安全測試|8通過，沒有重跑本人正式登入；僅Mock驗scope/拒絕與不輸出憑證|
|新私有HTTPS|17通過；IAM私有、readyz、未登入/錯Token/業務與公告未登入拒絕、CORS正反向、方法限制|
|合法管理員雲端|沿用本人btq實測；新候選未改Auth/角色/資料來源/gate邏輯，沒有要求重複登入；無資料案例仍待今晚補|
|Writer真正執行|成功；新runtime實際換Writer Token、固定控制文件GET及schema/name校驗後才READY，專用雲端啟動事件已讀回|
|正式業務寫入|未執行，不宣稱交易雲端驗收完成|
|手機/APK/BLE|仍待本人與組員，不以Emulator或程式測試替代|

首次選用database metadata GET作探測失敗；官方Firestore的datastore.databases.get是交易權限，metadata GET另需getMetadata，原5權限沒有也不需要增加。改讀既有gate文件，以原entities.get完成真正存取，沒有擴權。第一映像建置成功但候選未READY，不列為通過；因此本輪2次必要Linux Build，非隱藏重試，失敗碼DEPLOYMENT_WRITER_PREFLIGHT_FAILED與revision保留。第二次成功。[官方權限對照](https://firebase.google.com/docs/firestore/security/iam)。

另一個核對問題是舊文件將Windows CRLF原檔SHA256 43045fb14aed96def7bd49d616e3a0daa0b178d950a47a5b3f7982b66268f647誤寫成LF；實際LF/Git SHA256為087ac6b7f409a821542712251384adda0b5beb85be1e6fd6ba62cd8f3180263f。原始位元組與核准hash相同，正規化內容與HEAD相同，並非新Rules差異。兩種hash均記錄，未放寬核對。

Android遠端main仍fa03aea4cf81e1387b71b9848d83d20805f39bf1；Seed catch及18筆時不觸發路徑沿STEP12.8證據，實際APK確認仍待人工。初次審查器無法識別巢狀reporter_handles match，已修本機解析器並重新檢查12個未改block；此失敗前未發布Rules。

## 未完成／放行邊界

- 技術前置已具備，可進入最後一次公開業務放行確認；不是全面Android/正式交易驗收通過。公開入口/Hosting/gate尚未改。
- sourceParity的no_data須今晚由本人批准的小量健康/SOS/BLE案例補足；不新增正式合成manifest。
- 部分出庫後剩餘需求取消/刪除語意仍未定，不能自動回補或抹除既有交易；今晚不把此情境當完成生命週期，保留決策限制。
- 公告backend flag停用、公告Rules未部署，既有正式Rules不讀新notice gate；因此不能宣稱舊Python被全面封鎖。公告另需成對/鎖/gate規則、APK新公鑰與工具策略；不接觸私鑰、不使用SA發送。
- 展示帳號Email未確認，不建立帳號/角色，沿step128_acceptance.md Console步驟。
- 私有候選CWA安全停用；公開切換若要保留氣象，最後確認需另含新runtime對單一既有CWA Secret的Accessor及環境引用，不複製Key。

正式放行精確清單及回滾見step129_final_release_request.md。必要靜態分析/format/diff、安全掃描、增量備份及Commit/Push收據另記step129_change_inventory.json；原127 artifacts與STEP12.8未提交成果保留。費用是2次Build、兩個映像/來源儲存及私有冷啟動可能計費；沿用既有資源/min0/max1/1CPU/512Mi/request-based，沒有升級帳單或改NT$100預算。預算不是支出上限。
