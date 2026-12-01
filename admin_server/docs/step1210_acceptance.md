# STEP 12.10｜正式業務 Writer 放行（2026/12/1）

依使用者明確核准執行；只更動正式部署控制與接線。本輪正式業務資料寫入 0、公告發布 0，沒有建立測試 SOS、健康回報、型錄、庫存或捐贈。

| 項目 | 實際結果 |
|---|---|
| 主站 | https://hucares-admin.web.app |
| Project / database | bitchat-android-disaster-app / (default)，asia-east1 |
| 業務服務 | hucares-admin-production-business |
| Revision | hucares-admin-production-business-step1210-weather |
| 映像 | asia-east1-docker.pkg.dev/bitchat-android-disaster-app/hucares-admin/backend@sha256:67b8de5b44b24d13a8eefad7a4976a302ae2ed4b8f8709935150edcae673ed58 |
| Hosting release | sites/hucares-admin/releases/1796103803805000 |
| Hosting version | sites/hucares-admin/versions/1c1f610ae792cc03 |
| Gate | enabled=true，approvalId=prod-20261201-evening |
| 到期 | 台灣2026/12/2 23:59:59 = 2026-12-02T15:59:59Z |
| canonical / 公告 | DEPLOYMENT_SOS_WRITES=false；兩個公告旗標維持false |
| 備援 | https://bitchat-android-disaster-app.web.app；Reader revision hucares-admin-production-00003-h4m 保留 |

## 實際雲端變更

1. 既有單一 Secret `hucares-production-cwa` 的版本1，新增 `hucares-prod-business-runtime@bitchat-android-disaster-app.iam.gserviceaccount.com` 的 resource-level `roles/secretmanager.secretAccessor`。沒有讀取或輸出Secret payload，沒有新Secret版本，沒有複製Key到前端或Git。
2. 相同已驗證映像建立氣象環境配置revision，加入CWA_WEATHER_ENABLED=true及CWA_API_KEY Secret引用；Reader/Writer代入、專案/資料庫與其他安全配置保持不變。新revision的安全啟動事件證明實際runtime代入Writer並GET固定既有gate文件成功。
3. 僅Writer服務新增allUsers roles/run.invoker；沒有專案層公開授權，Firebase Token/admins及業務服務驗證繼續強制。
4. 固定gate文件以updateTime CAS只將enabled由false改true，其餘欄位及期限逐一比對相同。
5. 僅hucares-admin站台發布38個已掃描檔案，Hosted production-readwrite、ADMIN_PRODUCTION_NOTICE=false、同源/api。沒有修改原備援站台、Rules或索引。

業務Rules仍為ruleset `83d9fa97-0526-4f4d-946e-78bd7bfc0eb9`，LF SHA256 `087ac6b7f409a821542712251384adda0b5beb85be1e6fd6ba62cd8f3180263f`。既有Writer與runtime IAM代入權限未擴大，Reader權限不變。

## Hosting調整與回滾邊界

首次Firebase CLI發布在release啟用前失敗：自動`fh-...` tag與Writer服務名合計超過46字元。Cloud Functions未啟用的查詢警告不是根因；未啟用該API。先重查舊release仍有效、流量未變，才取消自動pinTag後重試成功。

新版rewrite指向指定Writer服務網址，100%流量已核對為step1210-weather；不是自動固定tag。未來改服務流量會影響此站台API，必須同時核對流量與Hosting，回滾請用step1210_rollback.md。依據[Firebase CloudRunRewrite](https://firebase.google.com/docs/reference/hosting/rest/v1beta1/sites.versions#CloudRunRewrite)，未指定tag時使用service-wide URI。首次未完成的Hosting version保留，不Cleanup。

## 本輪證據與限制

| 層級 | 結果 |
|---|---|
| Dart到期邊界＋正式角色Mock | 7通過；精確到期拒絕、action不執行、commit拒絕、逾7天grant拒絕、非管理員/停用/錯project拒絕 |
| 氣象Proxy Mock | 5通過；固定服務、Key僅後端、逾時/冷卻、去識別化錯誤、缺配置及角色拒絕 |
| Flutter production-readwrite scoped | 10通過，0失敗/跳過；來源、能力與公告關閉 |
| Web release | 本機1次成功；38檔掃描通過；遠端main.dart.js SHA與本機相同 |
| Cloud Run外部HTTPS | 22檢查通過；readyz、未登入讀寫拒絕、無效Token、CORS正反向、方法限制 |
| Hosting HTTPS | 21檢查通過；同樣拒絕經rewrite成立 |
| 靜態/格式 | 新增到期測試dart analyze無問題；format檢查及git diff --check通過 |

本輪沒有正式居民真Token測試，不能將Mock拒絕描述為正式非管理員已逐項登入驗收。STEP12.8本人已完成合法管理員私有查詢與gate=false拒絕，沿用其證據（first_3_current_snapshots / no_data），不是新版正式with-data/真機成功。本輪外部未登入請求均在任何業務操作前401拒絕。

CWA Secret引用/權限及新runtime啟動成功，5項Mock通過；受保護Proxy的新revision實際氣象回應、正式管理員登入後八頁與交易，仍待本人正常瀏覽器驗收。不取得一般Chrome憑證、不重複要求專用Chrome登入。不得把配置成功寫成實際氣象資料已取得。

## 放行範圍

- 已提供既有健康快照/Mesh管理進度、物資申請處理、實際發放、實收及庫存稽核入口；每次仍須Firebase管理員、有效gate、版本、冪等、狀態/來源與交易allowlist檢查。
- canonical混合來源及舊linked繞行限制維持STEP12.7～12.9護欄；無可靠關聯的事件不可強制合併。健康/Mesh來源與Reader相同的程式映像未改，不重建完整手機事件歷史。
- 公告前端/後端gate均關閉，沒有部署完整公告Rules。舊正式Rules不會讀新公告gate，不能宣稱其他舊工具的Firestore公告寫入已全面被技術封鎖；正式公告另需成對Rules、取代鎖/Python相容、新公鑰APK及人工授權。
- 部分出庫後取消政策未定，不放寬現有限制、不自動回補庫存；出庫/實收只由本人及組員實際確認操作。

未修改UI-01～04、Android、正式原始業務資料、現用Key、Billing方案、NT$100預算；沒有Linux/Cloud Build、新映像/付費常駐資源。Cloud Run保持min0/max1、request-based、既有CPU/記憶體。執行/Hosting/Firestore/Secret讀取仍可能產生小額費用，預算通知不是硬上限。

詳細人工清單與12/9延期待辦見step1210_manual_checks.md；回滾見step1210_rollback.md；增量備份、Git交付與最終環境證據見step1210_change_inventory.json及忽略目錄.dart_tool/step1210。不自動進入下一階段或啟用公告。
