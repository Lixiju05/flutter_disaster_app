import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../services/notifications/notification_store.dart'
    show decodeFirestoreFields;
import '../services/supply_firestore/supply_store.dart' show supplyFields;
import '../services/sos/firestore_sos_event_store.dart';

class ProductionWriteRejected implements Exception {
  final String code;
  const ProductionWriteRejected([this.code = 'PRODUCTION_WRITE_REJECTED']);
  @override
  String toString() => code;
}

/// Server-owned, expiring business authority. Not a client manifest or role grant.
/// Production remains read-only unless configuration AND the transaction gate agree.
class ProductionWritePolicy {
  static const project = 'bitchat-android-disaster-app';
  static const root = 'projects/$project/databases/(default)/documents';
  static const gate = '$root/admin_deployment_policies/production-writer';
  static const runtime =
      'hucares-production-business-runtime@$project.iam.gserviceaccount.com';
  static const writer =
      'hucares-production-writer@$project.iam.gserviceaccount.com';
  static final Object _key = Object();
  static const targets = {
    'startSosEventProcessing': 'sosEventId',
    'completeSosEventProcessing': 'sosEventId',
    'startHealthReportProcessing': 'uid',
    'completeHealthReportProcessing': 'uid',
    'startMeshReportProcessing': 'reporterHandle',
    'completeMeshReportProcessing': 'reporterHandle',
    'startSupplyRequestProcessing': 'requestId',
    'completeSupplyRequestProcessing': 'requestId',
    'issueInventory': 'itemId',
    'confirmSupplyPledgeReceipt': 'pledgeId',
    'addInventory': 'itemId',
    'updateStock': 'itemId',
  };
  final String approvalId;
  final DateTime until;
  final DateTime Function() clock;
  ProductionWritePolicy._(this.approvalId, this.until, this.clock);
  factory ProductionWritePolicy.load(
    Map<String, String> e, {
    DateTime Function()? clock,
  }) {
    final now = clock ?? DateTime.now;
    final until = DateTime.tryParse(e['DEPLOYMENT_PRODUCTION_UNTIL'] ?? '');
    final id = e['DEPLOYMENT_PRODUCTION_APPROVAL'] ?? '';
    if (e['DEPLOYMENT_PRODUCTION_WRITER'] != 'true' ||
        e['DEPLOYMENT_MODE'] != 'production-readwrite' ||
        e['FIREBASE_PROJECT_ID'] != project ||
        e['FIREBASE_DATABASE_ID'] != '(default)' ||
        e['DEPLOYMENT_CONTAINER'] != 'true' ||
        e['DEPLOYMENT_CREDENTIAL_MODE'] != 'metadata' ||
        e['FIREBASE_ADMIN_ROLE_COLLECTION'] != 'admins' ||
        e['FIRESTORE_WRITER_SERVICE_ACCOUNT'] != writer ||
        e['FIRESTORE_RUNTIME_SERVICE_ACCOUNT'] != runtime ||
        e['DEPLOYMENT_WRITER_ENABLED'] != 'true' ||
        e['ADMIN_NOTICE_PUBLISHING_ENABLED'] != 'false' ||
        e['DEPLOYMENT_CONTROLLED_STAGING'] == 'true' ||
        e.keys.any((k) => k.startsWith('DEPLOYMENT_SCOPE_')) ||
        !RegExp(r'^prod-[a-z0-9-]{8,64}$').hasMatch(id) ||
        until == null ||
        !until.isUtc ||
        !now().isBefore(until) ||
        until.difference(now()) > const Duration(days: 7)) {
      throw const ProductionWriteRejected('PRODUCTION_APPROVAL_REQUIRED');
    }
    return ProductionWritePolicy._(id, until, now);
  }
  void active() {
    if (!clock().isBefore(until)) {
      throw const ProductionWriteRejected('PRODUCTION_WRITE_REVOKED');
    }
  }

