import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  test(
      'targeted replay tolerates Firestore map ordering but rejects actual changes',
      () async {
    final seed =
        (await Sha256().hash(utf8.encode('cares-admin-notice-test/admin')))
            .bytes;
    final pair = await noticeEd.newKeyPairFromSeed(seed);
    final pub = noticeId((await pair.extractPublicKey()).bytes);
    final key = await NoticeSigningKey.load(noticeId(seed), 1, {1: pub});
    addTearDown(key.clear);
    late List<Map<String, dynamic>> notices;
    var changed = false, writes = 0;
    final repo = NoticeRepository(
        live: false,
        verifyAdmin: () async {},
        tokenProvider: () => 'synthetic-token',
        uidProvider: () => 'synthetic-admin',
        client: MockClient((r) async {
          if (r.method != 'GET') {
            writes++;
            throw StateError('REPLAY_MUST_NOT_WRITE');
          }
          Map<String, dynamic> fields = {};
          if (r.url.path.contains('/admin_notices/'))
            fields = {
              'wire': noticeValue(notices.single['wire']),
              'createdBy': noticeValue('synthetic-admin')
            };
          if (r.url.path.contains('/admin_notice_records/')) {
            Object? reorder(Object? x) {
              if (x is Map)
                return {
                  for (final k in x.keys.toList().reversed) k: reorder(x[k])
                };
              if (x is List && x is! Uint8List) return x.map(reorder).toList();
              return x;
            }

            final saved = reorder(notices.single['record']) as Map;
            if (changed)
              (saved['recipientDevices'] as List).single['uid'] =
                  'different-resident';
            fields = saved.map((k, v) => MapEntry('$k', noticeValue(v)));
          }
          return http.Response(jsonEncode({'fields': fields}), 200,
              headers: {'content-type': 'application/json'});
        }));
    addTearDown(repo.close);
    final device = await noticeX.newKeyPair();
    notices = await composeNotices(
        repo: repo,
        key: key,
        level: 1,
        content: 'Synthetic replay',
        expiry: DateTime.now().add(const Duration(hours: 1)),
        targeted: true,
        uids: [
          'resident'
        ],
        devices: [
          {
            'uid': 'resident',
            'reporterHandle': '0123456789ab',
            'noticePublicKey':
                Uint8List.fromList((await device.extractPublicKey()).bytes)
          }
        ],
        publicKeys: {
          1: pub
        });
    await repo.publish(notices);
    expect(writes, 0);
    changed = true;
    await expectLater(
        repo.publish(notices),
        throwsA(isA<NoticeError>()
            .having((e) => e.code, 'code', 'NOTICE_ID_COLLISION')));
    expect(writes, 0);
  });
}
