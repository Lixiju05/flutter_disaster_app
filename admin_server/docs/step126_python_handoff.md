# 可直接交付通訊組｜Admin Notice 原子取代鎖

依main fa03aea既有工具（未修改其他組repository）。V1 wire、Ed25519、X25519/AES-GCM、keyId01與公鑰不變。管理端本機新Rules加production-notice gate，尚未部署正式。

## 精確修改

- tools/admin-notice/admin_notice_tool.py:142 notice_writes維持一則wire＋record原子、兩者currentDocument.exists=false與createdAt REQUEST_TIME。
- :388廣播／:479定向批次：正常建立仍用同一Firestore commit，不改wire欄位；裝置去重／任一對象無有效key整批拒絕、每則最多5台不變。管理端先保守最多2則/10台，不能把單則上限當整批無限制。
- :564 replace_problem／:581 check_correction僅事前讀取不足防競爭；保留語意檢查，但每個被取代originalId必須在**同一commit**新增：

```json
{
  "update": {
    "name": "projects/PROJECT/databases/(default)/documents/admin_notice_records/ORIGINAL/replacements/current",
    "fields": {
      "schemaVersion": {"integerValue": "1"},
      "replacementIds": {"arrayValue": {"values": [{"stringValue": "NEW_MESSAGE_ID"}]}},
      "batchId": {"stringValue": "SAME_BATCH_ID"},
      "createdBy": {"stringValue": "AUTHENTICATED_UID"}
    }
  },
  "currentDocument": {"exists": false},
  "updateTransforms": [{"fieldPath": "createdAt", "setToServerValue": "REQUEST_TIME"}]
}
```

replacementIds對應同批新record.replaces=ORIGINAL的全部messageId，唯一、最多2；batchId與record一致。原公告不可是已撤回空內容，targeted更正不能降為明文廣播；期限及撤回語意沿既有V1。不能覆寫或刪原wire/record。

- :621 cmd_revoke、:686批次提交：整批撤回的所有新pair及每個original的鎖**一次原子commit**。不用Firebase用戶REST read-write transaction，也不能用Service Account跳過Rules。API以Firebase ID Token Authorization:Bearer送Firestore :commit。
- 首次原子提交只有一方取得create-only鎖；競爭方403/ALREADY_EXISTS時不換新ID盲目重發。只有讀回所有既有wire/record/鎖且與原請求內容、操作者、replaces、batchId及replacementIds完全相同，才能當冪等成功；不相同是衝突。固定原messageId/batchId/wire供同一操作重試，未知提交先查結果。
- 新production-notice gate初始false，關閉／過期時Rules拒絕所有新pair及鎖；歷史和receipts仍讀。gate不能由用戶工具寫。可用同一Firebase ID Token向新管理API getProductionNoticeCapability查啟用原因，但不可在查不到時改走SA或舊公開路徑。

## 驗證

參考管理端admin_server/tool/step112d_python_notice_adapter.py的replacement_guards（測試用途，不是你們CLI已完成）。本機test/step126_notice_rules_test.dart沿用Python/Dart同時更正／撤回、只一個鎖成功、交易回滾、wire/record單獨建立拒絕、非管理員拒絕；另驗gate停用/過期與用戶不能改gate。原向量及一般pair發布保持相容，工具修改前不得宣稱更正／撤回完整相容。

短訊：新管理端公告接線已完成，本機驗證Firebase使用者Token直接經Rules發布，正式還沒開。你們Python更正/撤回需把新wire＋record和`admin_notice_records/{oldId}/replacements/current`一起create-only原子commit；鎖含schemaVersion1/replacementIds/batchId/createdBy/伺服器createdAt。同一oldId只能一方成功，重試保留同ID並核對全部結果。wire/加密/公鑰不用改。正式規則部署前請確認要同步工具，或今晚先限新版Flutter；請帶新版APK/checksum及三台BLE手機，勿傳私鑰或Token。
