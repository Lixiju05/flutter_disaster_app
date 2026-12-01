# 剩餘阻礙

**STEP12.2 Push 尚未放行（2026/11/30 人工確認更新）**：

- 歷史 CWA：與現用碼不同；原 UI 持有人撤銷仍待確認，保留 Push blocker。
- SQLite／測試帳密：使用者確認全為自行建立虛構資料、帳密未重用，解除此項人工確認 blocker；不重新提交執行資料庫。
- 歷史 TLS：2026/11/30 已唯讀確認使用者管理員操作後，CurrentUser\CA 與 LocalMachine\CA 指定 thumbprint 均不存在，8091～8094 HTTP 200。依本人架設早期 8443、UI 組員未安裝自簽憑證、現行部署未引用之證據，解除已知 TLS blocker。保留未知裝置未全面查證與 GitHub 歷史暴露限制；歷史私鑰不可再使用。

本輪未新增敏感歷史、未再修改憑證、未改 ngrok 或 Push；兩份文件修改需納入後續明確交付清單，不能假定已在既有 checkpoint。詳細證據見 step121_security_audit.md 的 STEP 12.1 A 補充。

正式讀寫另需：庫存Seed與居民寫入權責、交易後取消政策、admins／admin_roles授權、正式索引／IAM／Rules及Python取代鎖同步。Mesh是快照，Handle不是event ID，TTL不是精確hop count；無完整路徑與手機救援進度同步。

公告單則最多5裝置（V1 wire）；目前Staging guardedReplacements在notice_repository.dart及controlled_notice.dart限制單次原子2則／10台。這不是V1全協定只能10台；production本輪不開寫，未來需獨立Rules存取預算與批次原子策略審查，不能直接去掉上限。

Android/BLE三機以上的中繼、Gateway、斷網回復、非目標不能解密及手機回條仍待人工。

最終操作確認：TLS 精確清理已確認；8091～8094 均 HTTP 200。三項歷史 blocker 中僅 CWA 撤銷待原持有人確認；STEP 12.2 依使用者要求暫緩，未 Push。正式部署另依 step123a_production_preflight.md 的獨立門檻，不因歷史 blocker 解除而自動開啟 Writer。

## STEP 12.2 授權更新

使用者接受原 CWA 持有人「已刪除」但未獨立驗證失效的殘餘風險，授權無新增敏感內容、測試通過及無 remote divergence 時 Push integration。歷史三項不再作為本次 Git 交付的未決人工 blocker；不代表秘密從遠端歷史消失或已技術證明舊碼撤銷。STEP 12.3 A 的「暫緩」已由本輪明確授權取代。正式 Writer／公告及 Android 真機的安全門檻仍有效。
