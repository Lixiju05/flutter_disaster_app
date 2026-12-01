import '../../../core/production_notice_capability.dart';
import '../../../core/hosted_capability.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../../../core/api_config.dart';
import '../../../core/hosted_admin_config.dart';
import '../admin_api_client.dart';
import '../reverse_geocoding_client.dart' show AdminApiSession;
import 'notice_wire.dart';

Object? noticeDecode(Map v) {
  if (v.containsKey('bytesValue'))
    return Uint8List.fromList(base64Decode(v['bytesValue']));
  if (v.containsKey('timestampValue'))
    return DateTime.tryParse(v['timestampValue']);
  if (v.containsKey('integerValue'))
    return int.tryParse('${v['integerValue']}');
  if (v.containsKey('nullValue')) return null;
  if (v.containsKey('arrayValue'))
    return [for (final x in v['arrayValue']['values'] ?? []) noticeDecode(x)];
  if (v.containsKey('mapValue'))
    return noticeFields(v['mapValue']['fields'] ?? {});
  return v.values.firstOrNull;
}

Map<String, dynamic> noticeFields(Map f) =>
    f.map((k, v) => MapEntry('$k', noticeDecode(v)));
Map<String, dynamic> noticeValue(Object? v) {
  if (v == null) return {'nullValue': null};
  if (v is Uint8List) return {'bytesValue': base64Encode(v)};
  if (v is DateTime) return {'timestampValue': v.toUtc().toIso8601String()};
  if (v is int) return {'integerValue': '$v'};
  if (v is String) return {'stringValue': v};
  if (v is List)
    return {
      'arrayValue': {'values': v.map(noticeValue).toList()}
    };
  if (v is Map)
    return {
      'mapValue': {'fields': v.map((k, v) => MapEntry('$k', noticeValue(v)))}
    };
  throw const NoticeError('NOTICE_VALUE_INVALID');
}

// Firestore maps have no ordering contract; arrays and every actual value do.
// Canonicalize the encoded public fields without weakening collision checks.
bool _sameNoticeValue(Object? a, Object? b) {
  Object? ordered(Object? value) {
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: ordered(value[key])};
    }
    if (value is List) return value.map(ordered).toList();
    return value;
  }

  return jsonEncode(ordered(noticeValue(a))) ==
      jsonEncode(ordered(noticeValue(b)));
}

class NoticeRepository {
  final http.Client client;
  final bool live;
  final Future<Map<String, dynamic>> Function()? productionCapabilityProvider;
  final Future<void> Function()? verifyAdmin;
  final String Function()? tokenProvider;
  final String Function()? uidProvider;
  NoticeRepository(
      {http.Client? client,
      bool? live,
      this.productionCapabilityProvider,
      this.verifyAdmin,
      this.tokenProvider,
      this.uidProvider})
      : client = client ?? http.Client(),
        live = live ?? ApiConfig.liveReadonly;
  String get database => HostedAdminConfig.enabled
      ? 'projects/${HostedAdminConfig.project}/databases/${HostedAdminConfig.database}'
      : 'projects/${ApiConfig.staging ? 'hucares-staging' : live ? 'bitchat-android-disaster-app' : 'demo-hucares-sos'}/databases/${ApiConfig.staging || live ? '(default)' : 'puli-demo'}';
  String get base => (HostedAdminConfig.enabled || ApiConfig.staging || live)
      ? 'https://firestore.googleapis.com/v1/$database/documents'
      : 'http://127.0.0.1:9099/v1/$database/documents';
  Map<int, String> get publicKeys => ApiConfig.staging
      ? {1: ApiConfig.stagingNoticePublicKey}
      : (live ||
              HostedAdminConfig.enabled &&
                  HostedAdminConfig.mode.startsWith('production-'))
          ? noticePublicKeys
          : {
              1: '10f835a2f82b877a2c1c705ef3c71d3640a40b4e39f6ca4197c17eaefb05a176'
            };
  String get uid => uidProvider?.call() ?? AdminSession.instance.uid ?? '';
  // Replacement metadata for guarded environments; V1 wire remains unchanged.
  bool get guardedReplacements =>
      ApiConfig.staging ||
      ProductionNoticeCapability.profile ||
      HostedAdminConfig.enabled &&
          HostedAdminConfig.mode == 'production-readwrite';
  String replacementPath(String id) =>
      '/admin_notice_records/$id/replacements/current';
  Future<void> authorize() async {
    if (ProductionNoticeCapability.profile) {
      try {
        await refreshProductionNoticeCapability(requireEnabled: false);
      } catch (_) {
        ProductionNoticeCapability.clear();
      }
    }
    if (verifyAdmin != null) {
      await verifyAdmin!();
    } else {
      await AdminApiClient.shared
          .post({'type': 'getFirebaseUsers', 'limit': 1});
    }
    if (uid.isEmpty || uid.contains('/'))
      throw const NoticeError('NOTICE_ADMIN_REQUIRED');
    await request('GET',
        '/admins/$uid'); // Security Rules admin role, distinct from admin_roles.
  }

