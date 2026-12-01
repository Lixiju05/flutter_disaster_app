# PR #3 說明

完成互CARES管理端八大功能與 Firebase 整合，保留既有 UI：一般網路及已驗簽離線快照、Firebase Auth／管理員角色、SOS／健康協助獨立處理、物資 A 模式與實際出庫、pledged／delivered 管理員實收及原子入庫、真實 CWA 後端代理、Admin Notice V1 簽章／定向加密及 Hosted Reader 部署支援。單一管理中心，不新增義工、跨中心調度或配送追蹤。

正式公告 keyId 0x01 更新為持有人交付的新公開金鑰；測試向量及 Staging key 保留，私鑰仍由瀏覽器手動選檔、不傳後端或持久化。舊同 keyId 簽章相容性限制及新 Android APK 同步待辦已記錄。

驗證：既有完整後端 891／Flutter 一般 193 項沿用 STEP 12.1；本輪 targeted Flutter 18、後端 38 項通過，format／diff／遮罩掃描完成。這些不是 Android／BLE 真機驗收。正式業務 Writer／公告維持關閉；Production Reader 部署另依授權驗收。

安全：歷史 SQLite 為持有人確認的合成資料、測試帳密未重用；本機舊 TLS 殘留已移除。舊 CWA 持有人回覆刪除，使用者接受未獨立驗證失效的殘餘風險；未呼叫舊碼，遠端歷史暴露限制保留。正式庫存 Rules／Seed、交易後取消、公告成對 Rules／Python 取代鎖及手機真機驗收仍有獨立上線門檻。

保持 Draft；head integration/firestore-health-sos-readonly-20261117，base main；不 Merge。既有本機 artifacts 不納入本次新提交。

Production Reader 已發布 https://bitchat-android-disaster-app.web.app ，25 項限定公開入口檢查通過；業務 Writer／公告停用，合法管理員登入八頁待本人補驗。三種正式 SOS 篩選實際缺索引，未擅自建立，仍列 Reader 功能缺口。詳見 step123b_acceptance.md；不將此視為全面正式／手機驗收通過。


## STEP12.3收尾／12.4本機準備更新

Production Reader 新網址 https://hucares-admin.web.app，原站保留。核准的3個SOS索引全部READY；實際3種查詢HTTP200但0筆，不宣稱資料覆蓋。Reader CORS-only revision00003-h4m沿用既有Linux image，Writer與公告仍關閉。使用者回報登入成功，八頁與CWA讀取保留人工待驗。

本機新增固定專案／資料庫、獨立business runtime與Writer、最長7日授權與transaction gate、操作及欄位allowlist、版本／稽核／冪等保護。修正admins僅唯讀造成的啟動缺口，僅經正式Policy的業務權限可用，公告仍排除。Rules候選保護inventoryQty、實收後取消／刪除、wire／record配對及取代鎖；未部署Rules、Writer IAM或gate。

238項後端／Auth／交易，21項Flutter／Rules／Python-Dart，8項正式能力模式通過；修改檔analyze無error/warning，既有30/42 info保留。通訊組main fa03aea已同步新公鑰，APK／BLE／公告真機仍待驗；Python CLI取代鎖尚需同步，不能宣稱已完整相容。保留Draft，不Merge、不改main。


## STEP12.5部署準備（正式仍Reader）

修正候選business runtime帳號ID超過IAM30字元上限，改hucares-prod-business-runtime並補回歸。新增可先放行業務、保留原公告Rules的business-only候選；正式Rules未部署、Writer IAM/gate未建立。UI-01～04及極大申請數量只記錄，不改UI或既有資料。

51項後端、19項Flutter/Rules通過；兩份Rules各26個居民／互助／Gateway內部檢查，公告/Python-Dart並行沿用回歸。最後Linux Build成功，零流量候選hucares-admin-production-step125-ready有22項限定HTTPS安全檢查通過；主站100%仍00003-h4m，Hosting未重發。兩次建置中的第一份由名稱修正後映像取代，成本與保留紀錄已揭露，不Cleanup。

遠端Android main仍fa03aea，公鑰一致；APK/BLE真機待驗。Hosted正式公告目前仍刻意拒絕，需要獨立發布接線／放行；舊PythonCLI取代鎖尚需同步，不能只開旗標或以SA繞過。step125_acceptance／release_changes／device_test_plan列明分階段放行與今晚流程。Draft保持，不Merge。


## STEP12.6公告接線（正式未放行）

獨立production-notice policy/gate/capability；Hosted以Firebase ID Token直接經Firestore Rules提交，無SA公告commit。業務gate撤銷仍保留已驗證讀取／公告登入；公告停用可讀歷史，期滿不阻止整體服務啟動。新增gate候選Rules，成對/取代鎖/併發/冪等沿用V1。

80後端、25一般Flutter/Rules、16公告RO profile、17公告RW profile通過；完整Hosted→本機User Rules發布／冪等／gate拒絕已驗。新Web release與Linux最終映像建置成功，未發布或部署；主Reader00003-h4m及step125-ready候選未變。新policy期滿處理補測後做一次必要重建，費用／舊映像保留已揭露。

新增Writer放行阻礙：prod-readwrite現有SOS資料來源會從health_reports切sos_events，不能直接切公開Hosting；本輪不改UI，最小管理端接線與私有gate=false準備範圍已明列。Python取代鎖與APK/手機仍待驗，正式Rules/IAM/gates/公開寫入/公告都未開。保留Draft，不Merge/main。
