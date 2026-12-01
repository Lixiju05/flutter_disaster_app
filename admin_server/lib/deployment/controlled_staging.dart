import 'dart:io' show gzip;
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import '../services/notifications/notification_store.dart'
    show decodeFirestoreFields;

class ScopeRejected implements Exception {
  final String code;
  const ScopeRejected([this.code = 'STAGING_CAPABILITY_REJECTED']);
  @override
  String toString() => code;
}

/// Immutable deployment authority, not a client-supplied or writable journal.
/// Finite create-only audit IDs are durable operation limits across restarts.
class ControlledStaging {
  static const root = 'projects/hucares-staging/databases/(default)/documents';
  static final Object _zoneKey = Object();
  final Map<String, dynamic> manifest;
  final DateTime Function() clock;
  String get runId => manifest['runId'] as String;
  String get adminUid => manifest['adminUid'] as String;
  DateTime get expires => DateTime.parse(manifest['expiresAt'] as String);
  String get gate => '$root/admin_deployment_runs/$runId';
  List<Map<String, dynamic>> get slots =>
      (manifest['slots'] as List).cast<Map<String, dynamic>>();
  List<String> get noticeIds => (manifest['noticeIds'] as List).cast<String>();
  static const types = {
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
  };
  static const collections = {
    'sos_events',
    'supply_items',
    'supply_request_handling',
    'supply_request_issues',
    'supply_pledge_receipts',
    'supply_operations',
    'health_report_handling',
    'health_report_operations',
    'mesh_report_handling',
    'mesh_report_operations',
  };
  ControlledStaging._(this.manifest, this.clock);
  factory ControlledStaging.load(
    Map<String, String> env, {
    DateTime Function()? clock,
  }) {
    try {
      if (env['DEPLOYMENT_MODE'] != 'staging' ||
          env['FIREBASE_PROJECT_ID'] != 'hucares-staging' ||
          env['FIREBASE_DATABASE_ID'] != '(default)' ||
          env['DEPLOYMENT_CONTAINER'] != 'true' ||
          env['DEPLOYMENT_CREDENTIAL_MODE'] != 'metadata' ||
          env['DEPLOYMENT_CONTROLLED_STAGING'] != 'true')
        throw const ScopeRejected();
      final encoded = base64Decode(env['DEPLOYMENT_SCOPE_BASE64'] ?? '');
      if (encoded.length > 24000 ||
          !{
            'json',
            'gzip',
          }.contains(env['DEPLOYMENT_SCOPE_ENCODING'] ?? 'json'))
        throw const ScopeRejected();
      final bytes = env['DEPLOYMENT_SCOPE_ENCODING'] == 'gzip'
          ? gzip.decode(encoded)
          : encoded;
      if (bytes.isEmpty ||
          bytes.length > 128000 ||
          sha256.convert(bytes).toString() != env['DEPLOYMENT_SCOPE_SHA256'])
        throw const ScopeRejected();
      final m = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      Object? freeze(Object? value) => value is Map
          ? Map<String, dynamic>.unmodifiable(
              value.map((k, v) => MapEntry('$k', freeze(v))),
            )
          : value is List
          ? List<Object?>.unmodifiable(value.map(freeze))
          : value;
      final s = ControlledStaging._(
        freeze(m) as Map<String, dynamic>,
        clock ?? DateTime.now,
      );
      if (m['schemaVersion'] != 1 ||
          m['projectId'] != 'hucares-staging' ||
          m['databaseId'] != '(default)' ||
          !RegExp(r'^stg115bp-\d{8}-[a-f0-9]{10}$').hasMatch(s.runId) ||
          s.adminUid != 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1' ||
          !s.expires.isUtc ||
          s.expires.difference(s.clock()) > const Duration(hours: 48) ||
          s.slots.isEmpty ||
          s.slots.length > 64 ||
          s.noticeIds.isEmpty ||
          s.noticeIds.length > 24 ||
          s.noticeIds.toSet().length != s.noticeIds.length ||
          s.noticeIds.any(
            (id) =>
                !RegExp(r'^[a-f0-9]{16}$').hasMatch(id) ||
                id == '0000000000000000',
          ) ||
          m['noticePublicKey'] !=
              '10f835a2f82b877a2c1c705ef3c71d3640a40b4e39f6ca4197c17eaefb05a176')
        throw const ScopeRejected();
      final ids = <String>{};
      for (final slot in s.slots) {
        if (!RegExp(r'^[a-f0-9-]{36}$').hasMatch(slot['id'] as String) ||
            !ids.add(slot['id'] as String) ||
            !types.containsKey(slot['type']) ||
            slot['target'] is! Map ||
            (slot['target'] as Map)[types[slot['type']]] is! String ||
            slot['reads'] is! List ||
            (slot['reads'] as List).length > 16 ||
            slot['writes'] is! List ||
            (slot['writes'] as List).isEmpty ||
            (slot['writes'] as List).length > 4)
          throw const ScopeRejected();
        final paths = <String>{};
        var audit = false;
        for (final raw in slot['writes'] as List) {
          final w = raw as Map;
          final path = w['path'] as String, seg = path.split('/');
          if (!validPath(path) ||
              !paths.add(path) ||
              !(seg.length == 2 && collections.contains(seg[0]) ||
                  seg.length == 4 &&
                      seg[0] == 'sos_events' &&
                      seg[2] == 'actions') ||
              !{'create', 'update', 'upsert'}.contains(w['mode']) ||
              w['fields'] is! List ||
              (w['fields'] as List).isEmpty ||
              (w['fields'] as List).any(
                (f) =>
                    f is! String ||
                    !RegExp(r'^[a-zA-Z][a-zA-Z0-9_.]*$').hasMatch(f),
              ))
            throw const ScopeRejected();
          if (seg.last == slot['id'] &&
              w['mode'] == 'create' &&
              (seg.length == 4 || seg[0].endsWith('_operations')))
            audit = true;
        }
        if (!audit ||
            (slot['reads'] as List).any((p) => p is! String || !validPath(p)))
          throw const ScopeRejected();
      }
      s.live();
      // Decode into an independent immutable JSON graph; never retain caller objects.
      return s;
    } on ScopeRejected {
      rethrow;
    } catch (_) {
      throw const ScopeRejected('STAGING_MANIFEST_INVALID');
    }
  }
  static bool validPath(String p) =>
      p.length < 400 &&
      p.split('/').length.isEven &&
      p.split('/').every((s) => RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(s));
  void live() {
    if (!clock().isBefore(expires))
      throw const ScopeRejected('STAGING_CAPABILITY_EXPIRED');
  }

