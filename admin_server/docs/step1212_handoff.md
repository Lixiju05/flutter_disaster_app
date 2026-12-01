# STEP12.12｜今晚本人操作與條件放行

目前 https://hucares-admin.web.app 已部署公告功能，但**notice gate=false**；可正常管理業務及讀公告歷史，不能發送/更正/撤回。先在原本一般Chrome重新整理確認頁面停用原因，不需Codex專用Chrome、不傳送密碼/Token。

## 啟用前本人一次確認

1. 實際安裝APK commit/checksum、keyId0x01新公鑰及正式project bitchat-android-disaster-app/(default)。不能只看GitHub main。
2. 測試手機/帳號/UID/Handle及noticePublicKey有效，至少三機可做BLE多跳；非指定對象測試機準備就緒。
3. 優先定向；廣播可能被正式專案登入Gateway及附近BLE裝置接收，未確認全部影響範圍就先不廣播。
4. 舊Python更正/撤回暫停；新Rules會拒絕缺取代鎖操作，不要改走SA或要求放寬Rules。一般pair不能靠工具品牌區分。

本人確認以上後，核准範圍才容許以CAS只改production-notice.enabled=true；schema1/approvalId prod-notice-20261201-demo/expiresAt 2026-12-02T15:59:59Z與runtime公告配置需一致。業務production-writer文件完全不動。**本輪不啟用，不提前或自動延長**。

## 最短真機流程（待人工）

- 正式網站登入及公告歷史/停用狀態、CWA實際畫面。
- 條件確認後開gate，由本人手動選正式私鑰，先發指定測試UID/Handle；驗指定機可解密、非指定機不能解密，發布不等於送達。
- 查看送達/已讀與via；無回條不是未收到，廣播不做虛構逐人送達率。
- 三機：A斷網、B中繼、C有網Gateway，分別確認BLE接收與恢復網路後回條同步；不是把Firebase收件當多跳成功。
- 本人更正定向公告仍加密，單筆/整批撤回建立新簽章公告及取代鎖，不刪原文；未知結果保留同批ID/wire重試，不盲目新發。
- 確認範圍後才做全體廣播；測試結束可關notice gate，保留歷史/回條與業務Writer。

實際APK、新公鑰、收件/解密/回條、BLE多跳、更正/撤回的真機結果仍待人工，不以本機/HTTPS測試標完成。正式私鑰每次簽章後清除，不交代理、不放後端/Secret/Git；新舊同keyId歷史公告相容性限制保留。

## 回滾（本輪未執行）

首選notice gate維持/改為false，保留強化Rules。必要時把business服務流量恢復`hucares-admin-production-business-step1210-weather`，Hosting恢復`sites/hucares-admin/versions/1c1f610ae792cc03`（用Firebase Console Hosting版本回滾或既有release API）。這是業務Writer版、不是把主站降回Reader；原Reader備援網址仍保留。

保留本輪前Rules `83d9fa97-0526-4f4d-946e-78bd7bfc0eb9`及外部備份；**不要自動退該Rules**，因其不檢查notice gate，會重新允許舊Python發布/刪wire。需要Rules本身修復時先關gate，採安全的公告區塊修正及影響審查，不清資料或倒退庫存安全。Gate關閉不撤回已簽公告；不得以刪文件代替撤回。

本輪未新增IAM/Secret/Build資源、不升級Billing；原min0/max1/NT$100預算維持，正常雲端使用仍可能計費，預算不是硬上限。

既有服務流量回滾精確命令（必要時才執行）：

```powershell
gcloud run services update-traffic hucares-admin-production-business --project=bitchat-android-disaster-app --region=asia-east1 --to-revisions=hucares-admin-production-business-step1210-weather=100
```

Hosting在Firebase Console確認project=bitchat-android-disaster-app、site=hucares-admin，將version1c1f610ae792cc03恢復為live；不要選原Reader站台或部署整份Firebase配置。公告gate維持false，強化Rules保留。回滾不需讀取/重新配置任何私鑰或CWA Secret。
