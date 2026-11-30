import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:http/http.dart' as http;
import '../services/notifications/notification_store.dart'
    show decodeFirestoreFields;
import '../services/firebase/firebase_admin_auth.dart';
import 'controlled_staging.dart';

/// User-token proxy only. No SA client is ever accepted by composition here.
/// Rules independently enforce finite IDs, pairing, replacement locks and gate.
Object? _noticeValue(Map value) {
  if (value['bytesValue'] is String)
    return base64Decode(value['bytesValue'] as String);
  if (value['arrayValue'] is Map)
    return [
      for (final v in value['arrayValue']['values'] ?? [])
        _noticeValue(v as Map),
    ];
  if (value['mapValue'] is Map)
    return _noticeFields(value['mapValue']['fields'] as Map? ?? {});
  return decodeFirestoreFields({'v': value})['v'];
}

Map<String, Object?> _noticeFields(Map fields) =>
    fields.map((k, v) => MapEntry('$k', _noticeValue(v as Map)));

class ControlledNotice {
  final ControlledStaging scope;
  final http.Client userTransport;
  ControlledNotice(this.scope, this.userTransport);
  Future<void> validate(Map<String, dynamic> body) async {
    scope.live();
    final raw = body['writes'];
    if (body.length != 1 || raw is! List || raw.length < 2 || raw.length > 6)
      throw const ScopeRejected('NOTICE_COMMIT_SCOPE_REJECTED');
    final all = <String, Map>{};
    for (final w in raw) {
      if (w is! Map ||
          w.keys.any(
            (k) =>
                !{'update', 'currentDocument', 'updateTransforms'}.contains(k),
          ) ||
          w['update'] is! Map ||
          w['currentDocument'] is! Map ||
          jsonEncode(w['currentDocument']) != '{"exists":false}' ||
          (w['update'] as Map).length != 2 ||
          w['update']['fields'] is! Map)
        throw const ScopeRejected('NOTICE_CREATE_ONLY_REQUIRED');
      final transforms = w['updateTransforms'] ?? [];
      if (transforms is! List ||
          transforms.any(
            (t) =>
                t is! Map ||
                t.length != 2 ||
                t['fieldPath'] != 'createdAt' ||
                t['setToServerValue'] != 'REQUEST_TIME',
          ))
        throw const ScopeRejected('NOTICE_TRANSFORM_REJECTED');
      final name = w['update']['name'];
      if (name is! String || !name.startsWith('${ControlledStaging.root}/'))
        throw const ScopeRejected('NOTICE_RESOURCE_REJECTED');
      final path = name.substring(ControlledStaging.root.length + 1),
          seg = path.split('/');
      if (!{2, 4}.contains(seg.length) ||
          all.containsKey(path) ||
          !scope.noticeIds.contains(seg[1]) ||
          !(seg.length == 2 &&
                  {'admin_notices', 'admin_notice_records'}.contains(seg[0]) ||
              seg.length == 4 &&
                  seg[0] == 'admin_notice_records' &&
                  seg[2] == 'replacements' &&
                  seg[3] == 'current'))
        throw const ScopeRejected('NOTICE_DOCUMENT_NOT_APPROVED');
      all[path] = w['update']['fields'] as Map;
    }
    final ids = all.keys
        .where((p) => p.startsWith('admin_notices/'))
        .map((p) => p.split('/')[1])
        .toList();
    if (ids.isEmpty || ids.length > 2)
      throw const ScopeRejected('NOTICE_ATOMIC_LIMIT');
    final guards = <String>{};
    for (final id in ids) {
      final wireFields = all['admin_notices/$id'],
          recFields = all['admin_notice_records/$id'];
      if (wireFields == null ||
          recFields == null ||
          wireFields.keys.toSet().difference({
            'wire',
            'expiresAt',
            'createdBy',
          }).isNotEmpty ||
          recFields.keys.toSet().difference({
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
          }).isNotEmpty)
        throw const ScopeRejected('NOTICE_PAIR_REQUIRED');
      final rec = _noticeFields(recFields), doc = _noticeFields(wireFields);
      final bytes = base64Decode(wireFields['wire']['bytesValue'] as String);
      if (bytes.length < 100 ||
          bytes.length > 661 ||
          bytes[0] != 1 ||
          bytes[2] != 1 ||
          !await DartEd25519().verify(
            [
              ...utf8.encode('CARES-ADMIN-NOTICE-v1'),
              ...bytes.sublist(0, bytes.length - 64),
            ],
            signature: Signature(
              bytes.sublist(bytes.length - 64),
              publicKey: SimplePublicKey([
                for (var i = 0; i < 64; i += 2)
                  int.parse(
                    (scope.manifest['noticePublicKey'] as String).substring(
                      i,
                      i + 2,
                    ),
                    radix: 16,
                  ),
              ], type: KeyPairType.ed25519),
            ),
          ))
        throw const ScopeRejected('NOTICE_SIGNATURE_REJECTED');
      String hex(List<int> b) =>
          b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
      int time(int offset) =>
          bytes.sublist(offset, offset + 8).fold(0, (a, b) => a * 256 + b);
      final content = rec['content'],
          issued = rec['issuedAt'],
          expiry = rec['expiresAt'],
          replaced = rec['replaces'];
      if (hex(bytes.sublist(4, 12)) != id ||
          rec['createdBy'] != scope.adminUid ||
          doc['createdBy'] != scope.adminUid ||
          issued is! DateTime ||
          expiry is! DateTime ||
          doc['expiresAt'] != expiry ||
          issued.millisecondsSinceEpoch != time(12) ||
          expiry.millisecondsSinceEpoch != time(20) ||
          expiry.difference(issued).inMilliseconds > 86400000 ||
          !expiry.isAfter(issued) ||
          expiry.isAfter(scope.expires) ||
          issued.isAfter(scope.clock().add(const Duration(minutes: 1))) ||
          scope.clock().difference(issued).abs() >
              const Duration(minutes: 10) ||
          content is! String ||
          utf8.encode(content).length > 300 ||
          (content.isNotEmpty && !content.contains('STEP115BPLUS')) ||
          hex(bytes.sublist(28, 36)) != (replaced ?? '0000000000000000') ||
          replaced != null &&
              (!scope.noticeIds.contains(replaced) || replaced == id) ||
          rec['level'] != {1: 'info', 2: 'important', 3: 'urgent'}[bytes[3]])
        throw const ScopeRejected('NOTICE_METADATA_REJECTED');
      if (bytes[1] == 1) {
        if (rec['kind'] != 'broadcast' ||
            utf8.decode(bytes.sublist(36, bytes.length - 64)) != content)
          throw const ScopeRejected('NOTICE_CONTENT_REJECTED');
      } else if (bytes[1] == 2) {
        final devices = rec['recipientDevices'],
            allowed = (scope.manifest['devices'] as List? ?? []);
        if (rec['kind'] != 'targeted' ||
            devices is! List ||
            devices.isEmpty ||
            devices.length > 5 ||
            devices.length != bytes[68] ||
            rec['recipientCount'] != devices.length ||
            devices.any(
              (d) => !allowed.any(
                (a) =>
                    a['uid'] == (d as Map)['uid'] &&
                    a['reporterHandle'] == d['reporterHandle'] &&
                    jsonEncode(a['noticePublicKey']) ==
                        jsonEncode(d['noticePublicKey']),
              ),
            ))
          throw const ScopeRejected('NOTICE_RECIPIENT_NOT_APPROVED');
      } else {
        throw const ScopeRejected('NOTICE_KIND_REJECTED');
      }
      if (replaced != null)
        guards.add('admin_notice_records/$replaced/replacements/current');
    }
    if (all.length != ids.length * 2 + guards.length ||
        !guards.every(all.containsKey))
      throw const ScopeRejected('NOTICE_PAIR_REQUIRED');
    for (final path in guards) {
      final d = _noticeFields(all[path]!);
      final expected = [
        for (final id in ids)
          if (decodeFirestoreFields(
                all['admin_notice_records/$id']!,
              )['replaces'] ==
              path.split('/')[1])
            id,
      ];
      if (d['createdBy'] != scope.adminUid ||
          d['schemaVersion'] != 1 ||
          d['replacementIds'] is! List ||
          (d['replacementIds'] as List).length != expected.length ||
          !(d['replacementIds'] as List).toSet().containsAll(expected))
        throw const ScopeRejected('NOTICE_REPLACEMENT_REJECTED');
    }
  }

  Future<Map<String, dynamic>> commit(
    String bearer,
    Map<String, dynamic> body,
  ) async {
    await validate(body);
    final request =
        http.Request(
            'POST',
            Uri.https(
              'firestore.googleapis.com',
              '/v1/${ControlledStaging.root}:commit',
            ),
          )
          ..followRedirects = false
          ..headers.addAll({
            'authorization': bearer,
            'content-type': 'application/json',
          })
          ..body = jsonEncode(body);
    final r = await userTransport
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200)
      throw FirebaseAdminException(
        r.statusCode == 409 ? 409 : 403,
        r.statusCode == 409 ? 'NOTICE_CREATE_CONFLICT' : 'NOTICE_RULES_DENIED',
      );
    final ack = jsonDecode(r.body) as Map<String, dynamic>;
    if (ack['commitTime'] is! String ||
        (ack['writeResults'] as List?)?.length !=
            (body['writes'] as List).length)
      throw const ScopeRejected('NOTICE_COMMIT_UNCONFIRMED');
    return ack;
  }
}
