# STEP 9.6 API 補充

沿用POST原入口與Firebase管理員Bearer Token，每次角色／啟用狀態與操作權限驗證不變。本輪僅本機Emulator驗收。

## 協助者

getHealthReportHandling、getRescueUsers.mutualAid保留原helperUid，新增helperIdentifierType（firebase_uid / unknown / null）、helperProfileAvailable bool。helperName為向後相容仍可能存在，但所有互助UI不再直接以其作協助者身分顯示。列表可縮短UID、詳情顯示完整UID。

僅helperIdentifierType明確且users/{helperUid}精確存在時提供查看用戶資料，呼叫 `{"type":"getFirebaseUserById","uid":"synthetic-helper-uid"}`，不傳姓名查詢；回傳uid不一致或查詢失敗顯示錯誤。資料存在不等於後端已驗證實際接案者的不可否認身分。

## 管理員確認結果

```json
{"type":"completeSosEventProcessing","sosEventId":"synthetic-event","expectedVersion":1,"clientRequestId":"stable-operation-id","confirmationMethod":"hospital","note":"[救援確認：已確認用戶送醫] 合成確認備註"}
```

```json
{"type":"completeHealthReportProcessing","uid":"synthetic-user","reportRevision":"current-opaque-revision","expectedVersion":1,"clientRequestId":"stable-operation-id","confirmationMethod":"phone","note":"[救援確認：已電話聯繫確認] 合成確認備註"}
```

confirmationMethod只屬管理端，列舉 phone / onsite / helper_report / hospital / other。提供時只允許完成操作，需有效列舉及非空note；note上限500。UI強制選方式，other還需補充說明，備註先加可閱讀確認方式前綴。

為保留既有API契約，未提供confirmationMethod的舊呼叫仍相容，不能把這類舊操作標成已有確認方式；歷史欄位缺失為null，不補造證據。若未來要求所有外部呼叫一律必填，需先升級既有CLI／客戶端再收緊契約，本輪沒有偷偷破壞舊客戶端。

SOS：handling保存note與confirmationMethod，actions同交易保存確認方法、備註、管理員UID及伺服器actedAt。讀取白名單同步擴充，仍只能寫handling與actions，禁止改resident。相同clientRequestId若確認方法或note不同，409 SOS_IDEMPOTENCY_CONFLICT；成功回應沿用原operation_result。

健康：沿用note，handling及health_report_operations同交易保存confirmationMethod，history新增reportId；getHealthReportActions只回傳同精確事件的紀錄（舊資料僅容許同目前revision），不再把同UID不同事件混為一次救援。來源報告安全但同事件已有processing時，不自動完成，仍可由管理員確認結案；安全且無進行中案件仍不允許新開始。

401/403、版本衝突、過期reportRevision、重複操作、交易失敗與已撤回限制均保留。未知提交結果重用同clientRequestId與相同確認內容；409重查狀態及歷史，不盲目換ID再次提交。SOS撤回的新操作仍409 SOS_WITHDRAWN，與完成無關。

## 相容性與資料儲存

未新增SQLite Schema或用戶端狀態。新獨立健康handling仍在health_report_handling，使用UID與精確reportId計算穩定文件key；讀舊key僅在目前revision能精確對應時相容。沒有執行正式Migration，舊資料不刪、不猜、不重寫。現有getFirebaseHealthReports、getFirebaseSosReports、物資A模式、出庫／收貨及通知API不變。
