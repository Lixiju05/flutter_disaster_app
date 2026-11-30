import 'dart:convert';
import 'package:flutter_disaster_app/admin_APP/screens/supply_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;
import 'package:flutter_disaster_app/admin_APP/widgets/mesh_supply_panel.dart';

Map<String, dynamic> row(String id,
        {String key = 'request/peer/exchange', int qty = 3}) =>
    {
      'packetId': id,
      'dedupKey': key,
      'action': 'request',
      'quantity': qty,
      'unit': '瓶',
      'itemId': 'water',
      'itemName': '合成水',
      'originPeerId': 'peer',
      'exchangeId': 'exchange',
      'gatewayUid': 'uploader-not-owner',
      'onlineMatch': 'not_found',
      'onlineRecord': null,
      'createdAt': null,
      'uploadedAt': null,
      'dataQuality': <String>[]
    };
void main() {
  test(
      'loaded pages deduplicate packet IDs and exchange without summing quantity',
      () {
    final g = meshSupplyGroups([
      row('one'),
      row('two'),
      row('one'),
      row('three', key: 'offer/peer/other')
    ]);
    expect(g.length, 2);
    expect(g.first.length, 2);
    expect(meshSupplyConflict(g.first), false);
    expect(g.first.last['quantity'], 3);
    expect(meshSupplyConflict([row('one'), row('two', qty: 9)]), true);
  });
  testWidgets(
      'three tabs retain offline requests; refresh reads both sources, never pledge refresh',
      (t) async {
    t.view.physicalSize = const Size(1280, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final calls = <String>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      calls.add(jsonDecode(r.body)['type']);
      return http.Response(
          jsonEncode({'success': true, 'data': [], 'nextPageToken': null}), 200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(home: SupplyPage(initialTab: 1)));
    await t.pumpAndSettle();
    expect(find.text('離線登記'), findsNothing);
    final before = calls.where((x) => x == 'getMeshSupplyPackets').length;
    await t.tap(find.byTooltip('重新整理').first);
    await t.pumpAndSettle();
    expect(calls.where((x) => x == 'getMeshSupplyPackets').length, before + 1);
    expect(calls.where((x) => x == 'getSupplyPledges'), isEmpty);
    await t.pumpWidget(const SizedBox());
    expect(t.takeException(), null);
  });
  testWidgets(
      'bounded pagination, unknown owner and gateway stay separate; no writes or fake stock',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final calls = <Map>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final input = jsonDecode(r.body) as Map;
      calls.add(input);
      expect(r.headers['authorization'], 'Bearer synthetic');
      return http.Response(
          jsonEncode({
            'success': true,
            'data': [row(calls.length == 1 ? 'one' : 'two')],
            'nextPageToken': calls.length == 1 ? 'synthetic-page' : null
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t
        .pumpWidget(const MaterialApp(home: Scaffold(body: MeshSupplyPanel())));
    await t.pumpAndSettle();
    expect(find.textContaining('1 組登記／1 個封包'), findsOneWidget);
    await t.tap(find.text('載入下一頁'));
    await t.pumpAndSettle();
    expect(find.textContaining('1 組登記／2 個封包'), findsOneWidget);
    expect(calls.last['pageToken'], 'synthetic-page');
    await t.tap(find.text('詳情'));
    await t.pumpAndSettle();
    expect(find.textContaining('代傳者 UID：uploader-not-owner（不是需求者／捐贈者）'),
        findsOneWidget);
    expect(find.text('查看登記用戶'), findsNothing);
    expect(find.text('確認收貨'), findsNothing);
    expect(
        calls.every(
            (c) => c['type'] == 'getMeshSupplyPackets' && c['limit'] == 25),
        true);
    expect(t.takeException(), null);
  });
  testWidgets('error and empty distinguish failure from no records', (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    var fail = true;
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode(fail
                ? {
                    'success': false,
                    'code': 'SUPPLY_FIRESTORE_PERMISSION_DENIED'
                  }
                : {'success': true, 'data': [], 'nextPageToken': null}),
            fail ? 503 : 200,
            headers: {'content-type': 'application/json'})));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t
        .pumpWidget(const MaterialApp(home: Scaffold(body: MeshSupplyPanel())));
    await t.pumpAndSettle();
    expect(find.text('讀取失敗，請重新整理'), findsOneWidget);
    expect(find.textContaining('SUPPLY_FIRESTORE_PERMISSION_DENIED'),
        findsOneWidget);
    fail = false;
    await t.tap(find.byTooltip('重新整理'));
    await t.pumpAndSettle();
    expect(find.text('目前沒有離線物資資料'), findsOneWidget);
    expect(t.takeException(), null);
  });
}