  Future<void> refreshProductionNoticeCapability(
      {bool requireEnabled = true}) async {
    try {
      final cap = productionCapabilityProvider != null
          ? await productionCapabilityProvider!()
          : Map<String, dynamic>.from((await AdminApiClient.shared
              .post({'type': 'getProductionNoticeCapability'}))['data'] as Map);
      ProductionNoticeCapability.install(cap, uid);
      if (requireEnabled && !ProductionNoticeCapability.active)
        throw const NoticeError('NOTICE_PRODUCTION_GATE_DISABLED');
    } catch (_) {
      ProductionNoticeCapability.clear();
      rethrow;
    }
  }

  Future<dynamic> request(String method, String suffix,
      {Map? body, bool missing = false}) async {
    // Cloud acceptance is separate from normal UI. Staging UI stays read-only;
    // deploying Rules never grants a client write capability or SA fallback.
    if (HostedAdminConfig.enabled) {
      HostedAdminConfig.validate(ApiConfig.baseUrl);
      if (ProductionNoticeCapability.profile &&
          method == 'POST' &&
          suffix == ':commit') {
        await refreshProductionNoticeCapability();
        // Continue below with the Firebase user token. No backend/SA commit.
      } else if (method == 'POST' &&
          suffix == ':commit' &&
          HostedCapability.module('notice') &&
          !live) {
        final result = await AdminApiClient.shared
            .post({'type': 'commitHostedNotice', 'commit': body});
        return result['data'];
      }
      if (method != 'GET' &&
          !(method == 'POST' && suffix.endsWith(':runQuery')) &&
          !(ProductionNoticeCapability.active &&
              method == 'POST' &&
              suffix == ':commit'))
        throw const NoticeError('NOTICE_DEPLOYMENT_WRITES_DISABLED');
    }
    if (!HostedAdminConfig.enabled &&
        ApiConfig.staging &&
        (live ||
            ApiConfig.baseUrl != 'http://127.0.0.1:8088' ||
            (method != 'GET' &&
                !(method == 'POST' && suffix.endsWith(':runQuery')) &&
                !ApiConfig.stagingNoticeAcceptance))) {
      throw const NoticeError('NOTICE_STAGING_WRITES_DISABLED');
    }
    final token = tokenProvider?.call() ?? AdminApiSession.token;
    if (token == null) throw const NoticeError('NOTICE_LOGIN_REQUIRED');
    if (live &&
        !ProductionNoticeCapability.active &&
        method != 'GET' &&
        !(method == 'POST' && suffix.endsWith(':runQuery')))
      throw const NoticeError('NOTICE_LIVE_WRITES_DISABLED');
    if (ApiConfig.stagingNoticeAcceptance &&
        method == 'POST' &&
        suffix == ':commit') {
      await AdminApiClient.shared
          .post({'type': 'approveStagingNoticeCommit', 'commit': body});
    }
    final r = await client
        .send(http.Request(method, Uri.parse('$base$suffix'))
          ..followRedirects = false
          ..headers.addAll({
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json'
          })
          ..body = body == null ? '' : jsonEncode(body))
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
    if (missing && r.statusCode == 404) return null;
    if (r.statusCode >= 400) {
      try {
        final status = jsonDecode(utf8.decode(r.bodyBytes))['error']['status'];
        if (status == 'ABORTED')
          throw const NoticeError('NOTICE_RETRY_REQUIRED');
        if (status == 'ALREADY_EXISTS') {
          throw const NoticeError('NOTICE_CREATE_CONFLICT');
        }
      } on NoticeError {
        rethrow;
      } catch (_) {}
    }
    if (r.statusCode == 403 &&
        ProductionNoticeCapability.profile &&
        method == 'POST' &&
        suffix == ':commit') {
      ProductionNoticeCapability.clear();
    }
    if (r.statusCode == 401 && verifyAdmin == null) {
      await AdminSession.instance.logout(notice: '登入憑證已失效，請重新登入。');
    }
    if (r.statusCode < 200 || r.statusCode >= 300)
      throw NoticeError(r.statusCode == 403
          ? 'NOTICE_RULES_DENIED'
          : r.statusCode == 401
              ? 'NOTICE_LOGIN_EXPIRED'
              : 'NOTICE_REQUEST_FAILED_${r.statusCode}');
    try {
      return jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      throw const NoticeError('NOTICE_RESPONSE_INVALID');
    }
  }

