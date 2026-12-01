// Local Emulator only. Frozen peer Python output and real Dart Repository race.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'step112c_notice_rules_test.dart' as c;

void runPythonNoticeTests(
    {String rulesPath =
        'admin_server/docs/drafts/step112c_staging.rules.example',
    bool seedProductionNoticeGate = false}) {
  test('Python pair/guard compatibility and Python versus Dart concurrency',
      () async {
    HttpOverrides.global = null;
    final project = 'demo-pyd-${newNoticeId()}';
    final cachedPython = File('.dart_tool/step105_py/Scripts/python.exe');
    final python = Platform.environment['CARES_TEST_PYTHON'] ??
        (cachedPython.existsSync()
            ? cachedPython.path
            : Platform.isWindows
                ? 'python'
                : 'python3');
    final p = await Process.run(
        python, ['admin_server/tool/step112d_python_vectors.py', project]);
    expect(p.exitCode, 0,
        reason: 'Frozen Python reference producer must execute');
    final vectors = jsonDecode(p.stdout as String) as Map;
    final client = http.Client();
    final repo = c.CRepo(project, {1: vectors['publicKey']});
    final root =
        'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents';
    Future<http.Response> commit(List w,
            {String uid = 'admin', bool owner = false}) =>
        client.post(Uri.parse('$root:commit'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization':
                  owner ? 'Bearer owner' : 'Bearer ${c.userToken(project, uid)}'
            },
            body: jsonEncode({'writes': w}));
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
      expect(load.statusCode, 200);
      expect(
          (await commit([
            {
              'update': {
                'name':
                    'projects/$project/databases/(default)/documents/admins/admin',
                'fields': {}
              },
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
      expect((await commit(vectors['plain'])).statusCode, 200);
      expect((await commit(vectors['targeted'])).statusCode, 200);
      expect((await commit(vectors['correctionLegacy'])).statusCode, 403,
          reason: 'Unmodified peer replacement lacks required lock');
      final seed =
          (await Sha256().hash(utf8.encode('PUBLIC STEP112D PYTHON TEST ONLY')))
              .bytes;
      final key = await NoticeSigningKey.load(
          noticeId(seed), 1, {1: vectors['publicKey']});
      final dart = await composeNotices(
          repo: repo,
          key: key,
          level: 1,
          content: 'Dart race',
          targeted: false,
          expiry: DateTime.now().toUtc().add(const Duration(hours: 2)),
          publicKeys: {1: vectors['publicKey']},
          replaces: '112d000000000001');
      Future<bool> dartWrite() async {
        try {
          await repo.publish(dart, replaced: ['112d000000000001']);
          return true;
        } on NoticeError {
          return false;
        }
      }

      final results = await Future.wait([
        commit(vectors['correction']).then((r) => r.statusCode == 200),
        dartWrite()
      ]);
      expect(results.where((v) => v).length, 1);
      if (results[0]) {
        expect((await commit(vectors['withdrawal'])).statusCode, 200);
        expect((await commit(vectors['withdrawal'])).statusCode, 403,
            reason:
                'Raw commit replay rejected create-only, wrapper must reconcile exact saved request');
      }
      expect(
          (await commit(vectors['targeted'], uid: 'resident')).statusCode, 403);
      final missingPair = [(vectors['plain'] as List).first];
      expect((await commit(missingPair)).statusCode, 403);
      key.clear();
    } finally {
      client.close();
      repo.client.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

void main() => runPythonNoticeTests();
