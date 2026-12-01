# STEP12.11｜正式公告安全放行準備（2026/12/1）

結論：公告接線及候選Rules可供一次性核准；本輪沒有部署Rules/Cloud Run/Hosting、沒有建立或啟用正式公告gate、沒有發布公告。正式業務Writer及其12/2期限保持不變。不是Android/BLE真機驗收成功。

## 目前實際部署

| 項目 | 證據/判定 |
|---|---|
| 正式主站 | https://hucares-admin.web.app；Hosting release1796103803805000/version1c1f610ae792cc03 |
| Runtime revision | hucares-admin-production-business-step1210-weather |
| 已部署映像 | sha256:67b8de5b44b24d13a8eefad7a4976a302ae2ed4b8f8709935150edcae673ed58；STEP12.9最小建置manifest證明目前production_notice_policy.dart與入口原始SHA一致 |
| 後端接線 | 已包含getProductionNoticeCapability及正式User-Rules路徑；DEPLOYMENT_PRODUCTION_NOTICE_ENABLED=false |
| Hosted Web | STEP12.10編譯ADMIN_PRODUCTION_NOTICE=false，因此不能只改後端gate就開始發布；需核准發布本輪準備的公告profile Web |
| 獨立Firestore公告gate | production-notice文件尚不存在，不能宣稱已藉Rules封鎖Python |
| 正式Rules | 83d9fa97-0526-4f4d-946e-78bd7bfc0eb9，LF SHA087ac6b7f409a821542712251384adda0b5beb85be1e6fd6ba62cd8f3180263f；業務保護已部署，公告仍是舊版 |
| 業務gate | enabled=true，expiresAt=2026-12-02T15:59:59Z；未修改；canonical=false |

因此目前是「後端已有功能、Web及公告權限未放行」，不是公告已全面可用。正式舊Rules不讀新gate，持有admins身分的舊工具仍可能寫公告；前端關閉不能當全域保護。

## 實際沿用的公告機制

NoticeRepository.request: production profile每次commit先重新查能力，再直接以Firebase ID Token向Firestore :commit，不把私鑰或commit交Service Account。publish沿用成對create-only、相同ID重試比對、replacement current鎖、原子多筆、歷史及回條；未改wire、Ed25519、X25519/HKDF/AES-GCM或Android契約。每則最多5裝置，Flutter正式操作每批最多2則並檢查Rules呼叫預算；這不是對所有任意管理工具的每日配額。Rules檢查單則/鎖與存取限制，不能辨識Token來自哪種工具。

簽章驗證仍由Android/Dart實作執行；Firestore Rules不能做Ed25519驗章，成對與header一致性不是密碼學驗章。正式私鑰與admins/Rules是不同防線。不得使用SA繞過公告授權。

## 本輪最小安全修正（沒有改UI外觀）

原流程等到預覽/網路發布整個prepare結束才在finally清Key；撤回的前置網路查詢及已取代早退也在finally之外。收緊為NoticeSigningKey.useOnce包覆一個完整簽章批次，成功或例外都先零填可控seed並釋放參照，預覽/發布/同wire重試不再需要私鑰；整批撤回同樣在所有子公告簽好後清除。把撤回前置查詢/早退納入try/finally，補mounted防護。登出、session變動、dispose、刷新、切換頁籤原清除機制保留。

手動選檔只在瀏覽器讀取；picker取消/完成移除input與value，不送後端/Firestore/Secret/持久儲存。不能保證Dart/JS或加密套件產生的不可變暫存/GC立即物理抹除；沒有宣稱絕對記憶體清零。本輪只使用合成測試seed，沒有搜尋/讀取/輸出/複製/備份正式私鑰。

## 最新main與公鑰

Android遠端main仍fa03aea4cf81e1387b71b9848d83d20805f39bf1（committer 2026-11-30T15:24:51Z）。只下載指定公告公開檔案至忽略證據目錄，沒有改其他組repo。