  void validateGate(Map<String, dynamic>? doc) {
    live();
    final f = doc == null ? null : decodeFirestoreFields(doc['fields'] as Map);
    if (doc?['name'] != gate ||
        f?['enabled'] != true ||
        f?['runId'] != runId ||
        f?['adminUid'] != adminUid ||
        (f?['expiresAt'] as DateTime?) != expires)
      throw const ScopeRejected('STAGING_CAPABILITY_REVOKED');
  }

  Future<void> checkGate(http.Client reader) async {
    final r = await reader
        .get(Uri.https('firestore.googleapis.com', '/v1/$gate'))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200)
      throw const ScopeRejected('STAGING_CAPABILITY_REVOKED');
    try {
      validateGate(jsonDecode(r.body) as Map<String, dynamic>);
    } on ScopeRejected {
      rethrow;
    } catch (_) {
      throw const ScopeRejected('STAGING_CAPABILITY_REVOKED');
    }
  }

  Map<String, dynamic> slotFor(
    Map<String, dynamic> input,
    String uid,
    String? capability,
  ) {
    live();
    if (uid != adminUid || capability != runId) throw const ScopeRejected();
    final found = slots.where(
      (s) => s['id'] == input['clientRequestId'] && s['type'] == input['type'],
    );
    if (found.length != 1)
      throw const ScopeRejected('STAGING_OPERATION_NOT_APPROVED');
    final slot = found.single;
    for (final e in (slot['target'] as Map).entries) {
      if (input[e.key] != e.value)
        throw const ScopeRejected('STAGING_TARGET_NOT_APPROVED');
    }
    for (final key in ['qty', 'receivedQty']) {
      if (input.containsKey(key) &&
          (input[key] is! int || input[key] <= 0 || input[key] > 20))
        throw const ScopeRejected('STAGING_QUANTITY_LIMIT');
    }
    return slot;
  }

  Future<T> run<T>(Map<String, dynamic> slot, Future<T> Function() action) {
    if (!slots.any((s) => identical(s, slot))) {
      throw const ScopeRejected('STAGING_SLOT_NOT_TRUSTED');
    }
    return runZoned(action, zoneValues: {_zoneKey: _ScopeContext(this, slot)});
  }

  _ScopeContext _context() {
    final c = Zone.current[_zoneKey];
    if (c is! _ScopeContext || !identical(c.scope, this))
      throw const ScopeRejected('STAGING_WRITE_CONTEXT_REQUIRED');
    live();
    return c;
  }

  Map<String, Object?> capability() => {
    'projectId': 'hucares-staging',
    'databaseId': '(default)',
    'runId': runId,
    'adminUid': adminUid,
    'expiresAt': expires.toIso8601String(),
    'modules': ['sos', 'health', 'supply', 'mesh', 'notice'],
    'slots': [
      for (final s in slots)
        {'id': s['id'], 'type': s['type'], 'target': s['target']},
    ],
    'noticeIds': noticeIds,
    'noticePublicKey': manifest['noticePublicKey'],
  };
  void validateCommit(Map<String, dynamic> body) {
    final c = _context();
    if (body.keys.any((k) => !{'transaction', 'writes'}.contains(k)) ||
        !c.transactions.contains(body['transaction']))
      throw const ScopeRejected('STAGING_TRANSACTION_REQUIRED');
    final writes = body['writes'];
    final expected = {
      for (final w in c.slot['writes'] as List) w['path'] as String: w as Map,
    };
    if (writes is! List || writes.length != expected.length)
      throw const ScopeRejected('STAGING_BATCH_SCOPE_REJECTED');
    final seen = <String>{};
    for (final raw in writes) {
      if (raw is! Map ||
          raw.keys.any(
            (k) => !{
              'update',
              'updateMask',
              'updateTransforms',
              'currentDocument',
            }.contains(k),
          ))
        throw const ScopeRejected('STAGING_WRITE_KIND_REJECTED');
      final update = raw['update'];
      if (update is! Map ||
          update.keys.any((k) => !{'name', 'fields'}.contains(k)) ||
          update['name'] is! String ||
          !(update['name'] as String).startsWith('$root/'))
        throw const ScopeRejected('STAGING_RESOURCE_REJECTED');
      final path = (update['name'] as String).substring(root.length + 1);
      final spec = expected[path];
      if (spec == null || !seen.add(path))
        throw const ScopeRejected('STAGING_DOCUMENT_NOT_APPROVED');
      final fields = update['fields'];
      if (fields is! Map) throw const ScopeRejected('STAGING_FIELDS_REJECTED');
      final permitted = (spec['fields'] as List).cast<String>().toSet();
      final used = <String>{};
      void flatten(Map values, String prefix) {
        for (final e in values.entries) {
          final name = '$prefix${e.key}';
          if (path.startsWith('sos_events/') &&
              path.split('/').length == 2 &&
              e.value is Map &&
              e.value['mapValue'] is Map) {
            flatten(e.value['mapValue']['fields'] as Map, '$name.');
          } else {
            used.add(name);
          }
        }
      }

      flatten(fields, '');
      final transforms = raw['updateTransforms'] ?? [];
      if (transforms is! List) throw const ScopeRejected();
      for (final t in transforms) {
        if (t is! Map ||
            t.length != 2 ||
            t['setToServerValue'] != 'REQUEST_TIME' ||
            t['fieldPath'] is! String)
          throw const ScopeRejected('STAGING_TRANSFORM_REJECTED');
        used.add(t['fieldPath'] as String);
      }
      if (used.isEmpty || !permitted.containsAll(used))
        throw const ScopeRejected('STAGING_FIELDS_REJECTED');
      final pc = raw['currentDocument'];
      if (pc is! Map ||
          pc.length != 1 ||
          !(pc['exists'] == false ||
              pc['updateTime'] is String &&
                  DateTime.tryParse(pc['updateTime']) != null) ||
          spec['mode'] == 'create' && pc['exists'] != false ||
          spec['mode'] == 'update' && !pc.containsKey('updateTime'))
        throw const ScopeRejected('STAGING_PRECONDITION_REJECTED');
      if (pc.containsKey('updateTime')) {
        final mask = raw['updateMask'];
        if (mask is! Map ||
            mask.length != 1 ||
            mask['fieldPaths'] is! List ||
            !(mask['fieldPaths'] as List).every(permitted.contains) ||
            !(mask['fieldPaths'] as List).toSet().containsAll(
              used.difference(transforms.map((t) => t['fieldPath']).toSet()),
            ))
          throw const ScopeRejected('STAGING_MASK_REJECTED');
      } else if (raw.containsKey('updateMask')) {
        throw const ScopeRejected('STAGING_MASK_REJECTED');
      }
      final actor =
          fields['actorFirebaseUid'] ??
          fields['receivedByAdminUid'] ??
          fields['startedByAdminUid'];
      if (actor != null && (actor is! Map || actor['stringValue'] != adminUid))
        throw const ScopeRejected('STAGING_ACTOR_REJECTED');
    }
  }
}