  Future<List<Map<String, dynamic>>> query(
      String parent, Map<String, dynamic> q,
      {String? transaction}) async {
    final r = await request('POST', '$parent:runQuery', body: {
      'structuredQuery': q,
      if (transaction != null) 'transaction': transaction
    });
    return [
      for (final row in r as List)
        if (row['document'] != null)
          {
            ...noticeFields(row['document']['fields'] ?? {}),
            'path':
                (row['document']['name'] as String).split('/documents/').last,
            'id': (row['document']['name'] as String).split('/').last
          }
    ];
  }

  Map<String, dynamic> eq(String c, String f, String value) => {
        'from': [
          {'collectionId': c}
        ],
        'where': {
          'fieldFilter': {
            'field': {'fieldPath': f},
            'op': 'EQUAL',
            'value': {'stringValue': value}
          }
        },
        'limit': 201
      };
  Future<List<Map<String, dynamic>>> history() async {
    await authorize();
    final rows = await query('', {
      'from': [
        {'collectionId': 'admin_notice_records'}
      ],
      'orderBy': [
        {
          'field': {'fieldPath': 'issuedAt'},
          'direction': 'DESCENDING'
        },
        {
          'field': {'fieldPath': '__name__'},
          'direction': 'DESCENDING'
        }
      ],
      'limit': 100
    });
    for (final row in rows) {
      final found = await query('',
          {...eq('admin_notice_records', 'replaces', row['id']), 'limit': 1});
      row['replacement'] = found.isEmpty
          ? null
          : {
              'id': found.first['id'],
              'withdrawal': found.first['content'] == ''
            };
    }
    return rows;
  }

