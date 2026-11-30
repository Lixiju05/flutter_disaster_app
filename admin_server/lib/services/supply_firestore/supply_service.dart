import '../firebase/mesh_handling_service.dart';
import '../firebase/mesh_report_reader.dart';
import 'firestore_supply_store.dart';
import 'mesh_supply_reader.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../firebase/firebase_admin_auth.dart';
import '../../core/models/report_location.dart';
import 'supply_store.dart';

const supplyReadTypes = {
  ...meshReadTypes,
  'getMeshReportHandling',
  'getMeshReportActions',
  'getMeshSupplyPackets',
  'getInventory',
  'getStationInventory',
  'getInventoryById',
  'getSupplyRequestDetails',
  'getRequestsByAdmin',
  'getSupplyRequestById',
  'getSupplyPledges',
  'getSupplyPledgeById',
  'getInventoryMovements',
  'getSupplyRequestActions',
};
const supplyWriteTypes = {
  'startMeshReportProcessing',
  'completeMeshReportProcessing',
  'confirmSupplyPledgeReceipt',
  'addInventory',
  'updateStock',
  'issueInventory',
  'addSupplyRequest',
  'updateSupplyRequest',
  'updateSupplyRequestStatus',
  ...supplyHandlingTypes,
};
const supplyHandlingTypes = {
  'startSupplyRequestProcessing',
  'completeSupplyRequestProcessing',
};
const supplyBlockedTypes = {
  'allocate',
  'dispatch',
  'adminDispatchSupplyRequest',
  'adminCompleteSupplyRequest',
  'updateNeeded',
  'deleteInventory',
  'reserveSupplyRequest',
  'autoAssignSupplyRequest',
  'batchReserveSupplyRequests',
  'batchDispatchSupplyRequests',
  'batchCompleteSupplyRequests',
  'getSupplyRequestReviews',
  'reviewSupplyRequest',
};
const supplyApiTypes = {
  ...supplyReadTypes,
  ...supplyWriteTypes,
  ...supplyBlockedTypes,
};

const maxSupplyQty = 9007199254740991; // safe across Dart/Firestore/JavaScript
int? supplyCount(Object? raw) =>
    raw is int && raw >= 0 && raw <= maxSupplyQty ? raw : null;
String? supplyText(Object? raw) => raw is String ? raw : null;
String? supplyTime(Object? raw) => raw is DateTime
    ? raw.toUtc().toIso8601String()
    : raw is String && RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(raw)
    ? ReportLocation.time(raw)?.toUtc().toIso8601String()
    : null;

Map<String, Object?> supplyItemJson(SupplyDocument doc) {
  final d = doc.data, qty = supplyCount(doc.data['inventoryQty']);
  return {
    'itemId': doc.id,
    'id': doc.id,
    'name': supplyText(d['name']),
    'unit': supplyText(d['unit']),
    'category': supplyText(d['category']),
    'inventoryQty': qty,
    'stockQty': qty,
    'reservedQty': 0,
    'availableQty': qty,
    'totalRequestedQty': supplyCount(d['totalRequestedQty']),
    'totalPledgedQty': supplyCount(d['totalPledgedQty']),
    'neededQty': null,
    'dataQuality': [if (qty == null) 'inventory_qty_missing_or_invalid'],
    'reservationMode': 'none',
    'stationId': 'OFFICE001',
  };
}

Map<String, Object?> supplyRecordJson(
  SupplyDocument doc, {
  required bool pledge,
}) {
  final d = doc.data;
  final amount = supplyCount(d[pledge ? 'qty' : 'quantity']);
  return {
    pledge ? 'pledgeId' : 'requestId': doc.id,
    'userId': supplyText(d['userId']),
    'userName': supplyText(d['userName']),
    'itemId': supplyText(d['itemId']),
    'itemName': supplyText(d['itemName']),
    'unit': supplyText(d['unit']),
    'qty': amount,
    if (!pledge) 'quantity': amount,
    'status': supplyText(d['status']),
    pledge ? 'pledgedAt' : 'createdAt': supplyTime(
      d[pledge ? 'pledgedAt' : 'createdAt'],
    ),
    'updatedAt': supplyTime(d['updatedAt']),
    if (pledge) 'warehouseReceiptVerified': null,
  };
}

/// Separate administrative receipt. Resident promise/status remain untouched.
Map<String, Object?> supplyPledgeReceiptJson(
  String pledgeId,
  SupplyDocument? doc,
) {
  final d = doc?.data;
  if (d == null) {
    return {
      'status': 'pending',
      'version': 0,
      'receivedQty': null,
      'receivedAt': null,
      'receivedByAdminUid': null,
    };
  }
  if (d['schemaVersion'] != 1 ||
      d['pledgeId'] != pledgeId ||
      d['status'] != 'received' ||
      d['version'] != 1 ||
      !supplyId(d['itemId']) ||
      !supplyId(d['receivedByAdminUid']) ||
      !supplyId(d['operationId']) ||
      d['unit'] is! String ||
      (d['unit'] as String).trim().isEmpty ||
      supplyCount(d['pledgedQty']) == null ||
      d['pledgedQty'] == 0 ||
      supplyCount(d['receivedQty']) == null ||
      d['receivedQty'] == 0 ||
      supplyTime(d['receivedAt']) == null) {
    throw const SupplyException(409, 'PLEDGE_RECEIPT_SCHEMA_INVALID');
  }
  return {
    for (final k in [
      'status',
      'version',
      'pledgedQty',
      'receivedQty',
      'receivedByAdminUid',
      'operationId',
      'itemId',
      'unit',
    ])
      k: d[k],
    'receivedAt': supplyTime(d['receivedAt']),
  };
}

