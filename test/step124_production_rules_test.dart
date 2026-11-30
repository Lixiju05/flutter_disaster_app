import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'step112c_notice_rules_test.dart' as peer;
import 'step112d_python_notice_emulator_test.dart' as python;

const candidate = 'admin_server/docs/drafts/step124_production.rules.candidate';
void main() {
  peer.runNoticeRulesTests(rulesPath: candidate);
  python.runPythonNoticeTests(rulesPath: candidate);
  runSupplyRulesTests();
}

void runSupplyRulesTests({String rulesPath = candidate}) {
  test('candidate Rules protect stock and cancel/delete after physical receipt',
      () async {
    HttpOverrides.global = null;
    final project = 'demo-inv-${newNoticeId()}';
    final client = http.Client();
    final db = 'projects/$project/databases/(default)';
    final base = 'http://127.0.0.1:9099/v1/$db/documents';
    try {
      final load = await client.put(
          Uri.parse(
              'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
          headers: {'content-type': 'application/json'},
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
      Map field(Object? x) => x is int
          ? {'integerValue': '$x'}
          : x is bool
              ? {'booleanValue': x}
              : x is DateTime
                  ? {'timestampValue': x.toUtc().toIso8601String()}
                  : {'stringValue': x};
      Map doc(String path, Map<String, Object?> fields,
              {bool create = true, List<String>? mask}) =>
          {
            'update': {
              'name': '$db/documents/$path',
              'fields': {for (final e in fields.entries) e.key: field(e.value)}
            },
            if (create) 'currentDocument': {'exists': false},
            if (mask != null) 'updateMask': {'fieldPaths': mask}
          };
      Future<int> commit(List<Map> writes,
              {String actor = 'resident', bool owner = false}) async =>
          (await client.post(Uri.parse('$base:commit'),
                  headers: {
                    'content-type': 'application/json',
                    'Authorization':
                        'Bearer ${owner ? 'owner' : peer.userToken(project, actor)}'
                  },
                  body: jsonEncode({'writes': writes})))
              .statusCode;
      Map<String, Object?> pledge() => {
            'userId': 'resident',
            'userName': '合成居民',
            'itemId': 'item',
            'itemName': '水',
            'unit': '瓶',
            'qty': 5,
            'status': 'pledged',
            'pledgedAt': DateTime.now().toUtc()
          };
      expect(
          await commit([
            doc('admins/admin', {}),
            doc('supply_items/item', {
              'name': '水',
              'unit': '瓶',
              'category': '飲水',
              'inventoryQty': 10,
              'totalRequestedQty': 0,
              'totalPledgedQty': 0
            }),
            doc('supply_pledges/pending', pledge()),
            doc('supply_pledges/received', pledge())
          ], owner: true),
          200);
      expect(
          await commit([
            doc('supply_items/forged', {
              'name': '水',
              'unit': '瓶',
              'category': '飲水',
              'inventoryQty': 100,
              'totalRequestedQty': 0,
              'totalPledgedQty': 0
            })
          ]),
          403);
      expect(
          await commit([
            doc('supply_items/item', {'inventoryQty': 99},
                create: false, mask: ['inventoryQty'])
          ]),
          403);
      expect(
          await commit([
            doc('supply_items/item', {'inventoryQty': 99},
                create: false, mask: ['inventoryQty'])
          ], actor: 'admin'),
          403);
      expect(
          await commit([
            doc('supply_items/item', {'totalPledgedQty': 5},
                create: false, mask: ['totalPledgedQty'])
          ]),
          200);
      expect(
          await commit([
            doc('supply_pledges/pending', {'status': 'cancelled'},
                create: false, mask: ['status'])
          ]),
          200);
      expect(
          await commit([
            doc('supply_pledge_receipts/received', {'status': 'received'})
          ]),
          403);
      expect(
          await commit([
            doc('supply_pledge_receipts/received', {'status': 'received'}),
            doc('supply_items/item', {'inventoryQty': 15},
                create: false, mask: ['inventoryQty'])
          ], owner: true),
          200);
      expect(
          await commit([
            doc('supply_pledges/received', {'status': 'cancelled'},
                create: false, mask: ['status'])
          ]),
          403);
      expect(
          await commit([
            doc('supply_pledges/received', {'qty': 8},
                create: false, mask: ['qty'])
          ]),
          403);
      expect(
          await commit([
            {'delete': '$db/documents/supply_pledges/received'}
          ]),
          403);
      expect(await commit([doc('admins/escalation', {})]), 403);
      expect(
          await commit([
            doc('admin_deployment_policies/production-writer',
                {'enabled': true})
          ], actor: 'admin'),
          403);
      final read = await client.get(Uri.parse('$base/supply_items/item'),
          headers: {'Authorization': 'Bearer owner'});
      expect(jsonDecode(read.body)['fields']['inventoryQty']['integerValue'],
          '15');
    } finally {
      client.close();
    }
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit isolated Emulator required'
          : false,
      timeout: const Timeout(Duration(minutes: 2)));
}
