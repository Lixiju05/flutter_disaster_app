import 'mesh_packet_proof.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../supply_firestore/firestore_supply_store.dart';
import '../supply_firestore/supply_store.dart';
import '../notifications/notification_store.dart' show decodeFirestoreFields;

const meshReadTypes = {'getMeshReports', 'getMeshReportByHandle'};
const meshFields = [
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
];
bool meshHandle(Object? v) =>
    v is String && RegExp(r'^[a-f0-9]{12}$').hasMatch(v);

class MeshPage {
  final List<SupplyDocument> rows;
  final String? next;
  MeshPage(this.rows, this.next);
}

abstract interface class MeshSource {
  Future<MeshPage> list(int limit, String? token);
  Future<SupplyDocument?> get(String handle);
  Future<List<Map<String, Object?>>> claims(String handle);
  Future<Map<String, Object?>?> cloud(String uid);
}

abstract interface class MeshProfileSource {
  Future<Map<String, Object?>?> profile(String uid);
}

class FirestoreMeshSource implements MeshSource, MeshProfileSource {
  final FirestoreSupplyStore store;
  FirestoreMeshSource(this.store);
  String get root => '${store.database}/documents';
  Map<String, Object?> decode(Map fields) {
    final d = decodeFirestoreFields(fields);
    for (final key in ['rawPacket', 'announcement', 'signingPublicKey']) {
      final value = fields[key];
      if (value is Map && value['bytesValue'] is String) {
        try {
          d[key] = base64Decode(value['bytesValue']);
        } catch (_) {
          d[key] = null;
        }
      }
    }
    return d;
  }

  SupplyDocument document(Map raw) {
    final name = raw['name'];
    final prefix = '$root/mesh_reports/';
    if (name is! String ||
        !name.startsWith(prefix) ||
        !meshHandle(name.substring(prefix.length)))
      throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
    return SupplyDocument(
      name.substring(prefix.length),
      decode(raw['fields'] as Map? ?? {}),
    );
  }

  @override
  Future<MeshPage> list(int limit, String? token) async {
    final raw = await store.request(
      'GET',
      '$root/mesh_reports',
      query: {
        'pageSize': '$limit',
        'mask.fieldPaths': meshFields,
        if (token != null) 'pageToken': token,
      },
    );
    if (raw is! Map ||
        raw['documents'] != null && raw['documents'] is! List ||
        raw['nextPageToken'] != null && raw['nextPageToken'] is! String)
      throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
    final rows = [for (final r in raw['documents'] as List? ?? []) document(r)];
    if (rows.length > limit ||
        rows.map((r) => r.id).toSet().length != rows.length)
      throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
    return MeshPage(rows, raw['nextPageToken']);
  }

  @override
  Future<SupplyDocument?> get(String handle) async {
    if (!meshHandle(handle))
      throw const SupplyException(400, 'MESH_HANDLE_INVALID');
    final raw = await store.request(
      'GET',
      '$root/mesh_reports/$handle',
      query: {'mask.fieldPaths': meshFields},
      missing: true,
    );
    return raw == null ? null : document(raw as Map);
  }