/// Management metadata is separate because resident documents have a strict
/// allowlist of fields. It never changes the resident's status or task state.
Map<String, Object?> legacySupplyHandlingJson(
  String requestId,
  SupplyDocument? doc,
) {
  final d = doc?.data;
  if (d != null) {
    final version = d['version'], dispatched = d['dispatched'];
    if (d['schemaVersion'] != 1 ||
        d['requestId'] != requestId ||
        !{'processing', 'completed'}.contains(d['status']) ||
        version is! int ||
        version < 1 ||
        dispatched is! bool ||
        !supplyId(d['startedByAdminUid']) ||
        supplyTime(d['startedAt']) == null ||
        (dispatched &&
            (!supplyId(d['dispatchOperationId']) ||
                !supplyId(d['itemId']) ||
                supplyCount(d['qty']) == null ||
                d['qty'] == 0 ||
                d['unit'] is! String ||
                !supplyId(d['dispatchedByAdminUid']) ||
                supplyTime(d['dispatchedAt']) == null)) ||
        version !=
            (d['status'] == 'completed'
                ? 3
                : dispatched
                ? 2
                : 1) ||
        (!dispatched &&
            [
              'dispatchOperationId',
              'dispatchedAt',
              'dispatchedByAdminUid',
              'itemId',
              'qty',
              'unit',
            ].any((f) => d[f] != null)) ||
        (d['status'] == 'processing' &&
            ['completedAt', 'completedByAdminUid'].any((f) => d[f] != null)) ||
        (d['status'] == 'completed' &&
            (!dispatched ||
                !supplyId(d['completedByAdminUid']) ||
                supplyTime(d['completedAt']) == null))) {
      throw const SupplyException(409, 'SUPPLY_HANDLING_SCHEMA_INVALID');
    }
  }
  return {
    'status': d?['status'] ?? 'pending',
    'version': d?['version'] ?? 0,
    'dispatched': d?['dispatched'] ?? false,
    'startedAt': supplyTime(d?['startedAt']),
    'startedByAdminUid': supplyText(d?['startedByAdminUid']),
    'dispatchedAt': supplyTime(d?['dispatchedAt']),
    'dispatchedByAdminUid': supplyText(d?['dispatchedByAdminUid']),
    'dispatchOperationId': supplyText(d?['dispatchOperationId']),
    'itemId': supplyText(d?['itemId']),
    'qty': supplyCount(d?['qty']),
    'unit': supplyText(d?['unit']),
    'completedAt': supplyTime(d?['completedAt']),
    'completedByAdminUid': supplyText(d?['completedByAdminUid']),
  };
}

// Schema 1 is readable historical dispatch-coupled metadata, never upgraded implicitly.
Map<String, Object?> supplyHandlingJson(String requestId, SupplyDocument? doc) {
  if (doc != null && doc.data['schemaVersion'] == 1) {
    return {
      ...legacySupplyHandlingJson(requestId, doc),
      'schemaVersion': 1,
      'mode': 'legacy_dispatch',
    };
  }
  final d = doc?.data;
  if (d != null &&
      (d['schemaVersion'] != 2 ||
          d['requestId'] != requestId ||
          d['version'] is! int ||
          !{'processing', 'completed'}.contains(d['status']) ||
          d['version'] != (d['status'] == 'completed' ? 2 : 1) ||
          !supplyId(d['startedByAdminUid']) ||
          supplyTime(d['startedAt']) == null ||
          (d['status'] == 'completed' &&
              (!supplyId(d['completedByAdminUid']) ||
                  supplyTime(d['completedAt']) == null)) ||
          (d['status'] == 'processing' &&
              (d['completedAt'] != null || d['completedByAdminUid'] != null)) ||
          [
            'dispatched',
            'dispatchOperationId',
            'dispatchedAt',
            'dispatchedByAdminUid',
            'itemId',
            'qty',
            'unit',
          ].any((f) => d[f] != null))) {
    throw const SupplyException(409, 'SUPPLY_HANDLING_SCHEMA_INVALID');
  }
  return {
    'schemaVersion': 2,
    'mode': 'status_only',
    'status': d?['status'] ?? 'pending',
    'version': d?['version'] ?? 0,
    'startedAt': supplyTime(d?['startedAt']),
    'startedByAdminUid': supplyText(d?['startedByAdminUid']),
    'completedAt': supplyTime(d?['completedAt']),
    'completedByAdminUid': supplyText(d?['completedByAdminUid']),
  };
}

Map<String, Object?> supplyIssuanceJson(
  SupplyDocument request,
  SupplyDocument? record,
) {
  final issued = record == null ? 0 : supplyCount(record.data['issuedQty']);
  final qty = supplyCount(request.data['quantity']);
  if (issued == null ||
      qty == null ||
      (record != null &&
          (record.data['requestId'] != request.id ||
              record.data['itemId'] != request.data['itemId'] ||
              record.data['unit'] != request.data['unit'] ||
              supplyCount(record.data['version']) == null))) {
    throw const SupplyException(409, 'SUPPLY_ISSUE_SCHEMA_INVALID');
  }
  return {
    'issuedQty': issued,
    'remainingQty': qty > issued ? qty - issued : 0,
    'version': record?.data['version'] ?? 0,
    'requestedQty': qty,
    'overIssued': issued > qty,
  };
}

String supplyEffectiveStatus(
  SupplyDocument d,
  SupplyDocument? record, {
  required bool pledge,
}) {
  if (pledge) {
    if (record?.data['status'] == 'received') return 'received';
    return const {
          'pledged': 'awaiting_receipt',
          'delivered': 'awaiting_receipt',
          'cancelled': 'cancelled',
        }[d.data['status']] ??
        'unknown';
  }
  if (d.data['status'] == 'cancelled') return 'cancelled';
  if (d.data['status'] == 'fulfilled') return 'resident_closed';
  return supplyHandlingJson(d.id, record)['status'] as String;
}

