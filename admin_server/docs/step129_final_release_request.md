# STEP12.9｜一次公開業務放行確認清單（尚未執行）

只限bitchat-android-disaster-app/(default)，asia-east1。業務Rules與私有Writer驗證已完成，無需再授IAM代入權限。不是授權代理執行正式SOS/健康/庫存/捐贈交易；實際案例由本人在放行後確認與操作。

## 請一次確認的變更

1. 只更新admin_deployment_policies/production-writer.enabled=true；保留schemaVersion1、approvalId prod-20261201-evening、expiresAt=2026-12-02T15:59:59Z（台灣12/2 23:59:59）、精確runtime/Writer。不得自動展延。canonical配置DEPLOYMENT_SOS_WRITES=false持續維持到另核准完整混合guard，HEALTH/SUPPLY/Mesh保留既有核准能力。
2. 僅對hucares-admin-production-business單一服務授allUsers roles/run.invoker，不授project；確認只對最終step129-final供流量、沒有舊unsafe tag。Firebase Auth/admins、每請求及交易gate、欄位allowlist照常強制。公開前後立即驗未登入/非管理員/錯project/過期與寫入拒絕；不以CORS作授權，不作正式業務測試寫入。
3. hucares-admin站台使用已驗證UI的production-readwrite本機release，ADMIN_PRODUCTION_NOTICE=false，/api指向正確新私有候選服務的最終revision。只發布該Hosting站台，不同時部署Rules/索引。原bitchat-android-disaster-app站台與Reader revision00003-h4m及舊Hosting release保留備援。
4. 若公開新版須保留氣象，另核准新runtime hucares-prod-business-runtime@bitchat-android-disaster-app.iam.gserviceaccount.com，僅在既有Secret projects/bitchat-android-disaster-app/secrets/hucares-production-cwa上授roles/secretmanager.secretAccessor，引用既有版本並啟用CWA後端Proxy。不得輸出/複製Key、新建Secret或上前端。未核准則明示氣象未配置，原Reader氣象仍可用。
5. 公告flag/gate、發布/更正/撤回均維持停用；不部署公告Rules、不以SA發布、不建立展示帳號。正式公告另行放行。

建議順序：最後備份/核對gate與正式ruleset→如核准則接既有CWA Secret→新revision仍私有驗證→受控公開單一服務且gate仍false、驗未授權拒絕→gate啟用→Hosting接線→由本人少量人工業務驗收。任何未授權資料存取/寫入能力出現，先關gate並恢復私有，停止Hosting切換。

## 回滾（計畫，不執行）

先將writer gate enabled=false，恢復Reader Hosting release1796059462423000/version9ca3891a8f443259及Reader API/00003-h4m，移除新服務allUsers invoker。不要倒退到本輪已知失敗預檢revision；不要為回滾而逆轉真實庫存或刪稽核。

業務Rules正常應保留。若實際APK相容性事故確須回Rules，原ruleset是projects/bitchat-android-disaster-app/rulesets/d385b20a-6b36-4ef4-984c-449b442cee6a，備份見step129_acceptance.md。先GET核對目前release仍為本輪ruleset，否則停止避免覆蓋他組修改；再以Firebase Rules API PATCH projects/.../releases/cloud.firestore，body為release{name:原release路徑,rulesetName:舊ruleset}、updateMask=rulesetName。若舊ruleset不存在，從備份原文create後才切release。回舊Rules會重開原居民型錄/庫存寫權，屬安全退讓，不能在公開Writer仍開時直接回；不回復或刪除任何業務文件。

## 今晚驗收門檻

先看step128_tonight_checklist.md。補實際with-data健康/SOS、三台BLE/Gateway、新快照/無GPS、雙來源正確呈現；再測健康/Mesh管理進度、不改居民狀態；物資申請/部分與完整發放/pledged實收/重試防護/實收後取消拒絕。Android Seed實機仍需確認。部分出庫後取消剩餘需求政策未定，不能自行假設；沒有完整手機SOS事件生命週期/管理進度同步，需接受快照範圍展示限制。

公開準備完成不等於上述真機及正式交易已通過。展示Email與公告另待本人確認，不能附帶放行。