  void validateGate(Map raw) {
    active();
    if (raw['name'] != gate || raw['fields'] is! Map) {
      throw const ProductionWriteRejected('PRODUCTION_WRITE_REVOKED');
    }
    final f = decodeFirestoreFields(raw['fields'] as Map);
    if (f['enabled'] != true ||
        f['schemaVersion'] != 1 ||
        f['approvalId'] != approvalId ||
        DateTime.tryParse('${f['expiresAt']}') != until ||
        f['writerServiceAccount'] != writer ||
        f['runtimeServiceAccount'] != runtime) {
      throw const ProductionWriteRejected('PRODUCTION_WRITE_REVOKED');
    }
  }

  Future<void> checkGate(http.Client reader) async {
    final r = await reader
        .get(Uri.https('firestore.googleapis.com', '/v1/$gate'))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) {
      throw const ProductionWriteRejected('PRODUCTION_WRITE_REVOKED');
    }
    validateGate(jsonDecode(r.body) as Map);
  }

  static bool id(Object? v) =>
      v is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(v);
  Future<T> run<T>(
    String actorUid,
    Map<String, dynamic> input,
    Future<T> Function() action,
  ) {
    active();
    final type = input['type'];
    if (!id(actorUid) ||
        !targets.containsKey(type) ||
        !id(input['clientRequestId']) ||
        (type != 'addInventory' && !id(input[targets[type]])) ||
        (input.containsKey('itemId') && !id(input['itemId']))) {
      throw const ProductionWriteRejected('PRODUCTION_OPERATION_REJECTED');
    }
    // Input validation, status rules and authentication are independently repeated
    // by the existing business services. This context never trusts an HTTP actor field.
    return runZoned(
      action,
      zoneValues: {
        _key: _ProductionContext(this, actorUid, Map.unmodifiable(input)),
      },
    );
  }

  _ProductionContext _context() {
    active();
    final c = Zone.current[_key];
    if (c is! _ProductionContext || !identical(c.policy, this)) {
      throw const ProductionWriteRejected('PRODUCTION_CONTEXT_REQUIRED');
    }
    return c;
  }

  Set<String> _writeFields(_ProductionContext c, String path) {
    final seg = path.split('/'), type = c.input['type'] as String;
    final health = type.contains('HealthReport'),
        sos = type.contains('SosEvent');
    if ((health || sos) &&
        seg.length == 4 &&
        seg[0] == 'sos_events' &&
        seg[2] == 'actions' &&
        seg[3] == c.op) {
      return FirestoreSosEventStore.actionFields.toSet();
    }
    if ((health || sos) && seg.length == 2 && seg[0] == 'sos_events') {
      if (sos && seg[1] != c.input['sosEventId']) {
        throw const ProductionWriteRejected();
      }
      return FirestoreSosEventStore.eventFields
          .where((f) => f.startsWith('handling.'))
          .toSet();
    }
    if (seg.length != 2) throw const ProductionWriteRejected();
    final collection = seg[0];
    Set<String> permitted;
    if (health) {
      permitted = {'health_report_handling', 'health_report_operations'};
    } else if (type.contains('MeshReport')) {
      permitted = {'mesh_report_handling', 'mesh_report_operations'};
    } else if (type.contains('SupplyRequest')) {
      permitted = {'supply_request_handling', 'supply_operations'};
      if (collection == 'supply_request_handling' &&
          seg[1] != c.input['requestId']) {
        throw const ProductionWriteRejected();
      }
    } else if (type == 'confirmSupplyPledgeReceipt') {
      permitted = {
        'supply_items',
        'supply_pledge_receipts',
        'supply_operations',
      };
      if (collection == 'supply_pledge_receipts' &&
          seg[1] != c.input['pledgeId']) {
        throw const ProductionWriteRejected();
      }
    } else if (type == 'issueInventory') {
      permitted = {
        'supply_items',
        'supply_request_issues',
        'supply_operations',
      };
    } else if (type == 'addInventory' || type == 'updateStock') {
      permitted = {'supply_items', 'supply_operations'};
    } else {
      throw const ProductionWriteRejected();
    }
    if (!permitted.contains(collection)) throw const ProductionWriteRejected();
    if (collection.endsWith('_operations') && seg[1] != c.op) {
      throw const ProductionWriteRejected('PRODUCTION_AUDIT_ID_REJECTED');
    }
    if (collection == 'supply_items') {
      if (c.input['itemId'] != null && seg[1] != c.input['itemId']) {
        throw const ProductionWriteRejected();
      }
      return type == 'addInventory'
          ? supplyFields[collection]!.toSet()
          : {'inventoryQty'};
    }
    return supplyFields[collection]!.toSet();
  }

  static Set<String> leaves(Map fields, [String prefix = '']) {
    final result = <String>{};
    for (final e in fields.entries) {
      final name = '$prefix${e.key}', value = e.value;
      if (value is Map &&
          value['mapValue'] is Map &&
          (value['mapValue'] as Map)['fields'] is Map) {
        result.addAll(leaves(value['mapValue']['fields'] as Map, '$name.'));
      } else {
        result.add(name);
      }
    }
    return result;
  }

  void validateCommit(Map body) {
    final c = _context();
    if (!c.transactions.contains(body['transaction']) ||
        body.keys.any((k) => !{'transaction', 'writes'}.contains(k)) ||
        body['writes'] is! List ||
        (body['writes'] as List).isEmpty ||
        (body['writes'] as List).length > 8) {
      throw const ProductionWriteRejected('PRODUCTION_TRANSACTION_REQUIRED');
    }
    final readVersions = c.readVersions[body['transaction']];
    if (readVersions == null) throw const ProductionWriteRejected();
    final seen = <String>{};
    var audit = false;
    for (final raw in body['writes'] as List) {
      if (raw is! Map ||
          raw.keys.any(
            (k) => !{
              'update',
              'updateMask',
              'updateTransforms',
              'currentDocument',
            }.contains(k),
          )) {
        throw const ProductionWriteRejected('PRODUCTION_WRITE_KIND_REJECTED');
      }
      final update = raw['update'];
      if (update is! Map ||
          update.keys.any((k) => !{'name', 'fields'}.contains(k)) ||
          update['name'] is! String ||
          update['fields'] is! Map ||
          !(update['name'] as String).startsWith('$root/')) {
        throw const ProductionWriteRejected('PRODUCTION_RESOURCE_REJECTED');
      }
      final name = update['name'] as String,
          path = name.substring(root.length + 1);
      if (!seen.add(name) ||
          !readVersions.containsKey(name) ||
          path.split('/').any((s) => !id(s))) {
        throw const ProductionWriteRejected('PRODUCTION_READ_PROOF_REQUIRED');
      }
      final allowed = _writeFields(c, path);
      bool allows(String f) =>
          allowed.contains(f) ||
          allowed.any(
            (a) =>
                f.startsWith('$a.') && {'result', 'sourceSnapshot'}.contains(a),
          );
      final fields = update['fields'] as Map;
      if (leaves(fields).any((f) => !allows(f))) {
        throw const ProductionWriteRejected('PRODUCTION_FIELDS_REJECTED');
      }
      final pc = raw['currentDocument'];
      final old = readVersions[name];
      final decoded = decodeFirestoreFields(fields);
      final handling =
          path.startsWith('sos_events/') && !path.contains('/actions/')
          ? decoded['handling']
          : decoded;
      if (handling is Map &&
          handling.containsKey('version') &&
          c.input.containsKey('expectedVersion') &&
          (c.input['expectedVersion'] is! int ||
              handling['version'] != (c.input['expectedVersion'] as int) + 1)) {
        throw const ProductionWriteRejected('PRODUCTION_VERSION_REJECTED');
      }
      if (path.startsWith('supply_items/') &&
          old != null &&
          fields.keys.any((k) => k != 'inventoryQty')) {
        throw const ProductionWriteRejected('PRODUCTION_STOCK_FIELDS_REJECTED');
      }

      if (pc is! Map ||
          pc.length != 1 ||
          (old == null ? pc['exists'] != false : pc['updateTime'] != old)) {
        throw const ProductionWriteRejected('PRODUCTION_PRECONDITION_REJECTED');
      }
      final mask = raw['updateMask'];
      if (old != null) {
        if (mask is! Map ||
            mask.length != 1 ||
            mask['fieldPaths'] is! List ||
            (mask['fieldPaths'] as List).isEmpty ||
            !(mask['fieldPaths'] as List).every(
              (f) => f is String && allows(f),
            ) ||
            !leaves(fields).every(
              (f) => (mask['fieldPaths'] as List).any(
                (m) => f == m || f.startsWith('$m.'),
              ),
            )) {
          throw const ProductionWriteRejected('PRODUCTION_MASK_REJECTED');
        }
      } else if (mask != null) {
        throw const ProductionWriteRejected();
      }
      final transforms = raw['updateTransforms'] ?? const [];
      if (transforms is! List ||
          transforms.any(
            (t) =>
                t is! Map ||
                t.length != 2 ||
                t['fieldPath'] is! String ||
                !allows(t['fieldPath']) ||
                !RegExp(r'(At|Time)$').hasMatch(t['fieldPath']) ||
                t['setToServerValue'] != 'REQUEST_TIME',
          )) {
        throw const ProductionWriteRejected('PRODUCTION_TRANSFORM_REJECTED');
      }
      final f = decodeFirestoreFields(fields);
      for (final actorKey in [
        'actorFirebaseUid',
        'receivedByAdminUid',
        'startedByAdminUid',
        'completedByAdminUid',
      ]) {
        if (f.containsKey(actorKey) && f[actorKey] != c.actor) {
          throw const ProductionWriteRejected('PRODUCTION_ACTOR_REJECTED');
        }
      }
      final collection = path.split('/').first;
      if (collection.endsWith('_operations') || path.contains('/actions/')) {
        if (old != null ||
            f['actorFirebaseUid'] != c.actor ||
            !transforms.any(
              (t) => {'createdAt', 'actedAt'}.contains(t['fieldPath']),
            )) {
          throw const ProductionWriteRejected('PRODUCTION_AUDIT_REQUIRED');
        }
        audit = true;
      }
      if (collection == 'supply_items' &&
          (f['inventoryQty'] is! int || (f['inventoryQty'] as int) < 0)) {
        throw const ProductionWriteRejected('PRODUCTION_STOCK_REJECTED');
      }
    }
    if (!audit)
      throw const ProductionWriteRejected('PRODUCTION_AUDIT_REQUIRED');
  }
}