  @override
  Future<List<Map<String, Object?>>> claims(String handle) async {
    final raw = await store.request(
      'POST',
      '$root:runQuery',
      body: {
        'structuredQuery': {
          'from': [
            {'collectionId': 'installations', 'allDescendants': true},
          ],
          'select': {
            'fields': [
              for (final f in [
                'reporterHandle',
                'signingPublicKey',
                'registeredAt',
              ])
                {'fieldPath': f},
            ],
          },
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'reporterHandle'},
              'op': 'EQUAL',
              'value': {'stringValue': handle},
            },
          },
          'limit': 101,
        },
      },
    );
    if (raw is! List) throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
    if (raw.where((r) => r is Map && r['document'] != null).length > 100)
      throw const SupplyException(503, 'MESH_IDENTITY_QUERY_LIMIT');
    final found = <Map<String, Object?>>[];
    for (final row in raw) {
      if (row is! Map)
        throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
      final d = row['document'];
      if (d == null) continue;
      final path = d['name'];
      if (path is! String || !path.startsWith('$root/'))
        throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
      final parts = path.substring(root.length + 1).split('/');
      if (parts.length != 4 ||
          parts[0] != 'reporter_handles' ||
          parts[2] != 'installations' ||
          parts[3] != handle ||
          !supplyId(parts[1]))
        continue;
      final fields = decode(d['fields'] as Map? ?? {});
      if (fields['reporterHandle'] != handle) continue;
      found.add({...fields, 'uid': parts[1]});
    }
    if (found.length > 100)
      throw const SupplyException(503, 'MESH_IDENTITY_QUERY_LIMIT');
    return found;
  }

  @override
  Future<Map<String, Object?>?> profile(String uid) async {
    if (!supplyId(uid)) return null;
    final raw = await store.request(
      'GET',
      '$root/users/${Uri.encodeComponent(uid)}',
      query: {
        'mask.fieldPaths': ['name', 'area'],
      },
      missing: true,
    );
    if (raw == null) return null;
    if (raw is! Map || raw['name'] != '$root/users/$uid') {
      throw const SupplyException(503, 'MESH_PROFILE_INVALID');
    }
    final data = decode(raw['fields'] as Map? ?? {});
    return {
      for (final k in ['name', 'area'])
        if (data[k] is String && (data[k] as String).trim().isNotEmpty)
          k: data[k],
    };
  }

  @override
  Future<Map<String, Object?>?> cloud(String uid) async {
    if (!supplyId(uid)) return null;
    final r = await store.request(
      'GET',
      '$root/health_reports/${Uri.encodeComponent(uid)}',
      query: {
        'mask.fieldPaths': ['reportTime', 'status', 'sos', 'lat', 'lng'],
      },
      missing: true,
    );
    return r is Map ? decode(r['fields'] as Map? ?? {}) : null;
  }
}

DateTime? meshTime(Object? value) => value is DateTime
    ? value.toUtc()
    : value is String
    ? DateTime.tryParse(value)?.toUtc()
    : null;
bool meshGps(Object? lat, Object? lng) =>
    lat is num &&
    lng is num &&
    lat.isFinite &&
    lng.isFinite &&
    lat >= -90 &&
    lat <= 90 &&
    lng >= -180 &&
    lng <= 180 &&
    (lat != 0 || lng != 0);
String? meshEventKey(Map d) {
  final time = meshTime(d['reportTime']);
  if (time == null || !meshHandle(d['reporterHandle'])) return null;
  return sha256
      .convert(
        utf8.encode(
          '${d['reporterHandle']}|${time.millisecondsSinceEpoch ~/ 1000}|${d['status']}|${d['sos']}|${d['latitude']}|${d['longitude']}',
        ),
      )
      .toString();
}

/// Only an already-verified UID permits ADR0010 event equivalence. No UID-only merging.
bool sameMeshCloudEvent(Map mesh, Map cloud, {required bool uidVerified}) {
  if (!uidVerified) return false;
  final a = meshTime(mesh['reportTime']), b = meshTime(cloud['reportTime']);
  int? e7(Object? n) =>
      n is num && n.isFinite ? (n * 10000000 + 0.5).floor() : null;
  return a != null &&
      b != null &&
      a.millisecondsSinceEpoch ~/ 1000 == b.millisecondsSinceEpoch ~/ 1000 &&
      mesh['status'] == cloud['status'] &&
      mesh['sos'] == cloud['sos'] &&
      e7(mesh['latitude']) == e7(cloud['lat']) &&
      e7(mesh['longitude']) == e7(cloud['lng']);
}

