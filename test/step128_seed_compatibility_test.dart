// REST simulation of the reviewed Android initializer; not an Android plugin/UI test.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'step112c_notice_rules_test.dart' as peer;
import 'step112d_python_notice_emulator_test.dart' as python;

void main() {
  python.runPythonNoticeTests(
      rulesPath: 'admin_server/docs/drafts/step126_notice.rules.candidate',
      seedProductionNoticeGate: true);
  group('Android main Seed flow reproduced against isolated Emulator Rules',
      () {
    late http.Client client;
    late String project, base;
    Map fields(Map<String, Object?> m) => {
          for (final e in m.entries)
            e.key: e.value is int
                ? {'integerValue': '${e.value}'}
                : e.value is DateTime
                    ? {
                        'timestampValue':
                            (e.value as DateTime).toUtc().toIso8601String()
                      }
                    : {'stringValue': e.value}
        };
    Map write(String path, Map<String, Object?> data) => {
          'update': {
            'name': '$base/$path'.replaceFirst('http://127.0.0.1:9099/v1/', ''),
            'fields': fields(data)
          }
        };
    Future<http.Response> commit(List<Map> writes, {bool owner = false}) =>
        client.post(Uri.parse('$base:commit'),
            headers: {
              'content-type': 'application/json',
              'Authorization':
                  'Bearer ${owner ? 'owner' : peer.userToken(project, 'resident')}'
            },
            body: jsonEncode({'writes': writes}));
    Future<List> query({bool seedCheck = false}) async {
      final r = await client.post(Uri.parse('$base:runQuery'),
          headers: {
            'content-type': 'application/json',
            'Authorization': 'Bearer ${peer.userToken(project, 'resident')}'
          },
          body: jsonEncode({
            'structuredQuery': {
              'from': [
                {'collectionId': 'supply_items'}
              ],
              if (seedCheck) 'limit': 1,
              if (!seedCheck)
                'orderBy': [
                  {
                    'field': {'fieldPath': 'category'},
                    'direction': 'ASCENDING'
                  }
                ]
            }
          }));
      expect(r.statusCode, 200);
      return (jsonDecode(r.body) as List)
          .where((r) => r['document'] != null)
          .map((r) => r['document'])
          .toList();
    }

    Map<String, Object?> item(int i) => {
          'name': '合成品項$i',
          'unit': '份',
          'category': '合成分類',
          'inventoryQty': 10,
          'totalRequestedQty': 0,
          'totalPledgedQty': 0
        };
    setUp(() async {
      HttpOverrides.global = null;
      client = http.Client();
      project = 'demo-s128-${DateTime.now().microsecondsSinceEpoch}';
      base =
          'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents';
      final r = await client.put(
          Uri.parse(
              'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'rules': {
              'files': [
                {
                  'name': 'firestore.rules',
                  'content': File(
                          'admin_server/docs/drafts/step125_business.rules.candidate')
                      .readAsStringSync()
                }
              ]
            }
          }));
      expect(r.statusCode, 200);
    });
    tearDown(() => client.close());
    test(
        'empty catalog Seed denied atomically, catch continues to readable empty catalog',
        () async {
      var caught = false, listenerReached = false;
      try {
        if ((await query(seedCheck: true)).isEmpty) {
          final r = await commit([
            for (var i = 0; i < 18; i++) write('supply_items/item$i', item(i))
          ]);
          if (r.statusCode == 403) throw StateError('permission-denied');
          fail('Resident Seed must not create stock');
        }
      } catch (e) {
        caught = true;
      }
      final loaded = await query();
      listenerReached = true;
      expect(caught, true);
      expect(listenerReached, true);
      expect(loaded, isEmpty);
    });
    test(
        '18 existing items skip Seed; resident request and pledge preserve inventory',
        () async {
      expect(
          (await commit([
            for (var i = 0; i < 18; i++) write('supply_items/item$i', item(i))
          ], owner: true))
              .statusCode,
          200);
      var seedAttempted = false;
      if ((await query(seedCheck: true)).isEmpty) seedAttempted = true;
      expect(seedAttempted, false);
      expect((await query()).length, 18);
      for (final pledge in [false, true]) {
        final r = await commit([
          write(
              '${pledge ? 'supply_pledges' : 'supply_requests'}/case${pledge ? 1 : 0}',
              {
                'userId': 'resident',
                'userName': '合成居民',
                'itemId': 'item0',
                'itemName': '合成品項0',
                'unit': '份',
                pledge ? 'qty' : 'quantity': 2,
                'status': pledge ? 'pledged' : 'pending',
                pledge ? 'pledgedAt' : 'createdAt': DateTime.now().toUtc()
              }),
          {
            'update': {
              'name':
                  'projects/$project/databases/(default)/documents/supply_items/item0',
              'fields': {}
            },
            'updateMask': {'fieldPaths': []},
            'updateTransforms': [
              {
                'fieldPath': pledge ? 'totalPledgedQty' : 'totalRequestedQty',
                'increment': {'integerValue': '2'}
              }
            ]
          }
        ]);
        expect(r.statusCode, 200);
      }
      final loaded = await query();
      final current = (loaded.singleWhere((r) => r['name'].endsWith('/item0'))
          as Map)['fields'];
      expect(current['inventoryQty']['integerValue'], '10');
      expect(current['totalRequestedQty']['integerValue'], '2');
      expect(current['totalPledgedQty']['integerValue'], '2');
    });
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit local Emulator required'
          : false);
}
