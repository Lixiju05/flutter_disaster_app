// Explicit local demonstration seed; real Firebase Auth Emulator and real Notice Repository.
// Public test-vector signing material only, never a formal private key.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  test(
      'local signed notice demo uses actual Auth identity, creates pairs and decrypts targeted content',
      () async {
    HttpOverrides.global = null;
    const base =
        'http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/puli-demo/documents';
    final client = http.Client();
    NoticeSigningKey? key;
    NoticeRepository? repo;
    try {
      final auth = await client.post(
          Uri.parse(
              'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=synthetic-local-only'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'email': Platform.environment['HUC115_EMAIL'],
            'password': Platform.environment['HUC115_PASSWORD'],
            'returnSecureToken': true
          }));
      expect(auth.statusCode, 200,
          reason:
              'Existing local DPAPI login required; no response secrets printed');
      final a = jsonDecode(auth.body) as Map;
      final token = a['idToken'] as String, uid = a['localId'] as String;
      final claims = jsonDecode(utf8
          .decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))));
      expect(claims['aud'], 'demo-hucares-sos');
      repo = NoticeRepository(
          live: false,
          tokenProvider: () => token,
          uidProvider: () => uid,
          verifyAdmin: () async {
            final response = await client.post(
                Uri.parse('http://127.0.0.1:8089'),
                headers: {
                  'Content-Type': 'application/json',
                  'Authorization': 'Bearer $token'
                },
                body: jsonEncode({'type': 'getFirebaseUsers', 'limit': 1}));
            if (response.statusCode != 200 ||
                jsonDecode(response.body)['success'] != true)
              throw StateError('LOCAL_ADMIN_REQUIRED');
          });
      final vectors = jsonDecode(File('test/fixtures/admin_notice_vectors.json')
          .readAsStringSync()) as List;
      final fields = vectors.first['fields'] as Map;
      final seed = fields['admin Ed25519 seed'] as String;
      key = await NoticeSigningKey.load(seed, 1, repo.publicKeys);
      final publicField = fields.keys.firstWhere(
          (k) => '$k'.contains('recipient') && '$k'.contains('public'));
      final pub = noticeHex(fields[publicField] as String);
      final path =
          'reporter_handles/puli-step115a-chen/installations/115d00000001';
      final existing = await client.get(Uri.parse('$base/$path'),
          headers: {'Authorization': 'Bearer owner'});
      if (existing.statusCode == 404) {
        final response = await client.post(Uri.parse('$base:commit'),
            headers: {
              'Authorization': 'Bearer owner',
              'Content-Type': 'application/json'
            },
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name':
                        'projects/demo-hucares-sos/databases/puli-demo/documents/$path',
                    'fields': {
                      'reporterHandle': {'stringValue': '115d00000001'},
                      'noticePublicKey': {'bytesValue': base64Encode(pub)},
                      'registeredAt': {
                        'timestampValue':
                            DateTime.now().toUtc().toIso8601String()
                      }
                    }
                  },
                  'currentDocument': {'exists': false}
                }
              ]
            }));
        expect(response.statusCode, 200);
      } else {
        expect(existing.statusCode, 200);
      }
      final targets = await repo.resolve(['puli-step115a-chen'], []);
      final ids = <String>[];
      Future<List<Map<String, dynamic>>> publish(String content,
          {bool targeted = false, String? replaces, Duration? validFor}) async {
        final notices = await composeNotices(
            repo: repo!,
            key: key!,
            level: 2,
            content: content,
            expiry: DateTime.now().add(validFor ?? const Duration(hours: 2)),
            targeted: targeted,
            uids: targeted ? ['puli-step115a-chen'] : [],
            devices: targeted ? targets.devices : [],
            replaces: replaces,
            publicKeys: repo.publicKeys);
        await repo.publish(notices,
            replaced: replaces == null ? [] : [replaces]);
        ids.addAll(notices.map((n) => n['id'] as String));
        for (final n in notices) {
          expect(await verifyNotice(n['wire'], noticeHex(repo.publicKeys[1]!)),
              true);
          final row = await client.get(
              Uri.parse('$base/admin_notice_records/${n['id']}'),
              headers: {'Authorization': 'Bearer $token'});
          expect(row.statusCode, 200);
        }
        return notices;
      }

      if (Platform.environment['LOCAL_STEP115A_SHORT_NOTICE'] == 'puli-demo') {
        // Genuine short-lived synthetic notice, not an altered historical record.
        final short = await publish('總審合成到期通知：僅用於顯示過期狀態。',
            validFor: const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(seconds: 5));
        expect(
            (short.single['record']['expiresAt'] as DateTime)
                .isBefore(DateTime.now()),
            true);
        File('.dart_tool/step115a/notice-expiry-summary.json')
            .writeAsStringSync(jsonEncode({
          'createdNoticeIds': ids,
          'actualFirebaseAuth': true,
          'signatureVerified': true,
          'genuinelyExpired': true,
          'phoneDeliveryClaimed': false
        }));
        return;
      }
      await publish('埔里總審合成展示：請留意餘震，依現場指引避難。');
      final targeted = await publish('總審合成個別通知：請至管理中心確認所需協助。', targeted: true);
      final privateField = fields.keys.firstWhere(
          (k) => '$k'.contains('recipient') && '$k'.contains('private'));
      final opened = await openNotice(List<int>.from(targeted.first['wire']),
          noticeHex(fields[privateField] as String));
      expect(opened, '總審合成個別通知：請至管理中心確認所需協助。');
      final corrected = await publish('總審合成公告：集合地點為管理中心入口。');
      await publish('總審合成更正：集合地點為管理中心室內。', replaces: corrected.single['id']);
      final withdrawn = await publish('總審合成公告：此紀錄用於撤回示範。');
      await publish('', replaces: withdrawn.single['id']);
      final records = await repo.history();
      expect(ids.every((id) => records.any((r) => r['id'] == id)), true);
      File('.dart_tool/step115a/notice-demo-summary.json')
          .writeAsStringSync(jsonEncode({
        'environment': 'local_emulator',
        'project': 'demo-hucares-sos',
        'database': 'puli-demo',
        'actualFirebaseAuth': true,
        'serviceAccountUsedForPublishing': false,
        'publicTestVectorKeyOnly': true,
        'createdNoticeIds': ids,
        'signatureVerified': true,
        'targetedDecryptionVerified': true,
        'phoneDeliveryClaimed': false,
        'receiptCreated': false
      }));
    } finally {
      key?.clear();
      repo?.close();
      client.close();
    }
  },
      skip: Platform.environment['LOCAL_STEP115A_DEMO'] != 'puli-demo'
          ? 'Requires explicit local synthetic demonstration opt-in and private DPAPI handoff'
          : false);
}
