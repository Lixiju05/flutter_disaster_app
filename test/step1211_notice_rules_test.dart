// Local User-Rules tests only; no cloud, formal key or real user data.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'step112c_notice_rules_test.dart' as local;
import 'step126_notice_rules_test.dart' as notice;
import 'step124_production_rules_test.dart' as supply;

void main() {
  notice.main();
  supply.runSupplyRulesTests(
      rulesPath: 'admin_server/docs/drafts/step126_notice.rules.candidate');
  test('closed or expired gate blocks raw Python pairs and replacement commits',
      () async {
    HttpOverrides.global = null;
    final project = 'demo-n11-${newNoticeId()}';
    final python = File('.dart_tool/step105_py/Scripts/python.exe');
    final process = await Process.run(
        python.existsSync() ? python.path : 'python',
        ['admin_server/tool/step112d_python_vectors.py', project]);
    expect(process.exitCode, 0);
    final vectors = jsonDecode(process.stdout as String) as Map;
    final client = http.Client();
    final db = 'projects/$project/databases/(default)';
    final root = 'http://127.0.0.1:9099/v1/$db/documents';
    Future<http.Response> commit(List writes, {bool owner = false}) =>
        client.post(Uri.parse('$root:commit'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': owner
                  ? 'Bearer owner'
                  : 'Bearer ${local.userToken(project, 'admin')}'
            },
            body: jsonEncode({'writes': writes}));
    Future<void> gate(bool enabled, DateTime expiry) async {
      expect(
          (await commit([
            {
              'update': {
                'name':
                    '$db/documents/admin_deployment_policies/production-notice',
                'fields': {
                  'schemaVersion': {'integerValue': '1'},
                  'enabled': {'booleanValue': enabled},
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

    Future<void> absent(String path) async {
      expect(
          (await client.get(Uri.parse('$root/$path'),
                  headers: {'Authorization': 'Bearer owner'}))
              .statusCode,
          404);
    }

    try {
      expect(
          (await client.put(
                  Uri.parse(
                      'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'rules': {
                      'files': [
                        {
                          'name': 'firestore.rules',
                          'content': File(
                                  'admin_server/docs/drafts/step126_notice.rules.candidate')
                              .readAsStringSync()
                        }
                      ]
                    }
                  })))
              .statusCode,
          200);
      expect(
          (await commit([
            {
              'update': {'name': '$db/documents/admins/admin', 'fields': {}}
            }
          ], owner: true))
              .statusCode,
          200);
      await gate(true, DateTime.now().toUtc().add(const Duration(hours: 1)));
      expect((await commit(vectors['plain'] as List)).statusCode, 200);
      await gate(false, DateTime.now().toUtc().add(const Duration(hours: 1)));
      for (final name in ['targeted', 'correctionLegacy', 'correction']) {
        expect((await commit(vectors[name] as List)).statusCode, 403,
            reason: name);
      }
      await absent('admin_notices/112d000000000004');
      await absent('admin_notice_records/112d000000000004');
      await absent('admin_notices/112d000000000002');
      await absent('admin_notice_records/112d000000000002');
      await absent(
          'admin_notice_records/112d000000000001/replacements/current');
      // Closing a gate preserves history/Gateway reads and owner receipt sync.
      expect(
          (await client.get(Uri.parse('$root/admin_notices/112d000000000001'),
                  headers: {
                'Authorization': 'Bearer ${local.userToken(project, 'admin')}'
              }))
              .statusCode,
          200);
      final receipt =
          '$db/documents/admin_notices/112d000000000001/receipts/resident';
      final receiptResponse = await client.post(Uri.parse('$root:commit'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${local.userToken(project, 'resident')}'
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name': receipt,
                  'fields': {
                    'deliveredAt': {
                      'timestampValue': DateTime.now().toUtc().toIso8601String()
                    },
                    'via': {'stringValue': 'firestore'}
                  }
                }
              }
            ]
          }));
      expect(receiptResponse.statusCode, 200);
      expect(
          (await client.get(
                  Uri.parse(
                      '$root/admin_notices/112d000000000001/receipts/resident'),
                  headers: {
                'Authorization': 'Bearer ${local.userToken(project, 'admin')}'
              }))
              .statusCode,
          200);
      expect(
          (await commit([
            {
              'update': {
                'name': receipt,
                'fields': {
                  'deliveredAt': {
                    'timestampValue': DateTime.now().toUtc().toIso8601String()
                  },
                  'via': {'stringValue': 'ble'}
                }
              }
            }
          ]))
              .statusCode,
          403,
          reason:
              'Even an admin cannot forge another UID receipt through User Rules');
      await gate(
          true, DateTime.now().toUtc().subtract(const Duration(seconds: 1)));
      expect((await commit(vectors['targeted'] as List)).statusCode, 403);
      expect((await commit(vectors['correction'] as List)).statusCode, 403);
      await gate(true, DateTime.now().toUtc().add(const Duration(hours: 1)));
      expect((await commit(vectors['correction'] as List)).statusCode, 200);
      await gate(false, DateTime.now().toUtc().add(const Duration(hours: 1)));
      expect((await commit(vectors['withdrawal'] as List)).statusCode, 403);
      await absent('admin_notices/112d000000000003');
      await absent('admin_notice_records/112d000000000003');
      await absent(
          'admin_notice_records/112d000000000002/replacements/current');
    } finally {
      client.close();
    }
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit isolated Emulator required'
          : false,
      timeout: const Timeout(Duration(minutes: 2)));
}
