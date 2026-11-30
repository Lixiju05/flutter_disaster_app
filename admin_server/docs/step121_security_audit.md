# 安全稽核

現行來源與候選未檢出實際秘密；掃描只記路徑、行號、類型與遮蔽結果。107個可達commit、1022個unique blob已掃描。發現歷史氣象授權碼21處、TLS PEM兩個及歷史資料庫／憑證檔名34處，另歷史SQLite示範管理員密碼33處。原值不寫入報告。

目前CWA DPAPI與歷史碼不同，但不能據此宣稱舊碼已撤銷；需持有人確認，Push blocker。沒有呼叫舊碼、改密碼、改寫歷史或開啟正式SQLite。

前輪顯示的為Staging Firebase公開Auth用戶端Key，不是CWA或SA私鑰。本輪僅RAM比對，確認同專案Key有27項API白名單、無有效referrer限制；Auth仍需合法帳密，資料仍由Auth／角色／Rules／IAM保護。建議持有人審查專用Auth key收斂identitytoolkit與securetoken，不能直接加browser-only限制破壞後端lookup。未自行變更。官方依據：https://firebase.google.com/docs/projects/api-keys

正式及測試公告私鑰不納入交付；公開向量固定輸入不是營運憑證。簽章選檔只在瀏覽器分頁記憶體，不送後端、不持久化；清除可控參照不保證GC立即抹除。TLS舊私鑰與公告私鑰須區分。

Phone-shaped literals僅位於舊合成Seed及舊假資料Repository，不宣稱為正式居民資料；新展示電話遮罩。大量截圖、raw logs與runtime排除提交。

## STEP 12.1 A 人工確認與 TLS 定點查證（2026/11/30）

- 使用者確認：歷史 SQLite 全部為自行建立的虛構測試資料；歷史管理員帳密僅測試且未重用。此為持有人聲明，不冒充可由內容掃描獨立證明。解除資料性質及帳密重用待確認項；不將歷史資料庫重新加入交付。
- 歷史 CWA 由 UI 組員申請，現用碼不同；使用者將向原持有人確認撤銷。撤銷未確認，仍為 Push blocker；未變更現用 DPAPI 或 Secret。
- key.pem：a79df747e075e08127a6c5b1401379a1abc235f0（2026/03/31）；server.key：255f7b2b4d9a526b9e6257c9bccbde43904e9df8（2026/04/07）。兩者與配對憑證相符，且憑證自簽章驗證成功。兩版 admin_server/bin/admin_server.dart 第 5–11 行均以 SecurityContext / bindSecure 在 8443 使用各自憑證。Git 證明早期 Dart HTTPS 用途；無足夠證據證明 ngrok 實際曾使用這兩把私鑰。
- Windows 定點查證：server.crt（SHA1 thumbprint 6933F869D0559B3D5055E9FC7EF2FC0C1447769E）存在於 CurrentUser\CA 與 LocalMachine\CA；未含私鑰。兩張舊憑證均未出現在兩個 scope 的 Root、TrustedPeople、My、TrustedPublisher、Disallowed。cert.pem 在上述 CA 亦未找到。CA 是中繼存放區，不等於受信任根；未執行完整應用程式信任測試，不宣稱完全不受信任。兩張憑證尚未到期。
- 8086–8089、8091–8094 現行監聽程序的已遮蔽命令列未引用舊憑證；8443 無監聽、ngrok 程序為 0。現行 ngrok.yml 無舊憑證、8443 或 loopback HTTPS 引用，其他常見使用者設定位置不存在。未讀取或輸出 authtoken；不能據此否定過去臨時命令列使用。
- 現行部署來源未引用舊 TLS 私鑰；既有 Dockerfile 不複製憑證私鑰，Cloud Run / Hosting 沿用平台 HTTPS。未重新查詢或修改雲端。
- 無法由目前證據確認其他組員是否曾安裝、信任或部署這些憑證，需持有人確認；Windows 兩個 CA 殘留的最小建議是另行核准後，只移除上述精確 thumbprint 的兩份憑證，保留其他憑證不動。若任何機器仍使用舊私鑰，應停止沿用並更換其 TLS 憑證；本輪未移除、更換或停止任何服務。
- HEAD e9f96ef266ffec3dc20d9ceceabed311efacf2b4 保留；本輪僅更新兩份稽核文件，不測試、不建置、不備份、不 Push。

