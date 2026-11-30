import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:cryptography/cryptography.dart';

Future<List<int>> seed(String value) async =>
    (await Sha256().hash(utf8.encode('cares-admin-notice-test/$value'))).bytes;
http.Response json(Object o, [int status = 200]) =>
    http.Response(jsonEncode(o), status,
        headers: {'content-type': 'application/json'});

class IsolatedRepo extends NoticeRepository {
  final String project;
  IsolatedRepo(this.project,
      {required super.client,
      required super.tokenProvider,
      required super.uidProvider})
      : super(live: false, verifyAdmin: () async {});
  @override
  String get database => 'projects/$project/databases/(default)';
}

void main() {
  test(
      'live publish rejects before network; no service account tokens or key in request',
      () async {
    var calls = 0;
    final repo = NoticeRepository(
        live: true,
        client: MockClient((r) async {
          calls++;
          return json({});
        }));
    await expectLater(repo.publish([]), throwsA(isA<NoticeError>()));
    expect(calls, 0);
    repo.close();
  });
  test(
      'UID and Handle dedup public keys; newest duplicate claim wins with stale warning',
      () async {
    final pub = Uint8List.fromList(List.filled(32, 7));
    final now = DateTime.now().subtract(const Duration(days: 31));
    final repo = NoticeRepository(
        live: false,
        verifyAdmin: () async {},
        tokenProvider: () => 'synthetic',
        uidProvider: () => 'admin',
        client: MockClient((r) async {
          expect(r.headers['authorization'], 'Bearer synthetic');
          if (r.method == 'GET') return json({'fields': {}});
          final q = jsonDecode(r.body)['structuredQuery'];
          final group = q['from'][0]['allDescendants'] == true;
          return json([
            for (final uid in group ? ['old', 'resident'] : ['resident'])
              {
                'document': {
                  'name':
                      'projects/demo-hucares-sos/databases/puli-demo/documents/reporter_handles/$uid/installations/0123456789abcdef',
                  'fields': {
                    'noticePublicKey': noticeValue(pub),
                    'registeredAt': noticeValue(uid == 'old'
                        ? now.subtract(const Duration(days: 1))
                        : now)
                  }
                }
              }
          ]);
        }));
    final result = await repo.resolve(['resident'], ['0123456789abcdef']);
    expect(result.devices.length, 1);
    expect(result.devices.single['uid'], 'resident');
    expect(result.warnings.length, 2);
    repo.close();
  });
  test('one unreachable target rejects entire recipient resolution', () async {
    final repo = NoticeRepository(
        live: false,
        verifyAdmin: () async {},
        tokenProvider: () => 'synthetic',
        uidProvider: () => 'admin',
        client: MockClient(
            (r) async => r.method == 'GET' ? json({'fields': {}}) : json([])));
    await expectLater(
        repo.resolve(['no-device'], []), throwsA(isA<NoticeError>()));
    repo.close();
  });
  test(
      'Rules permission errors stay errors; never become no receipts or success',
      () async {
    final repo = NoticeRepository(
        live: false,
        verifyAdmin: () async {},
        tokenProvider: () => 'synthetic',
        uidProvider: () => 'resident',
        client: MockClient((_) async => json({}, 403)));
    await expectLater(
        repo.history(),
        throwsA(isA<NoticeError>()
            .having((e) => e.code, 'code', 'NOTICE_RULES_DENIED')));
    repo.close();
  });
  test(
      'local Rules + user ID token: atomic batch, replay, correction, revoke, receipts and resident denial',
      () async {
    HttpOverrides.global = null;
    final project = 'demo-notice-${DateTime.now().millisecondsSinceEpoch}';
    final client = http.Client();
    final root =
        'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents';
    String token(String uid) {
      String part(Map m) =>
          base64UrlEncode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
      return '${part({'alg': 'none'})}.${part({
            'sub': uid,
            'user_id': uid,
            'aud': project,
            'iss': 'https://securetoken.google.com/$project',
            'iat': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
            'firebase': {'sign_in_provider': 'password'}
          })}.';
    }

    final rules = await client.put(
        Uri.parse(
            'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'rules': {
            'files': [
              {
                'name': 'firestore.rules',
                'content': File(Platform.environment['STEP112B_RULES_DRAFT'] ==
                            'true'
                        ? 'admin_server/docs/drafts/step112_staging.rules.example'
                        : 'test/fixtures/admin_notice_peer.rules')
                    .readAsStringSync()
              }
            ]
          }
        }));
    expect(rules.statusCode, 200, reason: 'Local rules load');
    Future<void> source(String path, Map<String, dynamic> data) async {
      final r = await client.post(Uri.parse('$root:commit'),
          headers: {
            'authorization': 'Bearer owner',
            'content-type': 'application/json'
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/$path',
                  'fields': data.map((k, v) => MapEntry(k, noticeValue(v)))
                },
                'currentDocument': {'exists': false}
              }
            ]
          }));
      expect(r.statusCode, 200);
    }

    await source('admins/synthetic-admin', {});
    final repo = IsolatedRepo(project,
        client: http.Client(),
        tokenProvider: () => token('synthetic-admin'),
        uidProvider: () => 'synthetic-admin');
    final key = await NoticeSigningKey.load(
        noticeId(await seed('admin')), 1, repo.publicKeys);
    final batch = await composeNotices(
        repo: repo,
        key: key,
        level: 1,
        content: '合成公告',
        expiry: DateTime.now().add(const Duration(hours: 1)),
        targeted: false,
        publicKeys: repo.publicKeys);
    await repo.publish(batch);
    await repo.publish(batch);
    expect((await repo.history()).length, 1);
    final correction = await composeNotices(
        repo: repo,
        key: key,
        level: 2,
        content: '更正合成公告',
        expiry: DateTime.now().add(const Duration(hours: 2)),
        targeted: false,
        replaces: batch.single['id'],
        publicKeys: repo.publicKeys);
    await repo.publish(correction, replaced: [batch.single['id']]);
    final repeated = await composeNotices(
        repo: repo,
        key: key,
        level: 2,
        content: '重複更正',
        expiry: DateTime.now().add(const Duration(hours: 3)),
        targeted: false,
        replaces: batch.single['id'],
        publicKeys: repo.publicKeys);
    await expectLater(repo.publish(repeated, replaced: [batch.single['id']]),
        throwsA(isA<NoticeError>()));
    // Force the second document create to fail: first notice must not persist.
    final fail = await composeNotices(
        repo: repo,
        key: key,
        level: 1,
        content: '回滾',
        expiry: DateTime.now().add(const Duration(hours: 1)),
        targeted: false,
        publicKeys: repo.publicKeys);
    await source('admin_notice_records/${fail.single['id']}', {'synthetic': 1});
    await expectLater(repo.publish(fail), throwsA(isA<NoticeError>()));
    expect(
        await repo.request('GET', '/admin_notices/${fail.single['id']}',
            missing: true),
        null);
    final revoked = await composeNotices(
        repo: repo,
        key: key,
        level: 2,
        content: '',
        expiry: DateTime.now().add(const Duration(hours: 3)),
        targeted: false,
        replaces: correction.single['id'],
        publicKeys: repo.publicKeys);
    await repo.publish(revoked, replaced: [correction.single['id']]);
    final resident = IsolatedRepo(project,
        client: http.Client(),
        tokenProvider: () => token('synthetic-resident'),
        uidProvider: () => 'synthetic-resident');
    await expectLater(resident.publish(batch), throwsA(isA<NoticeError>()));

    final fresh = await composeNotices(
        repo: repo,
        key: key,
        level: 1,
        content: '並行原公告',
        expiry: DateTime.now().add(const Duration(hours: 1)),
        targeted: false,
        publicKeys: repo.publicKeys);
    await repo.publish(fresh);
    final rivals = await Future.wait([
      for (var i = 0; i < 2; i++)
        composeNotices(
            repo: repo,
            key: key,
            level: 1,
            content: '並行更正$i',
            expiry: DateTime.now().add(const Duration(hours: 2)),
            targeted: false,
            replaces: fresh.single['id'],
            publicKeys: repo.publicKeys)
    ]);
    final successes = await Future.wait([
      for (final rival in rivals)
        (() async {
          try {
            await repo.publish(rival, replaced: [fresh.single['id']]);
            return true;
          } catch (_) {
            return false;
          }
        })()
    ]);
    expect(successes.where((v) => v).length, 1,
        reason: 'Only one correction may win');
    final devices = <Map<String, dynamic>>[];
    for (var i = 1; i <= 6; i++) {
      final pub =
          (await (await noticeX.newKeyPairFromSeed(await seed('recipient-$i')))
                  .extractPublicKey())
              .bytes;
      devices.add({
        'uid': 'synthetic-resident',
        'reporterHandle': '${i.toString().padLeft(16, '0')}',
        'noticePublicKey': Uint8List.fromList(pub)
      });
    }
    final directed = await composeNotices(
        repo: repo,
        key: key,
        level: 2,
        content: '六裝置定向',
        expiry: DateTime.now().add(const Duration(hours: 1)),
        targeted: true,
        uids: ['synthetic-resident'],
        devices: devices,
        publicKeys: repo.publicKeys);
    expect(directed.map((d) => d['record']['recipientCount']), [3, 3]);
    await repo.publish(directed);
    expect((await repo.batchRecords(directed.first['id'])).length, 2);

    final r = await client.patch(
        Uri.parse(
            '$root/admin_notices/${directed.first['id']}/receipts/synthetic-resident'),
        headers: {
          'authorization': 'Bearer ${token('synthetic-resident')}',
          'content-type': 'application/json'
        },
        body: jsonEncode({
          'fields': {
            'deliveredAt': noticeValue(DateTime.now()),
            'via': noticeValue('ble'),
            'readAt': noticeValue(DateTime.now())
          }
        }));
    expect(r.statusCode, 200);
    expect((await repo.receipts(directed.first['id'])).single['via'], 'ble');
    key.clear();
    resident.close();
    repo.close();
    client.close();
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit local Emulator required'
          : false);
}
