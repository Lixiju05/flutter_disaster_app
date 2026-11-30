# 安全稽核

現行來源與候選未檢出實際秘密；掃描只記路徑、行號、類型與遮蔽結果。107個可達commit、1022個unique blob已掃描。發現歷史氣象授權碼21處、TLS PEM兩個及歷史資料庫／憑證檔名34處，另歷史SQLite示範管理員密碼33處。原值不寫入報告。

目前CWA DPAPI與歷史碼不同，但不能據此宣稱舊碼已撤銷；需持有人確認，Push blocker。沒有呼叫舊碼、改密碼、改寫歷史或開啟正式SQLite。

前輪顯示的為Staging Firebase公開Auth用戶端Key，不是CWA或SA私鑰。本輪僅RAM比對，確認同專案Key有27項API白名單、無有效referrer限制；Auth仍需合法帳密，資料仍由Auth／角色／Rules／IAM保護。建議持有人審查專用Auth key收斂identitytoolkit與securetoken，不能直接加browser-only限制破壞後端lookup。未自行變更。官方依據：https://firebase.google.com/docs/projects/api-keys

正式及測試公告私鑰不納入交付；公開向量固定輸入不是營運憑證。簽章選檔只在瀏覽器分頁記憶體，不送後端、不持久化；清除可控參照不保證GC立即抹除。TLS舊私鑰與公告私鑰須區分。

Phone-shaped literals僅位於舊合成Seed及舊假資料Repository，不宣稱為正式居民資料；新展示電話遮罩。大量截圖、raw logs與runtime排除提交。
