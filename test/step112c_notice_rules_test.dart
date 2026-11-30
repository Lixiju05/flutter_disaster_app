// Public synthetic acceptance diagnostics only; no credentials or private keys.
// ignore_for_file: avoid_print, avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

class CRepo extends NoticeRepository {
  final String project;
  final Map<int, String> keys;
  CRepo(this.project, this.keys)
      : super(
            client: http.Client(),
            live: false,
            tokenProvider: () => userToken(project, 'admin'),
            uidProvider: () => 'admin',
            verifyAdmin: () async {});
  @override
  bool get guardedReplacements => true;
  @override
  String get database => 'projects/$project/databases/(default)';
  @override
  String get base => 'http://127.0.0.1:9099/v1/$database/documents';
  @override
  Map<int, String> get publicKeys => keys;
}

String userToken(String project, String uid) {
  String part(Map m) =>
      base64UrlEncode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${part({'alg': 'none'})}.${part({
        'sub': uid,
        'user_id': uid,
        'aud': project,
        'iss': 'https://securetoken.google.com/$project',
        'iat': now,
        'exp': now + 3600,
        'firebase': {'sign_in_provider': 'password'}
      })}.';
}

void runNoticeRulesTests(
    {String rulesPath =
        'admin_server/docs/drafts/step112c_staging.rules.example',
    bool seedProductionNoticeGate = false}) {
  test(
      'C isolated Rules: reciprocal pair/header, guards, concurrency, atomic rollback and six devices',
      () async {
    HttpOverrides.global = null;
    final project = 'demo-nc-${newNoticeId()}';
    final client = http.Client();
    final db = 'projects/$project/databases/(default)';
    final root = 'http://127.0.0.1:9099/v1/$db/documents';
    final seed = List<int>.from(
        (await Sha256().hash(utf8.encode('PUBLIC STEP112C RULES TEST ONLY')))
            .bytes);
    final pair = await noticeEd.newKeyPairFromSeed(seed);
    final pub = noticeId((await pair.extractPublicKey()).bytes);
    final repo = CRepo(project, {1: pub});
    final key = await NoticeSigningKey.load(noticeId(seed), 1, {1: pub});
    try {
      final load = await client.put(
          Uri.parse(
              'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'rules': {
              'files': [
                {
                  'name': 'firestore.rules',
                  'content': File(rulesPath).readAsStringSync()
                }
              ]
            }
          }));
      expect(load.statusCode, 200,
          reason: 'Local compile of staging-only Rules');
      Future<http.Response> commit(List<Map<String, dynamic>> writes,
              {String uid = 'admin', bool owner = false}) =>
          client.post(Uri.parse('$root:commit'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization':
                    owner ? 'Bearer owner' : 'Bearer ${userToken(project, uid)}'
              },
              body: jsonEncode({'writes': writes}));
      Map<String, dynamic> doc(
              String collection, String id, Map<String, dynamic> data) =>
          repo.create(collection, id, data);
      expect(
          (await commit([
            {
              'update': {'name': '$db/documents/admins/admin', 'fields': {}},
              'currentDocument': {'exists': false}
            }
          ], owner: true))
              .statusCode,
          200);
      if (seedProductionNoticeGate) {
        expect(
            (await commit([
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/admin_deployment_policies/production-notice',
                  'fields': {
                    'enabled': {'booleanValue': true},
                    'schemaVersion': {'integerValue': '1'},
                    'approvalId': {'stringValue': 'prod-notice-localtest'},
                    'expiresAt': {
                      'timestampValue': DateTime.now()
                          .toUtc()
                          .add(const Duration(hours: 3))
                          .toIso8601String()
                    }
                  }
                }
              }
            ], owner: true))
                .statusCode,
            200);
      }
      final expiry = DateTime.now().toUtc().add(const Duration(hours: 2));
      Future<List<Map<String, dynamic>>> make(String text,
              {String? replaces, List<Map<String, dynamic>> ds = const []}) =>
          composeNotices(
              repo: repo,
              key: key,
              level: 2,
              content: text,
              expiry: expiry,
              targeted: ds.isNotEmpty,
              devices: ds,
              uids: ds.isNotEmpty ? ['resident'] : [],
              handles: ds.map((d) => d['reporterHandle'] as String).toList(),
              replaces: replaces,
              publicKeys: repo.publicKeys);
      List<Map<String, dynamic>> writes(List<Map<String, dynamic>> ns) => [
            for (final n in ns) ...[
              doc('admin_notices', n['id'], {
                'wire': n['wire'],
                'expiresAt': n['record']['expiresAt'],
                'createdBy': 'admin'
              }),
              doc('admin_notice_records', n['id'],
                  Map<String, dynamic>.from(n['record']))
            ]
          ];
      Future<void> absent(String id) async {
        expect(await repo.request('GET', '/admin_notices/$id', missing: true),
            null);
        expect(
            await repo.request('GET', '/admin_notice_records/$id',
                missing: true),
            null);
      }

      var checks = 0;
      final original = await make('C 正常成對公告');
      await repo.publish(original);
      await repo.publish(original);
      checks += 2;
      for (final which in [
        'wire',
        'record',
        'mismatchedId',
        'author',
        'expiry',
        'kind',
        'level',
        'content',
        'issuedAt',
        'resident'
      ]) {
        final n = await make('C 負向測試 $which');
        var w = writes(n);
        if (which == 'wire') w = [w.first];
        if (which == 'record') w = [w.last];
        if (which == 'mismatchedId') {
          w.last['update']['name'] =
              '$db/documents/admin_notice_records/${newNoticeId()}';
        }
        if (which == 'author') {
          w.last['update']['fields']['createdBy'] = noticeValue('resident');
        }
        if (which == 'expiry') {
          w.last['update']['fields']['expiresAt'] =
              noticeValue(expiry.add(const Duration(minutes: 1)));
        }
        if (which == 'kind') {
          w.last['update']['fields']['kind'] = noticeValue('targeted');
        }
        if (which == 'level') {
          w.last['update']['fields']['level'] = noticeValue('urgent');
        }
        if (which == 'content') {
          w.last['update']['fields']['content'] = noticeValue('不同明文');
        }
        if (which == 'issuedAt') {
          w.last['update']['fields']['issuedAt'] = noticeValue(
              (n.single['record']['issuedAt'] as DateTime)
                  .subtract(const Duration(seconds: 1)));
        }
        final res =
            await commit(w, uid: which == 'resident' ? 'resident' : 'admin');
        expect(res.statusCode, 403, reason: which);
        await absent(n.single['id']);
        checks++;
      }
      final orphan = await make('C 本機仿舊 orphan，不是雲端資料');
      expect(
          (await commit([writes(orphan).first], owner: true)).statusCode, 200);
      expect((await commit([writes(orphan).last])).statusCode, 403);
      checks++;
      final replace = await make('C 正常更正', replaces: original.single['id']);
      expect((await commit(writes(replace))).statusCode, 403,
          reason: 'guard missing');
      await repo.publish(replace, replaced: [original.single['id']]);
      await repo.publish(replace, replaced: [original.single['id']]);
      checks += 3;
      final duplicate = await make('C 重複更正', replaces: original.single['id']);
      await expectLater(
          repo.publish(duplicate, replaced: [original.single['id']]),
          throwsA(isA<NoticeError>()));
      await absent(duplicate.single['id']);
      checks++;
      final withdrawal = await make('', replaces: replace.single['id']);
      await repo.publish(withdrawal, replaced: [replace.single['id']]);
      checks++;
      final invalid = await make('不能撤回撤回', replaces: withdrawal.single['id']);
      await expectLater(
          repo.publish(invalid, replaced: [withdrawal.single['id']]),
          throwsA(isA<NoticeError>()));
      checks++;
      final devices = <Map<String, dynamic>>[];
      for (var i = 0; i < 6; i++) {
        final k = await noticeX.newKeyPairFromSeed(List.filled(32, 30 + i));
        devices.add({
          'uid': 'resident',
          'reporterHandle': 'aabbccddee0$i',
          'noticePublicKey':
              Uint8List.fromList((await k.extractPublicKey()).bytes)
        });
      }
      final targeted = await make('C 六台裝置', ds: devices);
      expect(targeted.length, 2);
      await repo.publish(targeted);
      checks++;
      final leaked = await make('不可公開定向內容', replaces: targeted.first['id']);
      await expectLater(repo.publish(leaked, replaced: [targeted.first['id']]),
          throwsA(isA<NoticeError>()));
      checks++;
      final corrected = await make('C 加密更正',
          replaces: targeted.first['id'],
          ds: List<Map<String, dynamic>>.from(
              targeted.first['record']['recipientDevices']));
      await repo.publish(corrected, replaced: [targeted.first['id']]);
      checks++;
      final another = await make('C 整批撤回', ds: devices);
      await repo.publish(another);
      final revoked = <Map<String, dynamic>>[];
      for (final n in another) {
        revoked.addAll(await make('', replaces: n['id']));
      }
      await repo.publish(revoked, replaced: [for (final n in another) n['id']]);
      checks++;
      final race = await make('C 並行原公告');
      await repo.publish(race);
      final ra = await make('C 並行更正', replaces: race.single['id']);
      final rb = await make('', replaces: race.single['id']);
      Future<bool> attempt(List<Map<String, dynamic>> n) async {
        try {
          await repo.publish(n, replaced: [race.single['id']]);
          return true;
        } on NoticeError catch (e) {
          expect(e.code, 'NOTICE_ALREADY_REPLACED');
          return false;
        }
      }

      final wins = await Future.wait([attempt(ra), attempt(rb)]);
      expect(wins.where((w) => w).length, 1);
      await absent((wins[0] ? rb : ra).single['id']);
      checks++;
      final rollback = await make('C 同批回滾');
      final invalidUpdate = {
        ...writes(original).first,
        'currentDocument': {'exists': true}
      };
      final fail = await commit([...writes(rollback), invalidUpdate]);
      expect(fail.statusCode, 403);
      await absent(rollback.single['id']);
      checks++;
      final badGuard = doc(
          'admin_notice_records/${orphan.single['id']}/replacements',
          'current', {
        'schemaVersion': 1,
        'replacementIds': [newNoticeId()],
        'batchId': newNoticeId(),
        'createdBy': 'admin'
      });
      expect((await commit([badGuard])).statusCode, 403);
      checks++;
      if (seedProductionNoticeGate) {
        final blocked = await make('local gate rejection');
        final gatePath =
            '$db/documents/admin_deployment_policies/production-notice';
        Future<void> setGate(bool enabled, DateTime expiry) async {
          expect(
              (await commit([
                {
                  'update': {
                    'name': gatePath,
                    'fields': {
                      'enabled': {'booleanValue': enabled},
                      'schemaVersion': {'integerValue': '1'},
                      'approvalId': {'stringValue': 'prod-notice-localtest'},
                      'expiresAt': {
                        'timestampValue': expiry.toUtc().toIso8601String()
                      }
                    }
                  }
                }
              ], owner: true))
                  .statusCode,
              200);
        }

        await setGate(
            false, DateTime.now().toUtc().add(const Duration(hours: 1)));
        expect((await commit(writes(blocked))).statusCode, 403);
        await absent(blocked.single['id']);
        await setGate(
            true, DateTime.now().toUtc().subtract(const Duration(seconds: 1)));
        expect((await commit(writes(blocked))).statusCode, 403);
        await absent(blocked.single['id']);
        expect(
            (await commit([
              {
                'update': {
                  'name': gatePath,
                  'fields': {
                    'enabled': {'booleanValue': true}
                  }
                }
              }
            ]))
                .statusCode,
            403);
        await setGate(
            true, DateTime.now().toUtc().add(const Duration(hours: 1)));
        expect((await commit(writes(blocked))).statusCode, 200);
        checks += 4;
      }
      print('STEP112C_RULES_CHECKS=$checks isolated=true cloud=false');
    } finally {
      key.clear();
      repo.close();
      client.close();
    }
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit isolated Emulator required'
          : false,
      timeout: const Timeout(Duration(minutes: 3)));
}

void main() => runNoticeRulesTests();