  Future<List<Map<String, dynamic>>> batchRecords(String batchId) async {
    await authorize();
    if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(batchId))
      throw const NoticeError('NOTICE_ID_INVALID');
    final rows =
        await query('', eq('admin_notice_records', 'batchId', batchId));
    if (rows.length > 100) throw const NoticeError('NOTICE_BATCH_LIMIT');
    return rows;
  }

  Future<List<Map<String, dynamic>>> receipts(String id) async {
    await authorize();
    if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(id))
      throw const NoticeError('NOTICE_ID_INVALID');
    return query('/admin_notices/$id', {
      'from': [
        {'collectionId': 'receipts'}
      ],
      'limit': 100
    });
  }

  Future<({List<Map<String, dynamic>> devices, List<String> warnings})> resolve(
      List<String> uids, List<String> handles) async {
    await authorize();
    final result = <Map<String, dynamic>>[],
        warnings = <String>[],
        keys = <String>{};
    if (uids.length + handles.length > 100)
      throw const NoticeError('NOTICE_AUDIENCE_LIMIT');
    for (final (byUid, value) in [
      ...uids.toSet().map((s) => (true, s)),
      ...handles.toSet().map((s) => (false, s))
    ]) {
      if (value.isEmpty ||
          value.contains('/') ||
          RegExp(r'[\x00-\x1f]').hasMatch(value))
        throw const NoticeError('NOTICE_RECIPIENT_INVALID');
      final q = byUid
          ? {
              'from': [
                {'collectionId': 'installations'}
              ],
              'limit': 201
            }
          : {
              'from': [
                {'collectionId': 'installations', 'allDescendants': true}
              ],
              'where': {
                'fieldFilter': {
                  'field': {'fieldPath': 'reporterHandle'},
                  'op': 'EQUAL',
                  'value': {'stringValue': value}
                }
              },
              'limit': 201
            };
      var rows = await query(
          byUid ? '/reporter_handles/${Uri.encodeComponent(value)}' : '', q);
      if (rows.length > 200) throw const NoticeError('NOTICE_RESOLUTION_LIMIT');
      rows = rows
          .where((r) => RegExp(r'^reporter_handles/[^/]+/installations/[^/]+$')
              .hasMatch(r['path']))
          .toList();
      if (!byUid && rows.isNotEmpty) {
        rows.sort((a, b) => (b['registeredAt'] is DateTime
                ? (b['registeredAt'] as DateTime).millisecondsSinceEpoch
                : 0)
            .compareTo(a['registeredAt'] is DateTime
                ? (a['registeredAt'] as DateTime).millisecondsSinceEpoch
                : 0));
        if (rows
                .map((r) => (r['path'] as String).split('/')[1])
                .toSet()
                .length >
            1) warnings.add('Handle有多個帳號宣稱，僅用最新登記；可能冒領');
        rows = [rows.first];
      }
      final valid = rows
          .where((r) =>
              r['noticePublicKey'] is Uint8List &&
              (r['noticePublicKey'] as Uint8List).length == 32)
          .toList();
      if (valid.isEmpty)
        throw const NoticeError('NOTICE_RECIPIENT_HAS_NO_DEVICE');
      for (final r in valid) {
        if (!keys.add(base64Encode(r['noticePublicKey']))) continue;
        final path = (r['path'] as String).split('/');
        result.add({
          'uid': path[1],
          'reporterHandle': path[3],
          'noticePublicKey': r['noticePublicKey']
        });
        if (r['registeredAt'] is! DateTime ||
            DateTime.now().difference(r['registeredAt']).inDays > 30)
          warnings.add('裝置登記未知或超過30天，可能已無法解密');
      }
    }
    if (result.length > 500) throw const NoticeError('NOTICE_BATCH_LIMIT');
    return (devices: result, warnings: warnings);
  }

  Map<String, dynamic> create(
          String collection, String id, Map<String, dynamic> fields) =>
      {
        'update': {
          'name': '$database/documents/$collection/$id',
          'fields': fields.map((k, v) => MapEntry(k, noticeValue(v)))
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'}
        ]
      };
  Future<void> publish(List<Map<String, dynamic>> notices,
      {List<String> replaced = const []}) async {
    if (ApiConfig.stagingNoticeAcceptance) {
      await AdminApiClient.shared.post({
        'type': 'registerStagingNoticePlan',
        'plans': [
          for (final n in notices)
            {
              'id': n['id'],
              'wireBase64': base64Encode(n['wire']),
              'recordFields': (n['record'] as Map)
                  .map((k, v) => MapEntry(k, noticeValue(v)))
            }
        ]
      });
    }
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        return await _publishOnce(notices, replaced: replaced);
      } on NoticeError catch (e) {
        if (e.code != 'NOTICE_RETRY_REQUIRED' || attempt == 4) rethrow;
        await Future<void>.delayed(
            Duration(milliseconds: 40 + attempt * 80 + noticeRandom(1).first));
      }
    }
  }

  Future<void> _publishOnce(List<Map<String, dynamic>> notices,
      {List<String> replaced = const []}) async {
    if (ProductionNoticeCapability.profile) {
      await refreshProductionNoticeCapability();
    } else if (live) {
      throw const NoticeError('NOTICE_LIVE_WRITES_DISABLED');
    }
    await authorize();
    if (notices.isEmpty || notices.length > 100)
      throw const NoticeError('NOTICE_BATCH_LIMIT');
    if (guardedReplacements &&
        (notices.length > 2 ||
            4 * notices.length + 3 * replaced.toSet().length + 1 > 20)) {
      throw const NoticeError('NOTICE_ATOMIC_RULES_LIMIT');
    }
    if (notices.map((n) => n['id']).toSet().length != notices.length) {
      throw const NoticeError('NOTICE_ID_COLLISION');
    }
    for (final n in notices) {
      final wire = List<int>.from(n['wire']);
      if (wire.length > 1024 ||
          wire.length < 100 ||
          wire[2] != 1 ||
          !await verifyNotice(wire, noticeHex(publicKeys[1]!)))
        throw const NoticeError('NOTICE_SIGNATURE_INVALID');
      final record = n['record'] as Map;
      int time(int offset) =>
          wire.sublist(offset, offset + 8).fold(0, (a, b) => a * 256 + b);
      final kind = wire[1] == 1
          ? 'broadcast'
          : wire[1] == 2
              ? 'targeted'
              : '';
      final level = {1: 'info', 2: 'important', 3: 'urgent'}[wire[3]];
      if (wire[0] != 1 ||
          noticeId(wire.sublist(4, 12)) != n['id'] ||
          record['kind'] != kind ||
          record['level'] != level ||
          record['issuedAt'] is! DateTime ||
          record['expiresAt'] is! DateTime ||
          (record['issuedAt'] as DateTime).millisecondsSinceEpoch != time(12) ||
          (record['expiresAt'] as DateTime).millisecondsSinceEpoch !=
              time(20) ||
          noticeId(wire.sublist(28, 36)) !=
              (record['replaces'] ?? '0000000000000000') ||
          (kind == 'broadcast' &&
              utf8.decode(wire.sublist(36, wire.length - 64)) !=
                  record['content']) ||
          (kind == 'targeted' &&
              (record['recipientCount'] != wire[68] ||
                  record['recipientDevices'] is! List ||
                  (record['recipientDevices'] as List).length != wire[68]))) {
        throw const NoticeError('NOTICE_PUBLICATION_INVALID');
      }
    }
    var existing = 0;
    for (final n in notices) {
      final old =
          await request('GET', '/admin_notices/${n['id']}', missing: true);
      if (old != null) {
        final f = noticeFields(old['fields']);
        if (base64Encode(f['wire']) !=
                base64Encode(List<int>.from(n['wire'])) ||
            f['createdBy'] != uid)
          throw const NoticeError('NOTICE_ID_COLLISION');
        final saved = await request('GET', '/admin_notice_records/${n['id']}',
            missing: true);
        if (saved == null)
          throw const NoticeError('NOTICE_PARTIAL_BATCH_REJECTED');
        final record = noticeFields(saved['fields']);
        for (final field in (n['record'] as Map).entries) {
          if (!_sameNoticeValue(record[field.key], field.value))
            throw const NoticeError('NOTICE_ID_COLLISION');
        }
        existing++;
      }
    }
    if (existing == notices.length) {
      if (guardedReplacements) {
        for (final original in replaced.toSet()) {
          final guard =
              await request('GET', replacementPath(original), missing: true);
          final fields = guard == null ? null : noticeFields(guard['fields']);
          final ids = notices
              .where((n) => n['record']['replaces'] == original)
              .map((n) => n['id'])
              .toSet();
          if (fields == null ||
              fields['createdBy'] != uid ||
              (fields['replacementIds'] as List)
                  .toSet()
                  .difference(ids)
                  .isNotEmpty ||
              ids
                  .difference((fields['replacementIds'] as List).toSet())
                  .isNotEmpty) {
            throw const NoticeError('NOTICE_PARTIAL_BATCH_REJECTED');
          }
        }
      }
      return;
    }
    if (existing != 0) throw const NoticeError('NOTICE_PARTIAL_BATCH_REJECTED');
    String? tx;
    try {
      final requiredReplacements = notices
          .map((n) => (n['record'] as Map)['replaces'])
          .whereType<String>()
          .toSet();
      if (requiredReplacements.length != replaced.toSet().length ||
          !requiredReplacements.containsAll(replaced))
        throw const NoticeError('NOTICE_REPLACEMENT_SCOPE_INVALID');
      // Fresh publications need no read-dependent transaction: create-only
      // preconditions + one commit atomically protect every wire/record pair.
      // Staging uses a create-only replacement guard enforced by Rules in the
      // same atomic commit. Legacy Emulator transactions remain unchanged.
      if (requiredReplacements.isNotEmpty && !guardedReplacements) {
        tx = (await request('POST', ':beginTransaction', body: {
          'options': {'readWrite': {}}
        }))['transaction'];
      }
      for (final id in requiredReplacements) {
        dynamic original;
        if (guardedReplacements) {
          final guard =
              await request('GET', replacementPath(id), missing: true);
          if (guard != null) throw const NoticeError('NOTICE_ALREADY_REPLACED');
          original =
              await request('GET', '/admin_notice_records/$id', missing: true);
        } else {
          final batch = await request('POST', ':batchGet', body: {
            'transaction': tx,
            'documents': ['$database/documents/admin_notice_records/$id']
          });
          original = (batch as List).first['found'];
        }
        if (original == null)
          throw const NoticeError('NOTICE_ORIGINAL_NOT_FOUND');
        final d = noticeFields(original['fields']);
        if ((d['content'] ?? '') == '')
          throw const NoticeError('NOTICE_WITHDRAWAL_FINAL');
        final children = await query(
            '', eq('admin_notice_records', 'replaces', id),
            transaction: tx);
        if (children.isNotEmpty)
          throw const NoticeError('NOTICE_ALREADY_REPLACED');
        for (final n in notices.where((n) => n['record']['replaces'] == id)) {
          final rec = n['record'] as Map;
          if ((rec['expiresAt'] as DateTime).isBefore(d['expiresAt']) ||
              d['kind'] == 'targeted' &&
                  rec['content'] != '' &&
                  rec['kind'] != 'targeted')
            throw const NoticeError('NOTICE_CORRECTION_INVALID');
        }
      }
      final writes = <Map<String, dynamic>>[];
      for (final n in notices) {
        final id = n['id'] as String,
            wire = n['wire'] as List<int>,
            record = Map<String, dynamic>.from(n['record']);
        if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(id) ||
            noticeId(wire.sublist(4, 12)) != id ||
            record['createdBy'] != uid)
          throw const NoticeError('NOTICE_PUBLICATION_INVALID');
        writes.add(create('admin_notices', id, {
          'wire': Uint8List.fromList(wire),
          'expiresAt': record['expiresAt'],
          'createdBy': uid
        }));
        writes.add(create('admin_notice_records', id, record));
      }
      if (guardedReplacements) {
        for (final originalId in requiredReplacements) {
          final group = notices
              .where((n) => n['record']['replaces'] == originalId)
              .toList();
          if (group.map((n) => n['record']['batchId']).toSet().length != 1 ||
              group.length > 2) {
            throw const NoticeError('NOTICE_REPLACEMENT_SCOPE_INVALID');
          }
          writes.add(create(
              'admin_notice_records/$originalId/replacements', 'current', {
            'schemaVersion': 1,
            'replacementIds': [for (final n in group) n['id']],
            'batchId': group.first['record']['batchId'],
            'createdBy': uid,
          }));
        }
      }
      await authorize();
      try {
        await request('POST', ':commit',
            body: {if (tx != null) 'transaction': tx, 'writes': writes});
      } on NoticeError catch (e) {
        if (guardedReplacements &&
            {'NOTICE_RULES_DENIED', 'NOTICE_CREATE_CONFLICT'}
                .contains(e.code)) {
          // A competing immutable guard may have won. Never treat arbitrary403
          // as success and never retry with a service-account identity.
          for (final originalId in requiredReplacements) {
            final guard = await request('GET', replacementPath(originalId),
                missing: true);
            if (guard != null) {
              final ids =
                  (noticeFields(guard['fields'])['replacementIds'] as List)
                      .toSet();
              final own = notices
                  .where((n) => n['record']['replaces'] == originalId)
                  .map((n) => n['id'])
                  .toSet();
              if (ids.length == own.length && ids.containsAll(own)) {
                throw const NoticeError('NOTICE_RETRY_REQUIRED');
              }
              throw const NoticeError('NOTICE_ALREADY_REPLACED');
            }
          }
        }
        if (guardedReplacements && e.code == 'NOTICE_CREATE_CONFLICT') {
          throw const NoticeError('NOTICE_RETRY_REQUIRED');
        }
        rethrow;
      }
      tx = null;
    } finally {
      if (tx != null) {
        try {
          await request('POST', ':rollback', body: {'transaction': tx});
        } catch (_) {}
      }
    }
  }

  void close() => client.close();
}
