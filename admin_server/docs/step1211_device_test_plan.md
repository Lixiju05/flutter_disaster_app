# STEP12.11｜今晚公告真機最短流程（待本人操作）

前置：正式Rules/配置/Web/notice gate另行核准放行。業務Writer有效不代表公告已放行；尚未核准前只核對版本/公鑰/裝置登記。不提供任何密碼、Token或私鑰給代理。

|順序|本人/組員操作|通過條件及排查|
|---|---|---|
|1|記錄實際APK commit/checksum、正式project/default與keyId01|新公鑰dada83f0…7e8c579；raw32bytes SHA256=0cb37b0806507044ac1324fbf6634509e5b508a1f546073c13cea167132a8288。原始碼main相同不等於APK相同|
|2|至少3手機：測試居民A、非收件B、有網Gateway C；核對reporter_handles/{uid}/installations/{handle} noticePublicKey|UID/Handle精確、key有效、裝置去重；冒領/公鑰不一致或任一目標無有效裝置則不發。不把Gateway認為收件者|
|3|正式站登入既有管理員，手動選本機正式私鑰|前端驗公鑰配對；只分頁記憶體，簽章批次完立即清除；不拍私鑰或上傳，下一操作須再選|
|4|**先確認全體廣播測試範圍及時間**後由本人發短測試公告|避免非測試使用者誤收；無法確認範圍先只做定向。手機驗章/通知與App內容正確，發布不等於已送達|
|5|指定UID/Handle發A，B不選；內容UTF8≤300bytes/≤24h|A正確解密，B無法解密，錯key拒絕；每則最多5裝置，超過分批，本管理端最多2則/10裝置|
|6|A斷網、BLE中繼B、Gateway C；觀察離線收件|至少3台、BLE權限與實際連線、A無網C有網；不能把同網Firebase收件宣稱BLE多跳。保留來源/時間記錄|
|7|A開啟訊息後恢復網路，查deliveredAt/readAt/via|送達與已讀分別記錄；離線SDK排隊可晚同步。尚無回條不代表沒收到，廣播不展示虛構逐人送達率|
|8|本人更正廣播/定向，再單則及整批撤回|新messageId/replaces及current鎖原子；定向更正仍加密；撤回是簽章空廣播不是刪文件。已撤回/已取代原公告再操作應拒絕|
|9|本人受控驗重複提交、未知回應重試、兩管理員競爭|相同ID/wire重試只一批；同original更正/撤回只有一方成功，失敗方無孤兒pair；保留確認結果，不能換新ID盲目重送|
|10|測試結束|記錄成功/失敗/待驗、APK、非私密messageId；按需要關獨立notice gate，不刪文件、不改業務gate期限。到期自然拒絕新發布，不自動撤回歷史|

上述全部仍待真機；本輪Emulator/Mock只證明程式/Rules相容。手機通知可能受OS權限/省電限制，先檢查App收件/驗章，再查系統通知權限；定向失敗檢查安裝key/UID/Handle，403檢查admins、notice gate/期限、pair與鎖，請勿改走SA。

給通訊組短訊：main fa03aea之0x01公鑰已與管理端核對，請帶含新key的APK/checksum與至少三支BLE手機，確認測試帳號noticePublicKey。新Rules擋孤兒pair及重複取代，你們Python一般pair可用，但更正/revoke須同一commit新增admin_notice_records/{oldId}/replacements/current create-only鎖（schemaVersion1/replacementIds/batchId/createdBy/server createdAt）；未同步會403，今晚優先Flutter，不改wire/加密。請先確認廣播測試受眾/時段，不傳私鑰或Token。完整payload沿step126_python_handoff.md。