- AdminNotices.install → AdminKeyTable.PRODUCTION；app/src/main/java/com/bitchat/android/adminnotice/AdminKeyTable.kt的0x01、tools/admin-notice/admin_public_keys.json與管理端notice_wire.dart相同。
- 公鑰dada83f076380720009b348a533b2e42ffe0cd91d2418719acb2e4a757e8c579；raw32bytes SHA256 fingerprint：0cb37b0806507044ac1324fbf6634509e5b508a1f546073c13cea167132a8288。
- [Android固定版本信任表](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/app/src/main/java/com/bitchat/android/adminnotice/AdminKeyTable.kt)與[Python工具](https://github.com/dioispen/cares-mesh-app-android/blob/fa03aea4cf81e1387b71b9848d83d20805f39bf1/tools/admin-notice/admin_notice_tool.py)。實際安裝APK是否含此公鑰仍待本人核對。
- 相同keyId換新公鑰不會自動讓舊公鑰公告恢復可信；保留舊紀錄，不刪公告、不加入舊私鑰或自動改簽章。

## Rules與Python判定

沿用完整step126_notice.rules.candidate，LF SHA5a80732c29cbfbd46c883224c94af954cb2ff98642e811b6a9d63f5cac1036c2。相對目前業務Rules，16個非公告collection區塊（含receipts）完全相同；庫存、型錄、實收receipt與取消/刪除限制保留。只加入公告gate、成對/header/actor一致性、replacement current create-only鎖並禁止公告刪除；非管理員/覆寫/孤兒pair拒絕。

gate關閉或到期時，新wire/record/鎖對所有正常Firebase使用者工具拒絕；歷史、Gateway讀取及原有回條規則不變。不把這個結論擴大到IAM管理員或已外流私鑰直接BLE注入。控制gate只能由核准運維配置，居民與管理員client均不可自行寫。

Python main仍沒有取代鎖：notice_writes:142、一般send提交:390/481；replace_problem:564與check_correction:581只是事前查詢；cmd_revoke:621/commit:688也未建立鎖。普通broadcast/targeted成對發布在gate開時相容；舊更正/單筆及整批撤回在新Rules下403整批拒絕。不放寬Rules，不宣稱能區分Flutter/Python。同一Token可組合相同合法commit，安全來自鎖/權限，不來自工具品牌。

Python同步的精確payload、create-only current、同一commit與重試要求沿step126_python_handoff.md；該管理端adapter僅供Emulator，不能宣稱通訊組CLI已修好。今晚優先Flutter，舊CLI更正/撤回被技術拒絕，正常pair仍可能使用。若要求完全禁止Python而允許同Token的Flutter，既有契約無法做到，不以口頭約定冒充控制。

## 驗收分類

後端Policy/Auth 17通過；一般Flutter/Rules/Python-Dart並行/加密/金鑰/UI 23通過；Hosted公告production-readwrite 17通過。最後mounted防護只重跑受影響金鑰/UI 5項；另補回條後只重跑該Rules案例1項，均與前面重疊不灌入唯一總數。所有測試均Mock或獨立demo Emulator、合成key，0正式公告。

新測試額外證明：Python raw targeted/correctionLegacy/帶鎖correction在gate關時403，wire/record/current均未部分落地；過期拒絕；gate恢復後帶鎖更正成功；再次關閉後撤回拒絕、原公告仍可讀；關gate時合成居民仍可寫本人回條、管理員可讀但不能冒寫其他UID的回條。候選的供應Rules測試證明拒絕居民庫存/Seed及實收後修改，保留正常請求/捐贈。既有V1向量及Python真正並行結果沿本輪測試，非Android真機成功。

最終scoped分析0 error/0 warning/17個既有風格info（analyze因info回傳1，不誤稱零lint）；新增回條測試另行dart analyze無問題。format/diff通過。本機Web候選38檔掃描無敏感格式及錯誤endpoint，正式公開金鑰相符；2次本機build（最後mounted防護是在第一次build期間加入，第二次為最終來源），0 Linux Build，沒有發布。本輪安全修正只在本機/Commit，正式線上仍舊Web，待本輪提案核准後才發布。備份/Git結果見step1211_change_inventory.json。沿用891/193完整驗收，不重跑大回歸。只準備本機公告Web，沒有Linux/Cloud Build、部署或雲端資料變更；Billing/預算/min0max1保持不變，正式業務服務的正常使用仍可能計費。

正式放行精確清單見step1211_release_request.md；本人操作流程見step1211_device_test_plan.md。完成本輪後停止，等待一次正式公告放行核准。
