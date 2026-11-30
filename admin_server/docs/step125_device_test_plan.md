# 2026-12-01 晚間真機整合清單

現可用：https://hucares-admin.web.app（Reader）；原正式網址備援。本輪無需再登入Codex專用Chrome。只回報結果，不交付帳密、Token或私鑰。

準備至少三台Android：Reporter斷網、Relay中繼、Gateway可上網；定向公告可另以第四台非收件者做拒解驗證。記錄每台APK commit/checksum、Android版本、使用合成測試居民帳號的原UID與裝置Handle；不要在報告放電話／醫療資訊或正式個資。手機project應bitchat-android-disaster-app，database(default)，不能接demo/staging；新公鑰keyId01與main fa03aea一致。公鑰已在原始碼不代表手上APK已更新。

|順序／階段|操作|預期與通過條件|
|---|---|---|
|1 版本|確認APK版本、Firebase project/default、新公鑰；開BLE／附近裝置／定位與通知必要權限|各機設定一致；不輸出金鑰或Token|
|2 Reader|本人既有管理員登入；居民用原有App註冊／登入後核對管理端UID與最新資料|不是把Gateway當Reporter；未知欄位顯示未提供。不新增管理員或重設原帳號|
|3 居民健康/SOS|由本人批准的小量測試居民送輕傷／SOS、補GPS、撤回、再求救；記錄時間／Handle|管理端讀實際health_reports最新狀態；撤回≠獲救、安全≠救援完成；來源無GPS仍在列表。此為原App正式寫入，需本人同意測試帳號與情境，不由Codex建立正式合成紀錄|
|4 BLE|Reporter關網路，調整距離讓Reporter不能直達Gateway；Relay中繼，Gateway上傳|驗證實際多跳證據；不能只看TTL推算路徑。管理端Mesh驗簽、上傳者／原Reporter、報告／上傳時間分清|
|5 來源/地圖|健康頁、指揮中心、救難／事件頁核對同秒狀態SOS E7位置；再送不同時間回報與無GPS|只有唯一登記＋公鑰驗簽及ADR0010完全符合才雙來源呈現；不同回報分開。查看Mesh來源重新取Handle最新快照，不是完整歷史|
|6 需Writer放行|管理員開始／確認完成SOS、健康或已驗簽Mesh協助，填確認方式／備註；刷新歷史|Token/admins、expectedVersion、clientRequestId有效，狀態／稽核更新；不改居民傷勢／互助、不聲稱手機同步管理進度。未放行時按鈕停用，不算失敗|
|7 需物資Rules/Writer放行|由管理中心批准盤點／新增必要品項；居民申請；先開始、再部分出庫、剩餘完整出庫|開始不扣、實際出庫才扣，部分不足不能完成，不覆寫現有18筆型錄與庫存。既有極大數量只記錄，不修／刪|
|8 需物資Rules/Writer放行|居民pledged；實物到管理中心後管理員輸入實收；重複確認及居民取消／刪除|只有實收加庫存，保留承諾qty與實收量，重複不重加；實收後Rules拒絕取消／刪除，庫存與稽核同交易；開始處理不扣庫存|
|9 需公告獨立放行|持有人自行選私鑰，預覽廣播及UID/Handle定向；原App驗簽／解密|新APK、Rules、Hosted發布接線及明確發送授權缺一不可。先一則小量，不干擾其他實驗；非收件機不能解密|
|10 需公告獨立放行|離線收公告、讀取、恢復網路回條；更正、單筆／整批撤回，並行重複操作|已發布／送達回報／已讀分開；無回條是未知。只一個取代鎖，沒有刪原公告；舊Python未同步不可操作更正撤回|

失敗排查先記錄時間、來源、非秘密錯誤碼與步驟：HTTP401檢查Auth過期／project；403檢查角色、目前唯讀模式或Rules，不升權繞過；FAILED_PRECONDITION保留索引錯誤類型；Mesh查raw驗簽、公鑰登記歧義、reportTime與Gateway網路；GPS未知不可補0,0。交易409先重讀詳情及最新版本，未知提交用原clientRequestId查結果，不能換ID盲目再扣。

UI-01～04與極大數量待辦見step125_ui_followups.md。資料不足的分類保持待驗，不填假資料。未做Android／BLE的項目仍待人工，不以本輪19 Flutter／51後端或合成回條冒充真機完成。

給組員的簡訊：請帶main fa03aea對應的新APK與checksum、三台可作Reporter/Relay/Gateway的手機，確認正式project/default與新keyId01公鑰。先測Reader與既有健康／SOS、斷網多跳；管理端Writer與公告仍待分階段放行。不要新增送達按鈕或SOS欄位。型錄由管理中心管理，後續規則會禁止改inventoryQty、實收後取消/刪除；Python更正撤回需同commit加replacements/current鎖。手機測試請勿提供密碼、Token或私鑰。


## STEP12.6補充：分開放行與失敗處理

- 現在先執行前述1～5的版本／Reader／BLE核對；管理端公開Writer仍未開，不把停用按鈕當失敗。注意production-readwrite目前的SOS來源切換問題，修正前不可直接切公開站。
- A私有Writer gate=false通過只算基礎設施準備，不是實際出庫成功；不建立正式合成交易測試資料。
- B業務放行且來源接線修正後，再以本人批准的小量實際案例：先SOS/健康處理與歷史，確認傷勢不被改；再物資開始→部分出庫→完整出庫，最後pledged實收→庫存增加→重複收貨/出庫防護。每步重讀詳情及稽核核對；不要為顯示效果改既有數量。已實收取消/刪除須Rules拒絕；部分出庫取消政策未定的情境先不執行。
- C公告獨立放行後，確認新APK keyId01、Firebase project/default及測試收件裝置；持有人自行選檔簽小量廣播→定向→非收件者拒解→離線中繼／恢復回條→更正／撤回。Python未同步時不能用舊工具更正撤回。發布成功、送達回報、已讀分開。
- 公告gate可在business gate=false時單獨運作；關公告gate後即使UI仍顯示舊能力，Rules仍拒絕且不留部分pair，刷新歷史更新可用狀態。關gate不撤回舊公告。
- 401由正常Auth流程重新登入（不交付Token）；403先查相應gate/期限/角色/Rules，不升權繞過。409先重讀版本；未知提交保持原clientRequestId或messageId核對，不改ID盲目重扣。異常時先停相應gate，保留稽核、現有資料與來源，不Cleanup或回補庫存。
- APK、實際BLE多跳、手機公告接收／解密／回條仍待人工，80/25/16/17的本機測試不能代替。
