import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart' as crypto;
import 'staging_acceptance.dart';
import 'staging_v2_scope.dart';
import '../supply_firestore/supply_store.dart';
import '../sos/firestore_sos_event_store.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// Explicit, bounded STEP11.2D acceptance capability. Never used by normal mode.
/// Each dynamic operation ID and signed publication is journalled BEFORE cloud IO.
class StagingUiAcceptance {
  final File file;
  final Map<String, dynamic> manifest;
  final http.Client reader;
  StagingUiAcceptance(this.file, this.manifest, this.reader) {
    validate(manifest);
  }
  static Map<String, dynamic> read(File file, String approvedRun) {
    if (!file.isAbsolute ||
        file.lengthSync() > 262144 ||
        FileSystemEntity.isLinkSync(file.path) ||
        file.resolveSymbolicLinksSync().toLowerCase() !=
            file.absolute.path.toLowerCase())
      throw const StagingFailure('STAGING_UI_MANIFEST_REJECTED');
    final m = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    validate(m);
    if (m['runId'] != approvedRun)
      throw const StagingFailure('STAGING_UI_RUN_NOT_APPROVED');
    return m;
  }

  static void validate(Map<String, dynamic> m) {
    if (m['schemaVersion'] != 2 ||
        m['project'] != 'hucares-staging' ||
        m['database'] != '(default)' ||
        m['approvedBy'] != 'user-step112d' ||
        m['runId'] is! String ||
        !RegExp(r'^stg112d-[0-9]{8}-[a-f0-9]{10}$').hasMatch(m['runId']) ||
        m['uiCases'] is! Map ||
        m['identities']?['adminUid'] != 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1' ||
        m['identities']?['residentUid'] != 'vF4DxoIpCTa1ih7nnRyz7iJyGOr2' ||
        m['documents'] is! List ||
        (m['documents'] as List).length > 200)
      throw const StagingFailure('STAGING_UI_ACCEPTANCE_SCOPE_REJECTED');
    for (final v in (m['uiCases'] as Map).values) {
      if (v is! String || !v.startsWith('${m['runId']}-') || !supplyId(v))
        throw const StagingFailure('STAGING_UI_CASE_REJECTED');
    }
  }

