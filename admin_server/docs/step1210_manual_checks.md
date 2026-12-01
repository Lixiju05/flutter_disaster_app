# STEP12.10｜今晚人工及真機驗收（全部待本人執行）

使用 https://hucares-admin.web.app ，既有正式管理員自行登入。不要傳送密碼/Token，不需Codex專用Chrome。一般手機資料由本人/組員正常操作產生；代理本輪不做正式交易。不將空資料查詢或合成Mesh視為端到端成功。

| 順序 | 操作/預期 | 失敗檢查 |
|---|---|---|
| 1 | 登入、八頁、搜尋/篩選、詳情/地圖、登出重登；新增業務入口顯示可操作，公告仍停用 | 硬重新整理移除舊快取；project、admins角色、API401/403/503、版本 |
| 2 | 災害資訊切地區，確認CWA實際更新時間；不把缺配置/錯誤當0或假資料 | CWA Proxy回應、Secret版本1引用、runtime權限；不把Key貼至對話 |
| 3 | 手機一般網路SOS及健康回報；管理端姓名/UID、時間、來源/位置正確，無GPS仍在清單 | APK實際commit、project/database、health_reports原始欄位 |
| 4 | 至少3台Android，斷網A→中繼B→有網Gateway C；檢查驗簽Mesh位置/來源、重複及延遲封包 | BLE權限/版本、各機網路、Gateway/Reporter Handle、公鑰證據，不把Gateway當居民 |
| 5 | 支援的健康/Mesh開始→完成，記錄確認方式/備註、歷史管理員/時間；重複按鈕不重做 | clientRequestId、expectedVersion、gate期限；canonical安全拒絕是預期限制作為限制記錄，不改來源繞過 |
| 6 | 真實需求：開始不扣庫存，部分發放只扣實發且剩餘不能完成；完整出庫後核對稽核 | 庫存不足/版本409、已取消狀態、requestId；不自行更改Android資料 |
| 7 | 真實pledged/delivered捐贈：實際送達後管理員輸入實收並確認，增庫存一次；承諾與實收分開 | receipt存在、版本、來源/交換ID、已取消；未驗證offline offer不可直接入庫 |
| 8 | 檢查交易歷史、重試/重複操作與實收後取消/刪除拒絕 | 保留實際交易與稽核，不清庫存/刪資料；不反覆壓測 |

正式資料不足的項目保持「待人工」，不能標成功。手機更新健康安全、互助完成與管理端完成互不代替；撤回不是已救援。沒有完整穩定SOS lifecycle及手機讀管理進度仍是限制。公告廣播/定向/更正/撤回/BLE接收/回條另行核准與新公鑰APK驗收，本輪不發。

## 12/9總審延期是待辦，未授權執行

目前到期台灣2026/12/2 23:59:59（UTC15:59:59），在精確到期時active/commit護欄拒絕；冷啟動載入過期配置也可能失敗，不能假設只按鈕失效或自動回Reader。既有Reader備援網址仍可用，必要時按回滾恢復主站。

ProductionWritePolicy只容許距當下最長7天的新grant。不能在12/1直接填12/9，也不能只改Firestore期限。延長須本人另外核准：

1. 確認12/9實際結束時間、until UTC及新approvalId。
2. 以gate=false暫停；保留相同映像（不需Linux Build），新revision同步DEPLOYMENT_PRODUCTION_UNTIL/APPROVAL；維持canonical=false及公告false。
3. 固定gate文件CAS同步expiresAt/approvalId、其餘身份不變，再核對READY/權限/拒絕，最後enabled=true。環境/gate不一致應拒絕，不放寬匹配檢查。
4. 若要求12/9 23:59:59，剛好要到12/2 23:59:59才進7天窗口，會與本次到期相撞。建議另核准兩段：12/2到期前先橋接至12/8，12/3再更新至12/9實際結束；或確認較早的總審結束時間後於合法7天窗口內續期。需要配置revision與短暫維護安排，不自動續期。

## 公告獨立放行條件

新keyId0x01公鑰與實際APK一致；成對wire/record、取代鎖/冪等、Python工具同步或可靠限制、Rules正反向及回滾、新APK驗章/定向解密測試、本人明確公告授權。私鑰由本人手動選檔，僅分頁記憶體、簽章後清除；不得交後端/Secret/Git。本輪沒有接觸任何正式私鑰。