class FirestoreSupplyService {
  final SupplyStore store;
  final FirebaseAdminAuth auth;
  final bool readsEnabled, writesEnabled, requestIssueTracking;
  final bool meshReadsEnabled;
  final bool localMeshHandlingEnabled;
  final bool controlledStagingMeshHandling;
  final bool productionMeshHandlingApproved;
  final MeshSource? meshSource;
  FirestoreSupplyService(
    this.store,
    this.auth, {
    this.meshReadsEnabled = false,
    this.localMeshHandlingEnabled = false,
    this.controlledStagingMeshHandling = false,
    this.productionMeshHandlingApproved = false,
    this.meshSource,
    this.readsEnabled = false,
    this.writesEnabled = false,
    this.requestIssueTracking = false,
  });
  void keys(Map<String, dynamic> input, Set<String> allowed) {
    if (input.keys.any((k) => !allowed.contains(k))) {
      throw const SupplyException(400, 'SUPPLY_ARGUMENT_INVALID');
    }
    if (input.containsKey('stationId') && input['stationId'] != 'OFFICE001') {
      throw const SupplyException(400, 'SINGLE_CENTER_ONLY');
    }
  }

  String id(Object? raw) {
    if (!supplyId(raw)) throw const SupplyException(400, 'SUPPLY_INVALID_ID');
    return raw as String;
  }

  int quantity(Object? raw, {bool zero = false}) {
    final qty = supplyCount(raw);
    if (qty == null || (!zero && qty == 0)) {
      throw const SupplyException(400, 'SUPPLY_QUANTITY_INVALID');
    }
    return qty;
  }

  String text(Object? raw, {int max = 120}) {
    if (raw is! String ||
        raw.trim().isEmpty ||
        raw.length > max ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(raw)) {
      throw const SupplyException(400, 'SUPPLY_TEXT_INVALID');
    }
    return raw.trim();
  }

  int add(int before, int delta) {
    final next = before + delta;
    if (next < 0) throw const SupplyException(409, 'INSUFFICIENT_STOCK');
    if (next > maxSupplyQty) {
      throw const SupplyException(409, 'SUPPLY_QUANTITY_OVERFLOW');
    }
    return next;
  }

  int counter(SupplyDocument doc, String field) {
    final qty = supplyCount(doc.data[field]);
    if (qty == null) {
      throw const SupplyException(409, 'SUPPLY_ITEM_SCHEMA_INVALID');
    }
    return qty;
  }

  Map<String, Object?> savedResult(Object? raw) {
    if (raw is! Map ||
        raw.keys.any(
          (k) => !const {
            'itemId',
            'unit',
            'stockQty',
            'inventoryQty',
            'reservedQty',
            'availableQty',
            'stationId',
            'requestId',
            'status',
            'qty',
            'handlingStatus',
            'version',
            'dispatched',
            'residentStatus',
            'dispatchOperationId',
            'pledgeId',
            'pledgedQty',
            'receivedQty',
            'receiptStatus',
            'issuedQty',
            'remainingQty',
            'issueVersion',
          }.contains(k),
        )) {
      throw const SupplyException(503, 'SUPPLY_RECEIPT_INVALID');
    }
    return Map<String, Object?>.from(raw);
  }

  Future<Map<String, Object?>> execute(
    String? bearer,
    Map<String, dynamic> input,
  ) async {
    final type = input['type'];
    if (meshHandlingTypes.contains(type)) {
      if (!meshReadsEnabled || !readsEnabled)
        throw const SupplyException(503, 'MESH_READS_DISABLED');
      final source =
          meshSource ??
          (store is FirestoreSupplyStore
              ? FirestoreMeshSource(store as FirestoreSupplyStore)
              : null);
      if (source == null)
        throw const SupplyException(503, 'MESH_SOURCE_DISABLED');
      final local =
          store is FirestoreSupplyStore &&
          (store as FirestoreSupplyStore).emulator.toString() ==
              'http://127.0.0.1:9099' &&
          (store as FirestoreSupplyStore).project.startsWith('demo-');
      final result = await MeshHandlingService(
        store,
        MeshReportReader(source),
        auth,
        localWritesApproved:
            writesEnabled &&
            (localMeshHandlingEnabled && local ||
                controlledStagingMeshHandling &&
                    store is FirestoreSupplyStore &&
                    (store as FirestoreSupplyStore).project ==
                        'hucares-staging' &&
                    (store as FirestoreSupplyStore).emulator == null ||
                productionMeshHandlingApproved &&
                    store is FirestoreSupplyStore &&
                    (store as FirestoreSupplyStore).project ==
                        'bitchat-android-disaster-app' &&
                    (store as FirestoreSupplyStore).emulator == null),
      ).execute(bearer, input);
      return supplyReadTypes.contains(type) ? {'data': result} : result;
    }
    if (meshReadTypes.contains(type)) {
      await auth.authenticate(bearer, permission: 'health.read');
      if (!meshReadsEnabled || !readsEnabled)
        throw const SupplyException(503, 'MESH_READS_DISABLED');
      final source =
          meshSource ??
          (store is FirestoreSupplyStore
              ? FirestoreMeshSource(store as FirestoreSupplyStore)
              : null);
      if (source == null)
        throw const SupplyException(503, 'MESH_SOURCE_DISABLED');
      final result = await MeshReportReader(source).read(input);
      await auth.authenticate(bearer, permission: 'health.read');
      return result;
    }
    final reading = supplyReadTypes.contains(type);
    final permission = reading || type == 'getSupplyRequestReviews'
        ? 'supply.read'
        : const {
            'addSupplyRequest',
            'updateSupplyRequest',
            'updateSupplyRequestStatus',
            ...supplyHandlingTypes,
          }.contains(type)
        ? 'supply.requests.write'
        : 'inventory.write';
    final admin = await auth.authenticate(bearer, permission: permission);
    if (type == 'issueInventory' &&
        input.containsKey('requestId') &&
        !requestIssueTracking)
      throw const SupplyException(503, 'SUPPLY_REQUEST_ISSUES_DISABLED');

    if (supplyBlockedTypes.contains(type)) {
      throw SupplyException(
        409,
        type == 'updateNeeded'
            ? 'MANAGEMENT_DEMAND_CONTRACT_REQUIRED'
            : type == 'confirmSupplyPledgeReceipt'
            ? 'PLEDGE_RECEIPT_CONTRACT_REQUIRED'
            : type == 'deleteInventory'
            ? 'SUPPLY_REFERENCE_RETENTION_REQUIRED'
            : 'SUPPLY_WORKFLOW_CONTRACT_REQUIRED',
      );
    }
    if (reading) {
      if (!readsEnabled) {
        throw const SupplyException(503, 'SUPPLY_READS_DISABLED');
      }
      final result = await read(input);
      await auth.authenticate(bearer, permission: permission);
      return result;
    }
    if (!supplyWriteTypes.contains(type)) {
      throw const SupplyException(400, 'SUPPLY_OPERATION_INVALID');
    }
    if (!writesEnabled) {
      throw const SupplyException(503, 'SUPPLY_WRITES_DISABLED');
    }
    final result = await mutate(admin, bearer, permission, input);
    return result;
  }

