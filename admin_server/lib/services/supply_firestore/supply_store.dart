import '../../core/models/firebase_user.dart';

class SupplyException implements Exception {
  final int statusCode;
  final String code;
  const SupplyException(this.statusCode, this.code);
  String get message => switch (code) {
    'SUPPLY_DISABLED' ||
    'SUPPLY_READS_DISABLED' ||
    'SUPPLY_WRITES_DISABLED' => 'Firestore 物資服務尚未啟用對應功能',
    'SUPPLY_QUANTITY_INVALID' => '數量必須是範圍內的大於零整數',
    'INSUFFICIENT_STOCK' => '管理中心實際庫存不足，未執行出庫',
    'SUPPLY_IDEMPOTENCY_CONFLICT' => '相同 clientRequestId 已用於不同操作，未重複入庫或出庫',
    'MANAGEMENT_DEMAND_CONTRACT_REQUIRED' => '用戶累計申請量不能當成管理中心需求目標覆蓋，需先確認資料契約',
    'SUPPLY_WORKFLOW_CONTRACT_REQUIRED' ||
    'SUPPLY_FULFILLMENT_CONTRACT_REQUIRED' => '用戶需求狀態與原配送流程不同，尚未核准對應，不會假裝完成配送',
    'SUPPLY_REFERENCE_RETENTION_REQUIRED' => '物資可能被既有需求及捐贈引用，本階段不刪除主檔',
    'PLEDGE_RECEIPT_CONFLICT' => '此筆捐贈已驗收或版本不符，請重新查詢；不會再次入庫',
    'PLEDGE_RESIDENT_STATE_CONFLICT' => '僅用戶已送出的待收貨捐贈可確認收貨；承諾、取消或未知狀態不入庫',
    'PLEDGE_RECEIPT_SCHEMA_INVALID' => '收貨紀錄格式不相容，需要人工檢查',
    'PLEDGE_RECEIPT_CONTRACT_REQUIRED' => '用戶捐贈登記不代表實際收貨；收貨確認契約尚未核准，不變更捐贈或庫存',
    'SUPPLY_ALREADY_DISPATCHED' => '此需求已確認出庫，不會重複扣庫存',
    'SUPPLY_NOT_DISPATCHED' => '尚未確認實際出庫，不能登記完成處理',
    'SUPPLY_RESIDENT_STATE_CONFLICT' => '用戶申請已取消、結案或狀態無效，不接受新的處理操作',
    'SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED' => '歷史出庫關聯紀錄需人工審查，不自動轉換為純狀態模式',
    'SUPPLY_REQUEST_NOT_FULLY_ISSUED' => '尚有剩餘需求，請依實際發放確認出庫後再完成',
    'SUPPLY_ISSUANCE_VERIFICATION_REQUIRED' => '無法驗證累計出庫數量，不能完成申請',
    'SUPPLY_HANDLING_CONFLICT' => '處理狀態或版本已改變，請重新查詢',
    'SUPPLY_REQUEST_CHANGED_AFTER_DISPATCH' => '需求內容與已出庫紀錄不同，請人工核對，不會再次扣庫存',
    'CLIENT_REQUEST_ID_REQUIRED' => '請提供可重用於重試的唯一 clientRequestId',
    'SUPPLY_COMMIT_UNCONFIRMED' => '交易結果尚未確認，請保留相同 clientRequestId 重試並重新查詢',
    'SINGLE_CENTER_ONLY' => '只支援 OFFICE001 單一管理中心',
    'SUPPLY_NOT_FOUND' ||
    'SUPPLY_ITEM_NOT_FOUND' ||
    'SUPPLY_REQUEST_NOT_FOUND' => '指定資料不存在，不會改查 SQLite',
    _ => '物資操作未完成，請依錯誤代碼處理；未回傳替代測試資料',
  };
  @override
  String toString() => code;
}

