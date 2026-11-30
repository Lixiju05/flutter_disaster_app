# PR #3 說明

完成互CARES管理端八大功能與 Firebase 整合，保留既有 UI：一般網路及已驗簽離線快照、Firebase Auth／管理員角色、SOS／健康協助獨立處理、物資 A 模式與實際出庫、pledged／delivered 管理員實收及原子入庫、真實 CWA 後端代理、Admin Notice V1 簽章／定向加密及 Hosted Reader 部署支援。單一管理中心，不新增義工、跨中心調度或配送追蹤。

正式公告 keyId 0x01 更新為持有人交付的新公開金鑰；測試向量及 Staging key 保留，私鑰仍由瀏覽器手動選檔、不傳後端或持久化。舊同 keyId 簽章相容性限制及新 Android APK 同步待辦已記錄。

驗證：既有完整後端 891／Flutter 一般 193 項沿用 STEP 12.1；本輪 targeted Flutter 18、後端 38 項通過，format／diff／遮罩掃描完成。這些不是 Android／BLE 真機驗收。正式業務 Writer／公告維持關閉；Production Reader 部署另依授權驗收。

安全：歷史 SQLite 為持有人確認的合成資料、測試帳密未重用；本機舊 TLS 殘留已移除。舊 CWA 持有人回覆刪除，使用者接受未獨立驗證失效的殘餘風險；未呼叫舊碼，遠端歷史暴露限制保留。正式庫存 Rules／Seed、交易後取消、公告成對 Rules／Python 取代鎖及手機真機驗收仍有獨立上線門檻。

保持 Draft；head integration/firestore-health-sos-readonly-20261117，base main；不 Merge。既有本機 artifacts 不納入本次新提交。

Production Reader 已發布 https://bitchat-android-disaster-app.web.app ，25 項限定公開入口檢查通過；業務 Writer／公告停用，合法管理員登入八頁待本人補驗。三種正式 SOS 篩選實際缺索引，未擅自建立，仍列 Reader 功能缺口。詳見 step123b_acceptance.md；不將此視為全面正式／手機驗收通過。