  Future<Map<String, Object?>> read(Map<String, dynamic> input) async {
    if (input['type'] == 'getMeshSupplyPackets') {
      return MeshSupplyReader(store).read(input);
    }
    keys(input, {
      'type',
      'limit',
      'pageToken',
      'itemId',
      'requestId',
      'pledgeId',
      'status',
      'receiverAdminId',
      'stationId',
      'handlingStatus',
      'receiptStatus',
    });
    final type = input['type'];
    final collection =
        const {
          'getInventory',
          'getStationInventory',
          'getInventoryById',
        }.contains(type)
        ? 'supply_items'
        : const {'getSupplyPledges', 'getSupplyPledgeById'}.contains(type)
        ? 'supply_pledges'
        : {'getInventoryMovements', 'getSupplyRequestActions'}.contains(type)
        ? 'supply_operations'
        : 'supply_requests';
    final detail = const {
      'getInventoryById',
      'getSupplyRequestById',
      'getSupplyPledgeById',
    }.contains(type);
    final history = type == 'getSupplyRequestActions';
    if (history) {
      final requestId = id(input['requestId']);
      if (await store.get('supply_requests', requestId) == null) {
        throw const SupplyException(404, 'SUPPLY_REQUEST_NOT_FOUND');
      }
      if (input.keys.any(
        (k) => !{'type', 'requestId', 'limit', 'pageToken'}.contains(k),
      )) {
        throw const SupplyException(400, 'SUPPLY_ARGUMENT_INVALID');
      }
    }
    final allowedStatus = collection == 'supply_requests'
        ? {'pending', 'fulfilled', 'cancelled'}
        : collection == 'supply_pledges'
        ? {'pledged', 'delivered', 'cancelled'}
        : <String>{};
    if (input.containsKey('status') &&
        !allowedStatus.contains(input['status'])) {
      throw const SupplyException(400, 'SUPPLY_STATUS_INVALID');
    }
    if (input.containsKey('receiptStatus') &&
        (collection != 'supply_pledges' ||
            !{
              'awaiting_receipt',
              'received',
              'cancelled',
              'unknown',
            }.contains(input['receiptStatus']))) {
      throw const SupplyException(400, 'SUPPLY_STATUS_INVALID');
    }
    if (input.containsKey('handlingStatus') &&
        (collection != 'supply_requests' ||
            !{
              'pending',
              'processing',
              'completed',
              'cancelled',
              'resident_closed',
            }.contains(input['handlingStatus']))) {
      throw const SupplyException(400, 'SUPPLY_STATUS_INVALID');
    }
    Map<String, Object?> convert(SupplyDocument doc) =>
        collection == 'supply_items'
        ? supplyItemJson(doc)
        : collection == 'supply_operations'
        ? {
            'operationId': doc.id,
            'type': supplyText(doc.data['type']),
            'actorFirebaseUid': supplyText(doc.data['actorFirebaseUid']),
            'itemId': supplyText(doc.data['itemId']),
            'requestId': supplyText(doc.data['requestId']),
            'pledgeId': supplyText(doc.data['pledgeId']),
            'qty':
                doc.data['qty'] is int &&
                    (doc.data['qty'] as int).abs() <= maxSupplyQty
                ? doc.data['qty']
                : null,
            'beforeQty': supplyCount(doc.data['beforeQty']),
            'afterQty': supplyCount(doc.data['afterQty']),
            'createdAt': supplyTime(doc.data['createdAt']),
          }
        : supplyRecordJson(doc, pledge: collection == 'supply_pledges');
    if (detail) {
      final doc = await store.get(
        collection,
        id(
          input[collection == 'supply_items'
              ? 'itemId'
              : collection == 'supply_pledges'
              ? 'pledgeId'
              : 'requestId'],
        ),
      );
      if (doc == null) throw const SupplyException(404, 'SUPPLY_NOT_FOUND');
      final pledgeReceipt = collection == 'supply_pledges'
          ? await store.get('supply_pledge_receipts', doc.id)
          : null;
      final requestHandling = collection == 'supply_requests'
          ? await store.get('supply_request_handling', doc.id)
          : null;
      return {
        'data': {
          ...convert(doc),
          if (collection == 'supply_requests' || collection == 'supply_pledges')
            'effectiveStatus': supplyEffectiveStatus(
              doc,
              collection == 'supply_requests' ? requestHandling : pledgeReceipt,
              pledge: collection == 'supply_pledges',
            ),
          if (collection == 'supply_pledges') ...{
            'receipt': supplyPledgeReceiptJson(doc.id, pledgeReceipt),
            'warehouseReceiptVerified': (pledgeReceipt) != null,
          },
          if (collection == 'supply_requests' && requestIssueTracking)
            'issuance': supplyIssuanceJson(
              doc,
              await store.get('supply_request_issues', doc.id),
            ),
          if (collection == 'supply_requests')
            'handling': supplyHandlingJson(doc.id, requestHandling),
        },
        'collection': collection,
      };
    }
    final limit = input.containsKey('limit') ? input['limit'] : 25;
    if (limit is! int ||
        limit < 1 ||
        limit > 100 ||
        (input.containsKey('pageToken') &&
            (input['pageToken'] is! String ||
                (input['pageToken'] as String).isEmpty ||
                (input['pageToken'] as String).length > 8192 ||
                RegExp(
                  r'[\x00-\x1f\x7f]',
                ).hasMatch(input['pageToken'] as String)))) {
      throw const SupplyException(400, 'SUPPLY_QUERY_INVALID');
    }
    if (input.containsKey('itemId')) id(input['itemId']);
    final page = await store.list(
      collection,
      limit: limit,
      pageToken: input['pageToken'] as String?,
    );
    final visible = [
      for (final doc in page.documents)
        if ((!input.containsKey('status') ||
                doc.data['status'] == input['status']) &&
            (!input.containsKey('itemId') ||
                (collection == 'supply_items'
                    ? doc.id == input['itemId']
                    : doc.data['itemId'] == input['itemId'])) &&
            (collection != 'supply_operations' ||
                {
                  'addInventory',
                  'updateStock',
                  'issueInventory',
                  'confirmSupplyPledgeReceipt',
                  'adminDispatchSupplyRequest',
                }.contains(doc.data['type']) ||
                (history && supplyHandlingTypes.contains(doc.data['type']))) &&
            (!history ||
                (doc.data['requestId'] == input['requestId'] &&
                    supplyHandlingTypes.contains(doc.data['type']))))
          doc,
    ];
    final handling = collection == 'supply_requests'
        ? await store.getMany(
            'supply_request_handling',
            visible.map((d) => d.id).toList(),
          )
        : <String, SupplyDocument?>{};
    final issues = collection == 'supply_requests' && requestIssueTracking
        ? await store.getMany(
            'supply_request_issues',
            visible.map((d) => d.id).toList(),
          )
        : <String, SupplyDocument?>{};
    final pledgeReceipts = collection == 'supply_pledges'
        ? await store.getMany(
            'supply_pledge_receipts',
            visible.map((d) => d.id).toList(),
          )
        : <String, SupplyDocument?>{};
    final data = [
      for (final doc in visible)
        if ((!input.containsKey('handlingStatus') ||
                supplyEffectiveStatus(doc, handling[doc.id], pledge: false) ==
                    input['handlingStatus']) &&
            (!input.containsKey('receiptStatus') ||
                supplyEffectiveStatus(
                      doc,
                      pledgeReceipts[doc.id],
                      pledge: true,
                    ) ==
                    input['receiptStatus']))
          {
            ...convert(doc),
            if (collection == 'supply_requests' ||
                collection == 'supply_pledges')
              'effectiveStatus': supplyEffectiveStatus(
                doc,
                collection == 'supply_requests'
                    ? handling[doc.id]
                    : pledgeReceipts[doc.id],
                pledge: collection == 'supply_pledges',
              ),
            if (collection == 'supply_pledges') ...{
              'receipt': supplyPledgeReceiptJson(
                doc.id,
                pledgeReceipts[doc.id],
              ),
              'warehouseReceiptVerified': pledgeReceipts[doc.id] != null,
            },
            if (collection == 'supply_requests' && requestIssueTracking)
              'issuance': supplyIssuanceJson(doc, issues[doc.id]),
            if (collection == 'supply_requests')
              'handling': supplyHandlingJson(doc.id, handling[doc.id]),
          },
    ];
    return {
      'data': data,
      'collection': collection,
      'nextPageToken': page.nextPageToken,
      'pagination': 'source_page',
      'scannedCount': page.documents.length,
      if (history ||
          input.containsKey('status') ||
          input.containsKey('itemId') ||
          input.containsKey('handlingStatus') ||
          input.containsKey('receiptStatus'))
        'filterScope': 'source_page',
    };
  }