  String get run => manifest['runId'];
  Map get cases => manifest['uiCases'];
  List get documents => manifest['documents'];
  Future<void> persist() async {
    validate(manifest);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
      flush: true,
    );
  }

  Future<void> add(
    String path,
    List<String> fields, {
    List<String> ops = const ['get', 'create'],
    List<String>? updateFields,
  }) async {
    final existing = documents.where((d) => d['path'] == path).toList();
    if (existing.isNotEmpty) return;
    if (documents.length >= 200 ||
        path.contains('*') ||
        path.split('/').any((s) => s.isEmpty || s == '.' || s == '..'))
      throw const StagingFailure('STAGING_UI_LIMIT');
    final url = Uri.https(
      'firestore.googleapis.com',
      '/v1/$stagingV2Database/documents/$path',
    );
    final old = await reader.get(url);
    if (old.statusCode != 404)
      throw StagingFailure(
        old.statusCode == 200
            ? 'STAGING_UI_TARGET_EXISTS'
            : 'STAGING_UI_TARGET_CHECK_FAILED',
      );
    documents.add({
      'path': path,
      'operations': ops,
      'allowedFields': fields,
      if (updateFields != null) 'allowedUpdateFields': updateFields,
      'identity': 'explicit_step112d',
      'initial': 'absent_checked_before_registration',
    });
  }

  void actor(String uid) {
    if (uid != manifest['identities']['adminUid'])
      throw const StagingFailure('STAGING_UI_ADMIN_REQUIRED');
  }

  Future<void> _registrationTail = Future<void>.value();
  Future<void> atomicRegistration(Future<void> Function() action) {
    final done = Completer<void>();
    final previous = _registrationTail;
    _registrationTail = done.future;
    return (() async {
      await previous;
      try {
        await _atomicRegistration(action);
      } finally {
        done.complete();
      }
    })();
  }

  Future<void> _atomicRegistration(Future<void> Function() action) async {
    final before = jsonEncode(manifest);
    try {
      await action();
    } catch (_) {
      manifest
        ..clear()
        ..addAll(Map<String, dynamic>.from(jsonDecode(before)));
      rethrow;
    }
  }

  Future<void> registerBusiness(String uid, Map<String, dynamic> b) =>
      atomicRegistration(() => _registerBusiness(uid, b));
  Future<void> registerNotice(String uid, List plans) =>
      atomicRegistration(() => _registerNotice(uid, plans));
  Future<void> _registerBusiness(String uid, Map<String, dynamic> b) async {
    actor(uid);
    final type = b['type'];
    const allowed = {
      'startSosEventProcessing',
      'completeSosEventProcessing',
      'startHealthReportProcessing',
      'completeHealthReportProcessing',
      'startSupplyRequestProcessing',
      'completeSupplyRequestProcessing',
      'issueInventory',
      'confirmSupplyPledgeReceipt',
    };
    if (!allowed.contains(type))
      throw const StagingFailure('STAGING_UI_OPERATION_NOT_APPROVED');
    final op = b['clientRequestId'];
    if (op is! String || !RegExp(r'^[a-zA-Z0-9_-]{8,100}$').hasMatch(op))
      throw const StagingFailure('STAGING_UI_OPERATION_ID_REJECTED');
    final operations =
        manifest.putIfAbsent('registeredOperations', () => <String, dynamic>{})
            as Map;
    Object? canonical(Object? v) => v is Map
        ? {
            for (final k in v.keys.map((k) => k.toString()).toList()..sort())
              k: canonical(v[k]),
          }
        : v is List
        ? v.map(canonical).toList()
        : v;
    final fingerprint = crypto.sha256
        .convert(utf8.encode(jsonEncode(canonical(b))))
        .toString();
    if (operations.containsKey(op)) {
      if (operations[op] != fingerprint)
        throw const StagingFailure('STAGING_UI_OPERATION_ID_REUSED');
      return;
    }
    if (operations.length >= 24)
      throw const StagingFailure('STAGING_UI_OPERATION_LIMIT');
    if (type.toString().contains('SosEvent')) {
      if (![cases['sosId'], cases['conflictSosId']].contains(b['sosEventId']))
        throw const StagingFailure('STAGING_UI_CASE_REJECTED');
      await add(
        'sos_events/${b['sosEventId']}/actions/$op',
        FirestoreSosEventStore.actionFields,
      );
    } else if (type.toString().contains('HealthReport')) {
      if (b['uid'] != cases['healthUid'])
        throw const StagingFailure('STAGING_UI_CASE_REJECTED');
      await add(
        'health_report_operations/$op',
        supplyFields['health_report_operations']!,
      );
    } else {
      if ((b['requestId'] != null && b['requestId'] != cases['requestId']) ||
          (b['pledgeId'] != null && b['pledgeId'] != cases['pledgeId']) ||
          (b['itemId'] != null && b['itemId'] != cases['itemId']))
        throw const StagingFailure('STAGING_UI_CASE_REJECTED');
      if (type == 'issueInventory' &&
          (b['requestId'] != cases['requestId'] ||
              b['qty'] is! int ||
              (b['qty'] as int) < 1 ||
              (b['qty'] as int) > 3))
        throw const StagingFailure('STAGING_UI_QUANTITY_REJECTED');
      if (type == 'confirmSupplyPledgeReceipt' &&
          (b['pledgeId'] != cases['pledgeId'] || b['receivedQty'] != 4))
        throw const StagingFailure('STAGING_UI_QUANTITY_REJECTED');
      await add('supply_operations/$op', supplyFields['supply_operations']!);
    }
    operations[op] = fingerprint;
    await persist();
  }

  Future<void> _registerNotice(String uid, List plans) async {
    actor(uid);
    if (plans.isEmpty || plans.length > 2)
      throw const StagingFailure('STAGING_UI_NOTICE_LIMIT');
    final registry =
        manifest.putIfAbsent('registeredNotices', () => <String, dynamic>{})
            as Map;
    if (registry.length +
            plans.where((n) => !registry.containsKey(n['id'])).length >
        16)
      throw const StagingFailure('STAGING_UI_NOTICE_LIMIT');
    for (final raw in plans) {
      if (raw is! Map ||
          raw.keys.any(
            (k) => !{'id', 'wireBase64', 'recordFields'}.contains(k),
          ))
        throw const StagingFailure('STAGING_UI_NOTICE_PLAN_REJECTED');
      final id = raw['id'];
      if (id is! String || !RegExp(r'^[a-f0-9]{16}$').hasMatch(id))
        throw const StagingFailure('STAGING_UI_NOTICE_PLAN_REJECTED');
      final bytes = base64Decode(raw['wireBase64']);
      final pub = manifest['noticeTestPublicKeys']['1'] as String;
      if (bytes.length < 100 ||
          bytes.length > 661 ||
          bytes[2] != 1 ||
          bytes
                  .sublist(4, 12)
                  .map((b) => b.toRadixString(16).padLeft(2, '0'))
                  .join() !=
              id ||
          {
            // Neither current nor retired production keys may sign staging tests.
            'daf8fb8beae09327662cb4ad1c3505f3c45fba6af9c13d7c61e79827f9b312a4',
            'dada83f076380720009b348a533b2e42ffe0cd91d2418719acb2e4a757e8c579',
          }.contains(pub) ||
          !await DartEd25519().verify(
            [
              ...utf8.encode('CARES-ADMIN-NOTICE-v1'),
              ...bytes.sublist(0, bytes.length - 64),
            ],
            signature: Signature(
              bytes.sublist(bytes.length - 64),
              publicKey: SimplePublicKey([
                for (var i = 0; i < pub.length; i += 2)
                  int.parse(pub.substring(i, i + 2), radix: 16),
              ], type: KeyPairType.ed25519),
            ),
          ))
        throw const StagingFailure('STAGING_UI_NOTICE_SIGNATURE_REJECTED');
      final f = raw['recordFields'] as Map;
      if (f['createdBy']?['stringValue'] != uid)
        throw const StagingFailure('STAGING_UI_NOTICE_ACTOR_REJECTED');
      final content = f['content']?['stringValue'] as String?,
          replaces = f['replaces']?['stringValue'];
      if (content == null ||
          (content.isNotEmpty && !content.contains('STEP112D')) ||
          (content.isEmpty && replaces == null) ||
          (replaces != null && !registry.containsKey(replaces)))
        throw const StagingFailure('STAGING_UI_NOTICE_CASE_REJECTED');
      final encoded = jsonEncode(raw);
      if (registry.containsKey(id)) {
        if (registry[id] != encoded)
          throw const StagingFailure('STAGING_UI_NOTICE_ID_REUSED');
        continue;
      }
      final allowed = [
        'kind',
        'level',
        'content',
        'issuedAt',
        'expiresAt',
        'replaces',
        'batchId',
        'createdBy',
        'createdAt',
        'recipientUids',
        'recipientHandles',
        'recipientCount',
        'recipientDevices',
      ];
      if (f.keys.any((k) => !allowed.contains(k)))
        throw const StagingFailure('STAGING_UI_NOTICE_FIELDS_REJECTED');
      for (final device
          in f['recipientDevices']?['arrayValue']?['values'] ?? []) {
        final d = device['mapValue']['fields'];
        if (d['uid']?['stringValue'] != manifest['identities']['residentUid'])
          throw const StagingFailure('STAGING_UI_NOTICE_DEVICE_REJECTED');
        final key = d['noticePublicKey']?['bytesValue'];
        if (!(manifest['approvedDevicePublicKeys'] as List).contains(key))
          throw const StagingFailure('STAGING_UI_NOTICE_DEVICE_REJECTED');
      }
      await add('admin_notices/$id', [
        'wire',
        'expiresAt',
        'createdBy',
        'createdAt',
      ]);
      await add('admin_notice_records/$id', allowed);
      if (replaces != null) {
        await add('admin_notice_records/$replaces/replacements/current', [
          'schemaVersion',
          'replacementIds',
          'batchId',
          'createdBy',
          'createdAt',
        ]);
      }
      await add(
        'admin_notices/$id/receipts/${manifest['identities']['residentUid']}',
        ['deliveredAt', 'readAt', 'via'],
        ops: const ['get', 'create', 'update'],
      );
      registry[id] = encoded;
    }
    await persist();
  }

  void approveNoticeCommit(String uid, Map<String, dynamic> b) {
    actor(uid);
    final request = http.Request(
      'POST',
      Uri.https(
        'firestore.googleapis.com',
        '/v1/$stagingV2Database/documents:commit',
      ),
    )..body = jsonEncode(b);
    final validation = StagingV2Transport(
      _NoNetwork(),
      manifest,
      userIdentity: true,
    );
    try {
      validation.validate(request);
    } finally {
      validation.close();
    }
    final registry = manifest['registeredNotices'] as Map? ?? {};
    for (final w in b['writes'] as List) {
      final path = (w['update']['name'] as String).split('/documents/').last;
      final parts = path.split('/');
      final fields = w['update']['fields'] as Map;
      if (parts.length == 2 && registry.containsKey(parts[1])) {
        final planned = jsonDecode(registry[parts[1]]);
        if (parts[0] == 'admin_notices') {
          if (fields['wire']?['bytesValue'] != planned['wireBase64'])
            throw const StagingFailure('STAGING_UI_SIGNED_BYTES_CHANGED');
        } else if (parts[0] == 'admin_notice_records') {
          Object? canonical(Object? v) => v is Map
              ? {
                  for (final k
                      in v.keys.map((k) => k.toString()).toList()..sort())
                    k: canonical(v[k]),
                }
              : v is List
              ? v.map(canonical).toList()
              : v;
          if (jsonEncode(canonical(fields)) !=
              jsonEncode(canonical(planned['recordFields'])))
            throw const StagingFailure('STAGING_UI_RECORD_CHANGED');
        } else {
          throw const StagingFailure('STAGING_UI_NOTICE_COMMIT_REJECTED');
        }
      } else if (parts.length == 4 &&
          parts[0] == 'admin_notice_records' &&
          parts[2] == 'replacements' &&
          parts[3] == 'current') {
        final ids = fields['replacementIds']?['arrayValue']?['values'];
        if (ids is! List || ids.isEmpty || ids.length > 2)
          throw const StagingFailure('STAGING_UI_GUARD_REJECTED');
        for (final v in ids) {
          final id = v['stringValue'];
          if (!registry.containsKey(id) ||
              jsonDecode(
                    registry[id],
                  )['recordFields']['replaces']?['stringValue'] !=
                  parts[1])
            throw const StagingFailure('STAGING_UI_GUARD_REJECTED');
        }
      } else {
        throw const StagingFailure('STAGING_UI_NOTICE_COMMIT_REJECTED');
      }
    }
  }
}

class _NoNetwork extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) =>
      throw StateError('No network capability');
}
