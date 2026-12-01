# 今晚依序操作清單（STEP12.8）

主站：https://hucares-admin.web.app；原正式網址備援。以下是人工計畫，不代表本輪已操作手機或寫正式資料。手機向正式Firebase送資料也需本人批准的小量帳號/案例；不大量Seed、不改舊庫存、不交付密碼/Token/私鑰。

R=管理端不需Writer；W=需業務Rules/Writer放行；N=公告獨立放行；A=確認最新APK；3=至少三台手機。

|順序／條件|操作與預期|失敗先查|
|---|---|---|
|1 R/A|記錄APK commit/checksum、正式project/default、新keyId01；確認BLE/定位/通知權限|源碼main fa03aea不等於手上APK已更新；AdminKeyTable.kt/打包設定|
|2 R|居民正常登入，管理員查UID/用戶/健康詳情；Gateway不冒充Reporter、缺欄位如實顯示|Auth、admins、users/{uid}；401正常重新登入|
|3 R/A|手機小量送健康/SOS、無GPS、撤回、再次求救；讀最新health_reports。撤回≠獲救，健康安全≠管理完成|送出結果、UUID、時間、sos/status；重新整理，不補假座標|
|4 R/A/3|Reporter斷網→Relay→有網Gateway；距離避免直達Gateway，切斷Relay作對照|BLE權限/連線、MeshGatewayRuntime、Handle/簽章/網路；TTL不是精確跳數或路徑|
|5 R/A/3|跨指揮/事件/健康/救難查來源與位置，再測新/重複/延遲封包|只有UID可靠＋ADR0010時間/status/sos/E7全符合才雙來源；不以UID合併週期，無GPS仍列表|
|6 私有驗證|本人執行step128_private_check.py一次；隱藏輸入既有密碼，期望合法讀取＋4項前置gate拒絕、公告停用|step128_acceptance錯誤碼；不要求登入Codex Chrome、不傳Token|
|7 W/A|健康SOS/Mesh快照開始→確認方式/備註→完成，刷新歷史；不改傷勢/SOS/互助|gate/期限、health/mesh模組、reportRevision/snapshotKey/expectedVersion；canonical先保持拒絕|
|8 R/A；交易W|先確認18品項正常顯示；居民申請/承諾；管理員開始→部分出庫→完整出庫→完成|開始不扣、實際出庫才扣、剩餘不足不能完成；查supply_requests/pledges、totals與交易紀錄|
|9 W/A|實物收到才填實收；重試同一操作；居民再嘗試取消/刪除|只實收加庫存，承諾/實收分開，重試不重加；receipt存在後Rules拒絕取消/刪除，不只藏UI|
|10 N/A|持有人手動選私鑰，小量廣播與UID/Handle定向；非收件機對照|APK新公鑰、admins、Rules/gate、裝置noticePublicKey及Handle唯一性；不使用SA發布|
|11 N/A/3|離線公告中繼、閱讀→恢復網路回條→更正/單則及整批撤回|已發布/送達回報/已讀分開；無回條=未知；新pair＋取代鎖原子、不刪舊公告；舊Python缺鎖應拒絕|
|12 R|登出再登入、八頁回看、整理通過/失敗/未測|空資料不冒充完整驗證；無手機/BLE者仍待人工，不填假統計|

三台手機可先完成Reporter/Relay/Gateway，再輪換角色做定向非收件者驗證；若要同時維持路徑與額外非收件對照，建議第四台。

## 異常處理

401正常Auth重登；403分清Cloud Run IAM、admins、功能gate/期限、Rules，不升權繞過。409重讀版本；未知提交保留原clientRequestId/messageId查結果，不換ID盲目再扣/再發。FAILED_PRECONDITION保留索引錯誤類型交持有人，不廣泛部署索引。讀失敗不是0件。

疑似重複扣庫存或資料不一致，先停操作，由已核准運維關對應gate並保留稽核，不Cleanup、不回補/歸零。部分出庫後剩餘取消政策未定，先不作破壞性取消測試；已實收取消拒絕必須實測，不能避開。

## 可轉傳組員

請帶main fa03aea對應APK/checksum及至少三台手機，確認正式project/default、新keyId01。先做Reader健康/SOS及斷網多跳；Writer與公告尚未開。18品項時不做Seed；空型錄Seed遭拒後仍監聽，請確認實機能正常顯示既有型錄，不開回居民庫存寫權。公告新Rules會強制pair與取代鎖；舊Python正常pair可相容，但缺鎖更正/撤回會拒絕，請確認接受共同Rules限制或同步工具。不需新增SOS ID、手機進度、送達按鈕或封包欄位，勿傳帳密/Token/私鑰。
