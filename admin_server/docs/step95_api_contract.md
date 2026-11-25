# STEP 9.5 API 契約補充

沿用 [STEP9統一契約](backend_ui_api_contract.md)；POST原入口、Authorization: Bearer <Firebase ID Token>，每次驗證有效管理員與角色。當前只驗收127.0.0.1:8086、demo-hucares-sos / puli-demo；不得把範例改成正式寫入設定。時間為UTC ISO8601 nullable，畫面以台灣時間顯示。

## SOS

`getSosEvents` 的 handlingStatus 仍是原三種handling狀態；查撤回使用 residentState=withdrawn，不把withdrawn寫進handling。pending/processing有效求救需 residentState=active。UI各卡片是已載入資料統計，不冒充全庫；Dashboard沿用全庫active統計。

```json
{"type":"getSosEvents","residentState":"withdrawn","limit":25}
```

`startSosEventProcessing`、`completeSosEventProcessing` 保留 sosEventId、expectedVersion、clientRequestId。新增規則：任何新處理動作若來源已撤回，交易回409 SOS_WITHDRAWN，不寫案件或歷史。原已成功請求的冪等重讀不新增操作。原handling與resident分開保存。

## 健康協助

```json
{"type":"getHealthReportHandling","uid":"synthetic-user"}
```

回應data新增 `effectiveStatus` string（pending / processing / completed / withdrawn / not_required / unknown）及 `effectiveSource` string（health / sos）。原 handling、linkedSos、healthStatus、mutualAid 不刪；mutualAid新增 applicable: bool|null，用於區分無互助需求與缺資料。

```json
{"success":true,"source":"firestore","data":{"healthStatus":"輕傷","effectiveStatus":"processing","effectiveSource":"health","handling":{"status":"processing","version":1,"reportRevision":"opaque-current-revision"},"linkedSos":{"sosEventId":"synthetic-sos","resident":{"state":"withdrawn"},"handling":{"status":"pending","version":0}},"mutualAid":{"applicable":true,"taskStatus":null,"helperUid":null,"helperName":null}}}
```

- effectiveSource=sos：使用原SOS處理API及 getSosEventActions；禁止重複建立健康處理。
- effectiveSource=health：使用 startHealthReportProcessing / completeHealthReportProcessing，帶uid、當前reportRevision、expectedVersion、穩定clientRequestId及選填note。
- effectiveStatus=withdrawn/not_required/unknown 不提供不適用操作。不能以無健康聲明推定安全。
- 成功重查詳情、清單、Dashboard；409丟棄舊版本命令並重新查詢；未知提交結果保留原clientRequestId重試。
- getRescueUsers保持來源分頁，新增已知的有效狀態及sosEvent／supplyRequest片段；用UID合併已載入資料，不以姓名對應。完整個人詳情仍呼叫 getFirebaseUserById(includeCases=true)，保留more提示。

## 物資申請

getSupplyRequestDetails / getSupplyRequestById 新增data列的 effectiveStatus。處理狀態篩選 handlingStatus 按有效分類排除已取消；可使用 pending/processing/completed/cancelled/resident_closed。原 status（用戶申請）及 handling（中心）不改。資料仍為來源分頁；統計卡明示已載入範圍。

```json
{"type":"getSupplyRequestDetails","handlingStatus":"cancelled","limit":25}
```

開始API不變。完成需重新查最新 issuance.remainingQty=0、overIssued=false，且handling processing、原申請pending、版本正確。

```json
{"type":"completeSupplyRequestProcessing","requestId":"synthetic-request","expectedVersion":1,"clientRequestId":"stable-operation-id"}
```

- 409 SUPPLY_REQUEST_NOT_FULLY_ISSUED：尚未全數出庫，不新增handling或操作歷史。
- 409 SUPPLY_ISSUANCE_VERIFICATION_REQUIRED：未啟用或無法提供申請出庫追蹤，不接受未驗證完成。
- 其他既有版本、狀態、權限、冪等錯誤保留。
- issueInventory仍是獨立實際出庫；支援requestId+expectedIssueVersion的部分出庫。全數出庫不自動完成，完成也不再扣庫存。
- 舊已完成但尚有剩餘的案件只提示歷史差異，不補扣、補造交易或改寫資料。

## 捐贈

getSupplyPledges / getSupplyPledgeById 新增effectiveStatus，received優先於來源cancelled，保留status與receipt原值。一次確認收貨的契約不變，不假造partial_received狀態；承諾4、實收2仍是一筆已驗收，庫存只加2。

```json
{"type":"confirmSupplyPledgeReceipt","pledgeId":"synthetic-pledge","receivedQty":2,"expectedVersion":0,"clientRequestId":"stable-receipt-id"}
```

收貨、入庫與ledger同交易，成功重查卡片、清單及庫存。delivered不增加庫存；已取消且無既有收據不得新收貨；取消與收貨衝突不自動逆轉歷史庫存。

## 庫存異動

```json
{"type":"getInventoryMovements","itemId":"synthetic-item","limit":25,"pageToken":"opaque-next-cursor"}
```

現在由儲存層依 createdAt DESC, __name__ DESC 排序，再做來源分頁篩選；回應沿用data陣列、nextPageToken、pagination=source_page。UI改為下捲載入、operationId去重、單次請求鎖與重複游標拒絕；不足一畫面或空來源頁仍有「載入較舊紀錄」備援，不以空來源頁表示全部無資料。尚未對正式雲端驗證新的排序／索引，未部署索引。

## 舊staging驗收相容性

舊14份文件manifest不包含新申請出庫追蹤文件，本輪不擴大其允許路徑。其本機驗收改為確認提前完成被拒絕，回報 handling=processing、handlingCompletion=not_verified_requires_issuance_manifest；不能沿用舊工具的passed宣稱新版完整完成流程已雲端驗收。未執行雲端Writer、Rules、IAM或cleanup。未來需要另核准更新manifest與雲端驗收。