  Future<Map<String, Object?>> mutate(
    FirebaseAdminPrincipal admin,
    String? bearer,
    String permission,
    Map<String, dynamic> input,
  ) async {
    final type = input['type'] as String;
    Future<void> recheck() async {
      final current = await auth.authenticate(bearer, permission: permission);
      if (current.uid != admin.uid) {
        throw const SupplyException(401, 'ADMIN_IDENTITY_CHANGED');
      }
    }

    final allowed = switch (type) {
      'addInventory' => {
        'name',
        'unit',
        'category',
        'stockQty',
        'neededQty',
        'itemId',
      },
      'updateStock' => {'itemId', 'qty', 'unit'},
      'issueInventory' => {
        'itemId',
        'qty',
        'unit',
        'requestId',
        'expectedIssueVersion',
      },
      'addSupplyRequest' => {
        'requestId',
        'userId',
        'userName',
        'itemId',
        'qty',
        'quantity',
        'unit',
        'stationId',
      },
      'updateSupplyRequest' => {
        'requestId',
        'qty',
        'quantity',
        'unit',
        'expectedQuantity',
      },
      'updateSupplyRequestStatus' => {'requestId', 'status'},
      'startSupplyRequestProcessing' ||
      'completeSupplyRequestProcessing' => {'requestId', 'expectedVersion'},
      'confirmSupplyPledgeReceipt' => {
        'pledgeId',
        'receivedQty',
        'expectedVersion',
      },
      _ => <String>{},
    };
    keys(input, {'type', 'clientRequestId', ...allowed});
    final op = input['clientRequestId'];
    if (op is! String || !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(op)) {
      throw const SupplyException(400, 'CLIENT_REQUEST_ID_REQUIRED');
    }
    final fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              for (final k in input.keys.toList()..sort()) k: input[k],
            }),
          ),
        )
        .toString();
    if (input.containsKey('qty') &&
        input.containsKey('quantity') &&
        input['qty'] != input['quantity']) {
      throw const SupplyException(400, 'SUPPLY_QUANTITY_INVALID');
    }
    final completed = await store.get('supply_operations', op);
    if (completed != null) {
      if (completed.data['actorFirebaseUid'] != admin.uid ||
          completed.data['type'] != type ||
          completed.data['fingerprint'] != fingerprint ||
          completed.data['result'] is! Map) {
        throw const SupplyException(409, 'SUPPLY_IDEMPOTENCY_CONFLICT');
      }
      await recheck();
      return {
        ...savedResult(completed.data['result']),
        'replayed': true,
        'semantics': 'operation_result',
      };
    }
    String? selectedItem;
    if (type == 'addInventory') {
      final name = text(input['name']), unit = text(input['unit'], max: 32);
      text(input['category'], max: 64);
      quantity(input['stockQty']);
      if (input.containsKey('neededQty') &&
          quantity(input['neededQty'], zero: true) != 0) {
        throw const SupplyException(409, 'MANAGEMENT_DEMAND_CONTRACT_REQUIRED');
      }
      if (input.containsKey('itemId')) {
        selectedItem = id(input['itemId']);
      } else {
        final matches = await store.findItems(name, unit);
        if (matches.length > 1) {
          throw const SupplyException(409, 'SUPPLY_ITEM_AMBIGUOUS');
        }
        selectedItem = matches.isEmpty
            ? 'item-${sha256.convert(utf8.encode(jsonEncode([name, unit])))}'
            : matches.single.id;
      }
    }
    return store.transaction((tx) async {
      await recheck();
      final receipt = await tx.get('supply_operations', op);
      if (receipt != null) {
        if (receipt.data['actorFirebaseUid'] != admin.uid ||
            receipt.data['type'] != type ||
            receipt.data['fingerprint'] != fingerprint ||
            receipt.data['result'] is! Map) {
          throw const SupplyException(409, 'SUPPLY_IDEMPOTENCY_CONFLICT');
        }
        await recheck();
        return {
          ...savedResult(receipt.data['result']),
          'replayed': true,
          'semantics': 'operation_result',
        };
      }
      final result = <String, Object?>{};
      String? itemId;
      String? linkedRequestId;
      String? linkedPledgeId;
      int? before, after, delta;
      if (type == 'confirmSupplyPledgeReceipt') {
        final pledgeId = id(input['pledgeId']);
        linkedPledgeId = pledgeId;
        final version = quantity(input['expectedVersion'], zero: true);
        final amount = quantity(input['receivedQty']);
        final pledge = await tx.get('supply_pledges', pledgeId);
        final previousReceipt = await tx.get(
          'supply_pledge_receipts',
          pledgeId,
        );
        if (pledge == null) {
          throw const SupplyException(404, 'SUPPLY_NOT_FOUND');
        }
        final receiptState = supplyPledgeReceiptJson(pledgeId, previousReceipt);
        if (version != receiptState['version'] || previousReceipt != null) {
          throw const SupplyException(409, 'PLEDGE_RECEIPT_CONFLICT');
        }
        // Physical receipt is an independent administrator decision, not a resident delivery update.
        if (!{'pledged', 'delivered'}.contains(pledge.data['status'])) {
          throw const SupplyException(409, 'PLEDGE_RESIDENT_STATE_CONFLICT');
        }
        final pledgedQty = quantity(pledge.data['qty']);
        itemId = id(pledge.data['itemId']);
        final item = await tx.get('supply_items', itemId);
        if (item == null) {
          throw const SupplyException(404, 'SUPPLY_ITEM_NOT_FOUND');
        }
        final unit = text(item.data['unit'], max: 32);
        if (pledge.data['unit'] != unit) {
          throw const SupplyException(409, 'SUPPLY_ITEM_METADATA_MISMATCH');
        }
        before = counter(item, 'inventoryQty');
        delta = amount;
        after = add(before, amount);
        await recheck();
        tx.update('supply_items', item, {'inventoryQty': after});
        tx.create(
          'supply_pledge_receipts',
          pledgeId,
          {
            'schemaVersion': 1,
            'pledgeId': pledgeId,
            'itemId': itemId,
            'unit': unit,
            'pledgedQty': pledgedQty,
            'receivedQty': amount,
            'status': 'received',
            'version': 1,
            'receivedByAdminUid': admin.uid,
            'operationId': op,
          },
          serverTimes: {'receivedAt'},
        );
        result.addAll({
          'pledgeId': pledgeId,
          'itemId': itemId,
          'unit': unit,
          'pledgedQty': pledgedQty,
          'receivedQty': amount,
          'receiptStatus': 'received',
          'version': 1,
          'stockQty': after,
          'inventoryQty': after,
          'reservedQty': 0,
          'availableQty': after,
          'stationId': 'OFFICE001',
          'residentStatus': pledge.data['status'],
        });
      } else if ({
        'addInventory',
        'updateStock',
        'issueInventory',
      }.contains(type)) {
        itemId = selectedItem ?? id(input['itemId']);
        final item = await tx.get('supply_items', itemId);
        if (item == null &&
            (type != 'addInventory' || input.containsKey('itemId'))) {
          throw const SupplyException(404, 'SUPPLY_ITEM_NOT_FOUND');
        }
        final amount = quantity(
          input[type == 'addInventory' ? 'stockQty' : 'qty'],
        );
        delta = type == 'issueInventory' ? -amount : amount;
        if (item != null) {
          before = counter(item, 'inventoryQty');
          final unit = text(item.data['unit'], max: 32);
          if ((input.containsKey('unit') &&
                  text(input['unit'], max: 32) != unit) ||
              (type == 'addInventory' &&
                  (text(input['name']) != item.data['name'] ||
                      text(input['category'], max: 64) !=
                          item.data['category']))) {
            throw const SupplyException(409, 'SUPPLY_ITEM_METADATA_MISMATCH');
          }
          SupplyDocument? issues;
          int? issuedTotal, issueVersion;
          if (type == 'issueInventory' && input.containsKey('requestId')) {
            linkedRequestId = id(input['requestId']);
            final request = await tx.get('supply_requests', linkedRequestId);
            final handling = await tx.get(
              'supply_request_handling',
              linkedRequestId,
            );
            issues = await tx.get('supply_request_issues', linkedRequestId);
            if (request == null ||
                request.data['status'] != 'pending' ||
                request.data['itemId'] != itemId ||
                request.data['unit'] != unit ||
                supplyHandlingJson(linkedRequestId, handling)['status'] !=
                    'processing') {
              throw const SupplyException(409, 'SUPPLY_REQUEST_ISSUE_CONFLICT');
            }
            final requested = quantity(request.data['quantity']);
            final previousQty = issues == null
                ? 0
                : quantity(issues.data['issuedQty'], zero: true);
            issueVersion = issues == null
                ? 0
                : quantity(issues.data['version'], zero: true);
            if (input['expectedIssueVersion'] != issueVersion ||
                (issues != null &&
                    (issues.data['itemId'] != itemId ||
                        issues.data['unit'] != unit))) {
              throw const SupplyException(409, 'SUPPLY_ISSUE_VERSION_CONFLICT');
            }
            issuedTotal = previousQty + amount;
            if (issuedTotal > requested)
              throw const SupplyException(409, 'SUPPLY_REQUEST_OVER_ISSUE');
            result.addAll({
              'requestId': linkedRequestId,
              'issuedQty': issuedTotal,
              'remainingQty': requested - issuedTotal,
              'issueVersion': issueVersion + 1,
            });
          } else if (input.containsKey('expectedIssueVersion')) {
            throw const SupplyException(400, 'SUPPLY_ARGUMENT_INVALID');
          }
          after = add(before, delta);
          await auth.authenticate(bearer, permission: permission);
          if (issuedTotal != null) {
            final fields = <String, Object?>{
              'requestId': linkedRequestId,
              'itemId': itemId,
              'unit': unit,
              'issuedQty': issuedTotal,
              'version': issueVersion! + 1,
              'actorFirebaseUid': admin.uid,
            };
            if (issues == null) {
              tx.create(
                'supply_request_issues',
                linkedRequestId!,
                fields,
                serverTimes: {'updatedAt'},
              );
            } else {
              tx.update(
                'supply_request_issues',
                issues,
                fields,
                serverTimes: {'updatedAt'},
              );
            }
          }
          tx.update('supply_items', item, {'inventoryQty': after});
          result.addAll({
            'itemId': itemId,
            'unit': unit,
            'stockQty': after,
            'inventoryQty': after,
          });
        } else {
          before = 0;
          after = amount;
          await auth.authenticate(bearer, permission: permission);
          tx.create('supply_items', itemId, {
            'name': text(input['name']),
            'unit': text(input['unit'], max: 32),
            'category': text(input['category'], max: 64),
            'inventoryQty': after,
            'totalRequestedQty': 0,
            'totalPledgedQty': 0,
          });
          result.addAll({
            'itemId': itemId,
            'unit': text(input['unit'], max: 32),
            'stockQty': after,
            'inventoryQty': after,
          });
        }
        result.addAll({
          'reservedQty': 0,
          'availableQty': after,
          'stationId': 'OFFICE001',
        });
      } else {
        final requestId = input.containsKey('requestId')
            ? id(input['requestId'])
            : type == 'addSupplyRequest'
            ? 'request-${sha256.convert(utf8.encode(op))}'
            : throw const SupplyException(400, 'SUPPLY_INVALID_ID');
        final request = await tx.get('supply_requests', requestId);
        linkedRequestId = requestId;
        if (supplyHandlingTypes.contains(type)) {
          if (request == null) {
            throw const SupplyException(404, 'SUPPLY_REQUEST_NOT_FOUND');
          }
          final record = await tx.get('supply_request_handling', requestId);
          final handling = supplyHandlingJson(requestId, record);
          if (handling['schemaVersion'] != 2) {
            throw const SupplyException(
              409,
              'SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED',
            );
          }
          final version = quantity(input['expectedVersion'], zero: true);
          if (handling['version'] != version ||
              handling['status'] == 'completed') {
            throw const SupplyException(409, 'SUPPLY_HANDLING_CONFLICT');
          }
          // Parent is read inside this transaction: a concurrent resident cancel
          // conflicts at commit and is re-read on retry, never overwritten.
          if (request.data['status'] != 'pending') {
            throw const SupplyException(409, 'SUPPLY_RESIDENT_STATE_CONFLICT');
          }
          final starting = type == 'startSupplyRequestProcessing';
          if ((starting &&
                  (record != null || handling['status'] != 'pending')) ||
              (!starting &&
                  (record == null || handling['status'] != 'processing'))) {
            throw const SupplyException(409, 'SUPPLY_HANDLING_CONFLICT');
          }
          if (!starting) {
            if (!requestIssueTracking)
              throw const SupplyException(
                409,
                'SUPPLY_ISSUANCE_VERIFICATION_REQUIRED',
              );
            final issued = await tx.get('supply_request_issues', requestId);
            final issuance = supplyIssuanceJson(request, issued);
            if (issuance['remainingQty'] != 0 || issuance['overIssued'] == true)
              throw const SupplyException(
                409,
                'SUPPLY_REQUEST_NOT_FULLY_ISSUED',
              );
          }
          await recheck();
          if (starting) {
            tx.create(
              'supply_request_handling',
              requestId,
              {
                'schemaVersion': 2,
                'requestId': requestId,
                'status': 'processing',
                'version': 1,
                'startedByAdminUid': admin.uid,
              },
              serverTimes: {'startedAt'},
            );
          } else {
            tx.update(
              'supply_request_handling',
              record!,
              {
                'status': 'completed',
                'version': version + 1,
                'completedByAdminUid': admin.uid,
              },
              serverTimes: {'completedAt'},
            );
          }
          result.addAll({
            'requestId': requestId,
            'handlingStatus': starting ? 'processing' : 'completed',
            'version': version + 1,
            'residentStatus': request.data['status'],
          });
        } else if (type == 'addSupplyRequest') {
          if (request != null) {
            throw const SupplyException(409, 'SUPPLY_REQUEST_EXISTS');
          }
          itemId = id(input['itemId']);
          final item = await tx.get('supply_items', itemId);
          final user = await tx.get('users', id(input['userId']));
          if (item == null || user == null) {
            throw const SupplyException(404, 'SUPPLY_ITEM_OR_USER_NOT_FOUND');
          }
          final unit = text(item.data['unit'], max: 32),
              userName = text(user.data['name']);
          if ((input.containsKey('unit') &&
                  text(input['unit'], max: 32) != unit) ||
              (input.containsKey('userName') &&
                  input['userName'] != userName)) {
            throw const SupplyException(409, 'SUPPLY_ITEM_METADATA_MISMATCH');
          }
          final qty = quantity(input['quantity'] ?? input['qty']);
          final total = add(counter(item, 'totalRequestedQty'), qty);
          await auth.authenticate(bearer, permission: permission);
          tx.create(
            'supply_requests',
            requestId,
            {
              'userId': user.id,
              'userName': userName,
              'itemId': itemId,
              'itemName': text(item.data['name']),
              'unit': unit,
              'quantity': qty,
              'status': 'pending',
            },
            serverTimes: {'createdAt'},
          );
          tx.update('supply_items', item, {'totalRequestedQty': total});
          result.addAll({
            'requestId': requestId,
            'status': 'pending',
            'qty': qty,
            'unit': unit,
          });
        } else {
          if (request == null) {
            throw const SupplyException(404, 'SUPPLY_REQUEST_NOT_FOUND');
          }
          if (request.data['status'] != 'pending') {
            throw const SupplyException(409, 'SUPPLY_STATE_CONFLICT');
          }
          final handling = supplyHandlingJson(
            requestId,
            await tx.get('supply_request_handling', requestId),
          );
          if (handling['status'] == 'completed') {
            throw const SupplyException(409, 'SUPPLY_HANDLING_CONFLICT');
          }
          if (handling['schemaVersion'] == 1) {
            throw const SupplyException(
              409,
              'SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED',
            );
          }
          final oldQty = quantity(request.data['quantity']);
          itemId = id(request.data['itemId']);
          if (type == 'updateSupplyRequestStatus') {
            if (input['status'] == 'fulfilled') {
              throw const SupplyException(
                409,
                'SUPPLY_FULFILLMENT_CONTRACT_REQUIRED',
              );
            }
            if (input['status'] != 'cancelled') {
              throw const SupplyException(400, 'SUPPLY_STATUS_INVALID');
            }
            await auth.authenticate(bearer, permission: permission);
            tx.update(
              'supply_requests',
              request,
              {'status': 'cancelled'},
              serverTimes: {'updatedAt'},
            );
            result.addAll({
              'requestId': requestId,
              'status': 'cancelled',
              'qty': oldQty,
            });
          } else {
            final item = await tx.get('supply_items', itemId);
            if (item == null) {
              throw const SupplyException(404, 'SUPPLY_ITEM_NOT_FOUND');
            }
            final qty = quantity(input['quantity'] ?? input['qty']);
            if ((input.containsKey('expectedQuantity') &&
                    quantity(input['expectedQuantity']) != oldQty) ||
                request.data['unit'] != item.data['unit'] ||
                (input.containsKey('unit') &&
                    input['unit'] != item.data['unit'])) {
              throw const SupplyException(409, 'SUPPLY_REQUEST_CONFLICT');
            }
            final total = add(counter(item, 'totalRequestedQty'), qty - oldQty);
            await auth.authenticate(bearer, permission: permission);
            tx.update(
              'supply_requests',
              request,
              {'quantity': qty},
              serverTimes: {'updatedAt'},
            );
            tx.update('supply_items', item, {'totalRequestedQty': total});
            result.addAll({
              'requestId': requestId,
              'status': 'pending',
              'qty': qty,
            });
          }
        }
      }
      // Receipt and business writes commit atomically. No redundant personal data.
      tx.create(
        'supply_operations',
        op,
        {
          'type': type,
          'actorFirebaseUid': admin.uid,
          'fingerprint': fingerprint,
          'result': result,
          'itemId': itemId,
          'qty': delta,
          'beforeQty': before,
          'afterQty': after,
          'requestId': linkedRequestId,
          'pledgeId': linkedPledgeId,
        },
        serverTimes: {'createdAt'},
      );
      return {...result, 'replayed': false, 'semantics': 'operation_result'};
    });
  }

  void close() => store.close();
}