class MeshReportReader {
  final MeshSource source;
  final DateTime Function() now;
  MeshReportReader(this.source, {DateTime Function()? clock})
    : now = clock ?? DateTime.now;
  Future<Map<String, Object?>> project(SupplyDocument document) async {
    final d = document.data;
    final issues = <String>[];
    final schema =
        d['schemaVersion'] == 2 && d['reporterHandle'] == document.id;
    final status = {'安全', '輕傷', '重傷', '未宣告'}.contains(d['status'])
        ? d['status'] as String
        : null;
    final sos = d['sos'] is bool ? d['sos'] as bool : null;
    final semanticValid =
        schema &&
        status != null &&
        sos != null &&
        !(status == '安全' && sos) &&
        !(status == '未宣告' && !sos);
    if (!semanticValid) issues.add('欄位或狀態組合無效，不能當作安全或有效求救');
    final gps = schema && meshGps(d['lat'], d['lng']);
    if (!gps && d['lat'] != null || !gps && d['lng'] != null)
      issues.add('座標無效，沒有使用預設位置');
    final reported = meshTime(d['reportTime']),
        uploaded = meshTime(d['uploadedAt']);
    final freshness = reported == null || uploaded == null
        ? 'unknown'
        : reported.isAfter(now().toUtc().add(const Duration(minutes: 10)))
        ? 'clock_skew'
        : now().toUtc().difference(reported) >
              const Duration(hours: 2, minutes: 10)
        ? 'stale'
        : 'within_gateway_window';
    if (freshness != 'within_gateway_window')
      issues.add('回報時間未知、過舊或時鐘偏差；不是即時定位');
    final claims = await source.claims(document.id);
    claims.sort(
      (a, b) => (meshTime(b['registeredAt'])?.millisecondsSinceEpoch ?? 0)
          .compareTo(meshTime(a['registeredAt'])?.millisecondsSinceEpoch ?? 0),
    );
    final uids = claims.map((c) => c['uid']).toSet();
    final keys = claims
        .map((c) => c['signingPublicKey'])
        .whereType<List<int>>()
        .where((k) => k.length == 32)
        .map(base64Encode)
        .toSet();
    if (uids.length > 1) issues.add('多個UID宣稱同一Handle，可能換帳號或冒領；不自動連結個資');
    if (keys.length > 1) issues.add('登記簽章公鑰彼此不一致；尚未與原封包驗章確認');
    if (claims.isNotEmpty && keys.isEmpty) issues.add('缺少有效登記簽章公鑰');
    final proof = await verifyMeshProof(d);
    final matching = claims
        .where(
          (c) =>
              c['signingPublicKey'] is List<int> &&
              proof.signingKey != null &&
              base64Encode(c['signingPublicKey'] as List<int>) ==
                  base64Encode(proof.signingKey!),
        )
        .toList();
    if (proof.status != 'signature_verified')
      issues.add('伺服器未確認原封包簽章：${proof.status}');
    if (proof.signingKey != null &&
        claims.isNotEmpty &&
        matching.length != claims.length)
      issues.add('登記公鑰與已驗簽封包不一致；不信任該宣稱');
    final resolved =
        proof.status == 'signature_verified' &&
            semanticValid &&
            uids.length == 1 &&
            keys.length == 1 &&
            matching.isNotEmpty &&
            matching.length == claims.length
        ? uids.single
        : null;
    // UID means unique key/registry association, not real-world identity proof.

    final row = <String, Object?>{
      'reporterHandle': document.id,
      'source': 'mesh_reports',
      'snapshot': true,
      'eventId': null,
      'uid': resolved,
      'uidVerified': resolved != null,
      'candidateUid': uids.length == 1 ? uids.single : null,
      'identityStatus': resolved != null
          ? 'signed_packet_unique_registry'
          : uids.isEmpty
          ? 'unknown'
          : uids.length > 1
          ? 'ambiguous'
          : 'registration_claim_only',
      'registrationCount': claims.length,
      'signingKeyConflict': keys.length > 1,
      'signatureStatus': proof.status,
      'hasRawPacket': d['rawPacket'] is List<int>,
      'hasAnnouncement': d['announcement'] is List<int>,
      'status': status,
      'sos': sos,
      'semanticValid': semanticValid,
      'latitude': gps ? d['lat'] : null,
      'longitude': gps ? d['lng'] : null,
      'locationSource': schema
          ? 'broadcast_precise_e7'
          : 'unsupported_legacy_schema',
      'locationPrecision': 'reporter_e7_not_live_tracking',
      'reportTime': reported?.toIso8601String(),
      'uploadedAt': uploaded?.toIso8601String(),
      'receivedAt': null,
      'gatewayUid': supplyId(d['gatewayUid']) ? d['gatewayUid'] : null,
      'senderPeerId':
          d['senderPeerId'] is String &&
              RegExp(r'^[a-f0-9]{16}$').hasMatch(d['senderPeerId'] as String)
          ? d['senderPeerId']
          : null,
      'freshness': freshness,
      'requiresAssistance':
          semanticValid && (sos == true || {'輕傷', '重傷'}.contains(status)),
      'handling': null,
      'readOnly': true,
      'warnings': issues,
      'cloudRelation': 'not_verified',
      'description': null,
    };
    if (resolved is String) {
      final online = await source.cloud(resolved);
      if (online != null) {
        row['cloudRelation'] =
            sameMeshCloudEvent(row, online, uidVerified: true)
            ? 'same_report_adr0010'
            : 'different_report';
        row['onlineReportTime'] = meshTime(
          online['reportTime'],
        )?.toIso8601String();
      }
    }
    if (resolved is String && source is MeshProfileSource) {
      try {
        row['reporterProfile'] = await (source as MeshProfileSource).profile(
          resolved,
        );
        row['profileReadStatus'] = row['reporterProfile'] == null
            ? 'missing'
            : 'available';
      } catch (_) {
        row['profileReadStatus'] = 'error';
        issues.add('登記用戶資料暫時無法讀取，保留原始回報');
      }
    }
    final rawPacket = d['rawPacket'];
    final wire = MeshWirePacket.parse(rawPacket);
    row['transport'] = {
      'method': 'BLE Mesh',
      'signatureAlgorithm': 'Ed25519',
      'wireVersion': wire == null ? null : (rawPacket as List<int>)[0],
      'remainingTtl': wire == null ? null : (rawPacket as List<int>)[2],
      'packetBytes': rawPacket is List<int> ? rawPacket.length : null,
      'packetFingerprint': rawPacket is List<int>
          ? sha256.convert(rawPacket).toString()
          : null,
      'actualHops': null,
      'relayPath': null,
      'transmissionDelayMs': null,
    };
    row['snapshotKey'] = meshEventKey(row);
    // Management-only report fingerprint; never a resident SOS lifecycle ID.
    row['handlingSnapshotKey'] =
        row['snapshotKey'] == null ||
            proof.status != 'signature_verified' ||
            proof.signingKey == null
        ? null
        : sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    'signed-health-snapshot-v1',
                    row['snapshotKey'],
                    base64Encode(proof.signingKey!),
                  ]),
                ),
              )
              .toString();
    return row;
  }

  Future<Map<String, Object?>> read(Map<String, dynamic> input) async {
    final type = input['type'];
    if (input.keys.any(
      (k) => !{
        'type',
        'limit',
        'pageToken',
        'reporterHandle',
        'status',
        'sos',
      }.contains(k),
    ))
      throw const SupplyException(400, 'MESH_QUERY_INVALID');
    final limit = input['limit'] ?? 25, token = input['pageToken'];
    if (limit is! int ||
        limit < 1 ||
        limit > 100 ||
        token != null &&
            (token is! String ||
                token.isEmpty ||
                token.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(token)))
      throw const SupplyException(400, 'MESH_QUERY_INVALID');
    if (input.containsKey('status') &&
            !{'安全', '輕傷', '重傷', '未宣告'}.contains(input['status']) ||
        input.containsKey('sos') && input['sos'] is! bool)
      throw const SupplyException(400, 'MESH_QUERY_INVALID');
    if (type == 'getMeshReportByHandle') {
      if (!meshHandle(input['reporterHandle']))
        throw const SupplyException(400, 'MESH_HANDLE_INVALID');
      final d = await source.get(input['reporterHandle']);
      if (d == null) throw const SupplyException(404, 'MESH_REPORT_NOT_FOUND');
      return {
        'data': await project(d),
        'source': 'firestore',
        'collection': 'mesh_reports',
      };
    }
    if (type != 'getMeshReports')
      throw const SupplyException(400, 'MESH_QUERY_INVALID');
    final handle = input['reporterHandle'];
    if (handle != null && !meshHandle(handle))
      throw const SupplyException(400, 'MESH_HANDLE_INVALID');
    final exact = handle == null ? null : await source.get(handle);
    final page = handle == null
        ? await source.list(limit, token)
        : MeshPage([if (exact != null) exact], null);
    final rows = [for (final d in page.rows) await project(d)];
    final filtered = rows
        .where(
          (r) =>
              (input['status'] == null || r['status'] == input['status']) &&
              (input['sos'] == null || r['sos'] == input['sos']),
        )
        .toList();
    return {
      'data': filtered,
      'source': 'firestore',
      'collection': 'mesh_reports',
      'nextPageToken': page.next,
      'scannedCount': rows.length,
      'statistics': {
        'scope': 'source_page',
        'snapshots': filtered.length,
        'verified': filtered
            .where(
              (r) =>
                  r['semanticValid'] == true &&
                  r['signatureStatus'] == 'signature_verified',
            )
            .length,
        'abnormal': filtered
            .where(
              (r) =>
                  r['semanticValid'] != true ||
                  r['signatureStatus'] != 'signature_verified',
            )
            .length,
        'sos': filtered
            .where(
              (r) =>
                  r['semanticValid'] == true &&
                  r['signatureStatus'] == 'signature_verified' &&
                  r['sos'] == true,
            )
            .length,
        'withoutGps': filtered.where((r) => r['latitude'] == null).length,
      },
      'pagination': 'source_page',
      'historyAvailable': false,
      'crossSourceDeduplication': 'not_claimed',
    };
  }
}