class _ProductionContext {
  final ProductionWritePolicy policy;
  final String actor;
  final Map<String, dynamic> input;
  final Set<String> transactions = {};
  final Map<String, Map<String, String?>> readVersions = {};
  String get op => input['clientRequestId'] as String;
  _ProductionContext(this.policy, this.actor, this.input);
}

/// Cannot be used outside an authenticated request Zone; all writes are transactions.
/// Gate is read inside the transaction, so revocation races abort the commit.
class ProductionWriterClient extends http.BaseClient {
  final http.Client inner;
  final ProductionWritePolicy policy;
  ProductionWriterClient(this.inner, this.policy);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final c = policy._context(), u = request.url;
    const prefix = '/v1/${ProductionWritePolicy.root}';
    if (u.scheme != 'https' ||
        u.host != 'firestore.googleapis.com' ||
        u.port != 443 ||
        u.hasQuery ||
        u.hasFragment ||
        u.userInfo.isNotEmpty ||
        request.method != 'POST' ||
        request is! http.Request ||
        !u.path.startsWith('$prefix:')) {
      throw const ProductionWriteRejected();
    }
    final rpc = u.path.substring(prefix.length);
    if (!{
      ':beginTransaction',
      ':batchGet',
      ':commit',
      ':rollback',
    }.contains(rpc)) {
      throw const ProductionWriteRejected('PRODUCTION_RPC_REJECTED');
    }
    final body = jsonDecode(request.body) as Map;
    if (rpc == ':commit') {
      policy.validateCommit(body);
    }
    if (rpc == ':beginTransaction') {
      final options = body['options'];
      final readWrite = options is Map ? options['readWrite'] : null;
      if (body.length != 1 ||
          options is! Map ||
          options.length != 1 ||
          readWrite is! Map ||
          readWrite.keys.any((k) => k != 'retryTransaction') ||
          (readWrite.containsKey('retryTransaction') &&
              !c.transactions.contains(readWrite['retryTransaction']))) {
        throw const ProductionWriteRejected();
      }
    }
    if (rpc == ':rollback' &&
        (body.length != 1 || !c.transactions.contains(body['transaction']))) {
      throw const ProductionWriteRejected();
    }
    if (rpc == ':batchGet') {
      final docs = body['documents'];
      if (!c.transactions.contains(body['transaction']) ||
          docs is! List ||
          docs.isEmpty ||
          docs.length > 12 ||
          body.keys.any(
            (k) => !{'documents', 'transaction', 'mask'}.contains(k),
          ) ||
          docs.any(
            (n) =>
                n is! String ||
                !n.startsWith('${ProductionWritePolicy.root}/') ||
                !{
                  'sos_events',
                  'health_reports',
                  'health_report_handling',
                  'health_report_operations',
                  'mesh_reports',
                  'mesh_report_handling',
                  'mesh_report_operations',
                  'supply_items',
                  'supply_requests',
                  'supply_pledges',
                  'supply_pledge_receipts',
                  'supply_operations',
                  'supply_request_issues',
                  'supply_request_handling',
                }.contains(
                  n
                      .substring(ProductionWritePolicy.root.length + 1)
                      .split('/')
                      .first,
                ),
          )) {
        throw const ProductionWriteRejected('PRODUCTION_READ_SCOPE_REJECTED');
      }
    }
    request.followRedirects = false;
    final response = await inner
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200 ||
        !{':beginTransaction', ':batchGet'}.contains(rpc)) {
      return response;
    }
    final complete = await http.Response.fromStream(response);
    if (rpc == ':beginTransaction') {
      final tx = (jsonDecode(complete.body) as Map)['transaction'];
      if (tx is! String || tx.isEmpty) throw const ProductionWriteRejected();
      try {
        final gateRead = await inner.post(
          Uri.https('firestore.googleapis.com', '$prefix:batchGet'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'documents': [ProductionWritePolicy.gate],
            'transaction': tx,
          }),
        );
        final rows = jsonDecode(gateRead.body);
        if (gateRead.statusCode != 200 ||
            rows is! List ||
            rows.length != 1 ||
            rows.single['found'] is! Map) {
          throw const ProductionWriteRejected('PRODUCTION_WRITE_REVOKED');
        }
        policy.validateGate(rows.single['found'] as Map);
      } catch (_) {
        try {
          await inner
              .post(
                Uri.https('firestore.googleapis.com', '$prefix:rollback'),
                headers: {'content-type': 'application/json'},
                body: jsonEncode({'transaction': tx}),
              )
              .timeout(const Duration(seconds: 3));
        } catch (_) {
          /* No writes were submitted. */
        }
        rethrow;
      }
      c.transactions.add(tx);
      c.readVersions[tx] = {};
    } else {
      final rows = jsonDecode(complete.body);
      if (rows is! List) throw const ProductionWriteRejected();
      for (final row in rows) {
        if (row is! Map) throw const ProductionWriteRejected();
        if (row['found'] is Map) {
          c.readVersions[body['transaction']]![row['found']['name'] as String] =
              row['found']['updateTime'] as String;
        } else if (row['missing'] is String) {
          c.readVersions[body['transaction']]![row['missing'] as String] = null;
        }
      }
    }
    return http.StreamedResponse(
      Stream.value(complete.bodyBytes),
      complete.statusCode,
      headers: complete.headers,
    );
  }

  @override
  void close() => inner.close();
}