bool supplyId(Object? id) => FirebaseUser.validUid(id);
const supplyFields = <String, List<String>>{
  'mesh_reports': [
    'schemaVersion',
    'reporterHandle',
    'status',
    'sos',
    'lat',
    'lng',
    'reportTime',
    'uploadedAt',
    'gatewayUid',
    'senderPeerId',
    'rawPacket',
    'announcement',
  ],
  'mesh_report_handling': [
    'snapshotKey',
    'reporterHandle',
    'status',
    'version',
    'scope',
    'sourceSnapshot',
    'actorFirebaseUid',
    'note',
    'confirmationMethod',
    'startedAt',
    'completedAt',
  ],
  'mesh_report_operations': [
    'snapshotKey',
    'reporterHandle',
    'action',
    'actorFirebaseUid',
    'fingerprint',
    'result',
    'note',
    'confirmationMethod',
    'createdAt',
  ],
  // Existing Android gateway upload; administrator reads only, never ingests stock.
  'mesh_supply_packets': [
    'schemaVersion',
    'packetId',
    'exchangeId',
    'action',
    'originPeerId',
    'itemId',
    'itemName',
    'quantity',
    'unit',
    'createdAt',
    'uploadedAt',
    'gatewayUid',
  ],
  'supply_items': [
    'name',
    'unit',
    'category',
    'inventoryQty',
    'totalRequestedQty',
    'totalPledgedQty',
  ],
  'supply_requests': [
    'userId',
    'userName',
    'itemId',
    'itemName',
    'unit',
    'quantity',
    'status',
    'createdAt',
    'updatedAt',
  ],
  'supply_pledges': [
    'userId',
    'userName',
    'itemId',
    'itemName',
    'unit',
    'qty',
    'status',
    'pledgedAt',
    'updatedAt',
  ],
  'supply_pledge_receipts': [
    'schemaVersion',
    'pledgeId',
    'itemId',
    'unit',
    'pledgedQty',
    'receivedQty',
    'status',
    'version',
    'receivedAt',
    'receivedByAdminUid',
    'operationId',
  ],
  'supply_operations': [
    'pledgeId',
    'type',
    'actorFirebaseUid',
    'fingerprint',
    'result',
    'itemId',
    'qty',
    'beforeQty',
    'afterQty',
    'createdAt',
    'requestId',
  ],
  'supply_request_handling': [
    'schemaVersion',
    'requestId',
    'status',
    'version',
    'dispatched',
    'startedAt',
    'startedByAdminUid',
    'dispatchedAt',
    'dispatchedByAdminUid',
    'dispatchOperationId',
    'itemId',
    'qty',
    'unit',
    'completedAt',
    'completedByAdminUid',
  ],
  'users': ['name'],
  'sos_events': [
    'schemaVersion',
    'sosEventId',
    'reporterUid',
    'name',
    'createdAt',
    'resident',
    'handling',
  ],
  'supply_request_issues': [
    'requestId',
    'itemId',
    'unit',
    'issuedQty',
    'version',
    'updatedAt',
    'actorFirebaseUid',
  ],
  'health_reports': [
    'id',
    'reporterId',
    'name',
    'status',
    'description',
    'sos',
    'lat',
    'lng',
    'reportTime',
    'taskStatus',
    'helperId',
    'acceptedAt',
    'doneAt',
  ],
  'health_report_handling': [
    'uid',
    'reportId',
    'reportRevision',
    'status',
    'version',
    'startedAt',
    'completedAt',
    'actorFirebaseUid',
    'note',
    'confirmationMethod',
    'updatedAt',
  ],
  'health_report_operations': [
    'uid',
    'reportId',
    'confirmationMethod',
    'reportRevision',
    'type',
    'actorFirebaseUid',
    'fingerprint',
    'result',
    'createdAt',
    'note',
  ],
};

class SupplyDocument {
  final String id;
  final Map<String, Object?> data;
  final String? updateTime;
  const SupplyDocument(this.id, this.data, {this.updateTime});
}

class SupplyPage {
  final List<SupplyDocument> documents;
  final String? nextPageToken;
  const SupplyPage(this.documents, this.nextPageToken);
}

abstract interface class SupplyTransaction {
  Future<SupplyDocument?> get(String collection, String id);
  void create(
    String collection,
    String id,
    Map<String, Object?> data, {
    Set<String> serverTimes = const {},
  });
  void update(
    String collection,
    SupplyDocument previous,
    Map<String, Object?> fields, {
    Set<String> serverTimes = const {},
  });
}

abstract interface class SupplyStore {
  Future<SupplyDocument?> get(String collection, String id);
  Future<Map<String, SupplyDocument?>> getMany(
    String collection,
    List<String> ids,
  );
  Future<SupplyPage> list(
    String collection, {
    required int limit,
    String? pageToken,
  });
  Future<List<SupplyDocument>> findItems(String name, String unit);
  Future<T> transaction<T>(Future<T> Function(SupplyTransaction) action);
  void close();
}