class _ScopeContext {
  final ControlledStaging scope;
  final Map<String, dynamic> slot;
  final Set<String> transactions = {};
  _ScopeContext(this.scope, this.slot);
}

/// Scope guard wraps the already independently impersonated runtime Writer.
/// The revocation gate is read inside each transaction, closing stale-tag and
/// cached OAuth-token writes after restoration without trusting local state.
class ControlledWriterClient extends http.BaseClient {
  final http.Client inner;
  final ControlledStaging scope;
  ControlledWriterClient(this.inner, this.scope);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final c = scope._context();
    final u = request.url;
    final prefix = '/v1/${ControlledStaging.root}';
    if (u.scheme != 'https' ||
        u.host != 'firestore.googleapis.com' ||
        u.port != 443 ||
        u.hasQuery ||
        u.hasFragment ||
        u.userInfo.isNotEmpty ||
        request.method != 'POST' ||
        request is! http.Request ||
        !u.path.startsWith('$prefix:'))
      throw const ScopeRejected('STAGING_RPC_REJECTED');
    final rpc = u.path.substring(prefix.length);
    if (!{
      ':beginTransaction',
      ':batchGet',
      ':commit',
      ':rollback',
    }.contains(rpc))
      throw const ScopeRejected('STAGING_RPC_REJECTED');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    if (rpc == ':commit') scope.validateCommit(body);
    if (rpc == ':batchGet') {
      final docs = body['documents'];
      final allowed = (c.slot['reads'] as List)
          .map((s) => '${ControlledStaging.root}/$s')
          .toSet();
      if (!c.transactions.contains(body['transaction']) ||
          docs is! List ||
          docs.isEmpty ||
          !docs.every(allowed.contains) ||
          body.keys.any(
            (k) => !{'documents', 'transaction', 'mask'}.contains(k),
          ))
        throw const ScopeRejected('STAGING_READ_SCOPE_REJECTED');
    }
    if (rpc == ':rollback' && !c.transactions.contains(body['transaction']))
      throw const ScopeRejected();
    request.followRedirects = false;
    final response = await inner
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (rpc != ':beginTransaction' || response.statusCode != 200)
      return response;
    final completed = await http.Response.fromStream(response);
    final tx = (jsonDecode(completed.body) as Map)['transaction'];
    if (tx is! String || tx.isEmpty)
      throw const ScopeRejected('STAGING_TRANSACTION_REQUIRED');
    final read = await inner
        .post(
          Uri.https('firestore.googleapis.com', '$prefix:batchGet'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'documents': [scope.gate],
            'transaction': tx,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (read.statusCode != 200)
      throw const ScopeRejected('STAGING_CAPABILITY_REVOKED');
    final rows = jsonDecode(read.body);
    if (rows is! List || rows.length != 1 || rows.single['found'] is! Map)
      throw const ScopeRejected('STAGING_CAPABILITY_REVOKED');
    scope.validateGate(Map<String, dynamic>.from(rows.single['found'] as Map));
    c.transactions.add(tx);
    return http.StreamedResponse(
      Stream.value(completed.bodyBytes),
      completed.statusCode,
      headers: completed.headers,
    );
  }

  @override
  void close() => inner.close();
}