## 最終人工確認及限定 TLS 清理嘗試（2026/11/30）

- 使用者確認早期 8443 Dart HTTPS 由本人架設；UI 組員確認僅使用 ngrok 網址連線，未另外安裝自簽憑證。SQLite 虛構資料及測試帳密未重用的確認維持有效。這些是人工聲明，不是對所有未知裝置的技術掃描結果。
- 使用者明確核准只移除 CurrentUser\CA、LocalMachine\CA 中 thumbprint 6933F869D0559B3D5055E9FC7EF2FC0C1447769E。移除前重新核對：thumbprint 完全一致、無私鑰、Subject=Issuer、有效期 UTC 2026-03-31 12:53:42 至 2027-03-31 12:53:42，符合歷史 server.crt。
- 執行 CurrentUser 精確 Remove-Item 時 Windows 回報「存取被拒」；程序停止，未嘗試 LocalMachine 移除，未改用其他工具繞過。隨後確認兩個指定項目均仍存在，清理尚未完成。需使用者以目前 Windows 使用者身分開啟系統管理員 Windows PowerShell，按同樣身分檢查後精確移除；不得刪除整個 CA 存放區或其他憑證。
- 8091、8092、8093、8094 首頁均 HTTP 200；未重啟服務、未操作 8085 或雲端。HEAD 保留 e9f96ef266ffec3dc20d9ceceabed311efacf2b4，未暫存／提交。
- 已知 UI 組員安裝疑慮依人工確認解除；未提供資訊的其他個人裝置或未登記部署無法全面確認，本輪不重複掃描。現有證據未指出仍使用舊私鑰的部署，不將此未知範圍描述為已知仍受信任或仍使用。
- 剩餘 Push blocker：CWA 舊碼撤銷未確認；已授權的本機 TLS 清理因 Windows 權限尚待人工完成及確認不存在。歷史洩漏事實不因刪除本機憑證而消失，不應重新使用兩把歷史 TLS 私鑰。

## STEP 12.3 A：TLS 清理完成確認（2026/11/30）

使用者已以系統管理員 PowerShell 執行清理。本輪唯讀 Test-Path 確認 CurrentUser\CA、LocalMachine\CA 中 6933F869D0559B3D5055E9FC7EF2FC0C1447769E 均不存在；8091～8094 首頁均 HTTP 200。使用者本人架設早期 8443；UI 組員確認只用 ngrok 網址、未安裝自簽憑證。依已知部署未引用及本機殘留已移除的證據，解除本項已知 TLS Push blocker；不把未知裝置全面宣稱已檢查，也不否定遠端歷史私鑰暴露。兩把歷史私鑰不應再使用。未重新掃描、改其他憑證、重啟服務或操作雲端。歷史 SQLite／測試帳密依人工確認已解除；歷史 CWA 撤銷仍待原 UI 持有人確認，現用碼未變。STEP 12.2 暫緩、不 Push。

## STEP 12.2 放行依據（2026/11/30）

原 CWA 持有人回覆「已刪除」；使用者理解為平台撤銷但未獨立驗證失效，明確接受此殘餘風險作本次交付依據。未呼叫舊碼、未改現用碼，不把此回覆寫成已技術驗證撤銷。歷史 SQLite 虛構、帳密未重用及已知 TLS 清理確認沿用；GitHub 遠端歷史暴露／未知裝置限制仍保留。本輪僅在無新增秘密且遠端無分歧、針對性驗證通過時允許 integration 分支 Push，PR 保持 Draft；不等於正式 Writer 或公告發送授權。

正式公告公開信任 keyId 0x01 更新為使用者交付的新公鑰；未取得、讀取或操作正式私鑰。舊 keyId 0x01 簽章不能用新公鑰通過驗證，新 APK 尚待同步；不刪舊公告、不偷偷接受舊 key 作為新發布信任。公開金鑰不是私密憑證；測試向量與 Staging 測試 key 保留。
