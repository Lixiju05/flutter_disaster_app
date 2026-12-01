import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/presentation_mode.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/admin_notice_panel.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/admin_list_style.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

void main() {
  test(
      'presentation is restricted to explicit demo 8094 to 8089; all cloud modes rejected',
      () {
    bool mode(
            {bool on = true,
            String page = 'http://127.0.0.1:8094',
            String api = 'http://127.0.0.1:8089',
            String project = 'demo-hucares-sos',
            bool cloud = false}) =>
        PresentationMode.permits(
            requested: on,
            page: Uri.parse(page),
            api: Uri.parse(api),
            project: project,
            cloud: cloud);
    expect(mode(), true);
    expect(mode(on: false), false);
    expect(mode(page: 'http://127.0.0.1:8091'), false);
    expect(mode(api: 'http://127.0.0.1:8087'), false);
    expect(mode(project: 'hucares-staging'), false);
    expect(mode(cloud: true), false);
    expect(mode(page: 'https://hucares-staging.web.app'), false);
  });
  test(
      'presentation copies only human labels, preserves identifiers/state/signature bytes and raw data',
      () {
    final raw = {
      'uid': 'device（合成）',
      'name': '邱奕辰（合成）',
      'phone': '09XX-00-16（示意）',
      'itemName': '合成纖維（測試）',
      'qty': 5,
      'status': 'pledged',
      'raw': {'name': '簽章原文（合成）'},
      'wire': [1, 2, 3],
      'content': '原公告（合成）',
      'description': '本機合成案例，未提供 GPS'
    };
    final shown = PresentationMode.response(raw, enabled: true) as Map;
    expect(shown['name'], '邱奕辰');
    expect(shown['phone'], '09XX-00-16');
    expect(shown['itemName'], '合成纖維');
    expect(shown['uid'], raw['uid']);
    expect(shown['status'], 'pledged');
    expect(shown['raw'], same(raw['raw']));
    expect(shown['wire'], same(raw['wire']));
    expect(shown['content'], raw['content']);
    expect(shown['description'], '未提供 GPS');
    expect(raw['name'], '邱奕辰（合成）');
    expect(PresentationMode.response(raw, enabled: false), same(raw));
  });
  testWidgets(
      'merged pledge cards and counts keep received precedence, source qty and deduplicated pages',
      (t) async {
    AdminApiSession.token = 'synthetic';
    addTearDown(() => AdminApiSession.token = null);
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    final rows = [
      for (final x in [
        ['p', 'pledged', 'pending'],
        ['d', 'delivered', 'pending'],
        ['r', 'cancelled', 'received'],
        ['c', 'cancelled', 'pending']
      ])
        {
          'pledgeId': x[0],
          'userId': 'u',
          'userName': '林予安',
          'itemName': '飲水',
          'qty': 5,
          'unit': '瓶',
          'status': x[1],
          'receipt': {
            'status': x[2],
            'version': x[2] == 'received' ? 1 : 0,
            'receivedQty': x[2] == 'received' ? 4 : null
          }
        }
    ];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final body = jsonDecode(r.body);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': body['type'] == 'getSupplyPledges' ? rows : [],
            if (body['type'] == 'getSupplyPledges') 'nextPageToken': 'page2'
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await t.pumpAndSettle();
    var counts = t.widget<AdminCountStrip>(find.byType(AdminCountStrip));
    expect(counts.labels.values, containsAll(['全部', '待收貨', '已收貨', '已取消']));
    expect(counts.labels.values, isNot(contains('承諾捐贈')));
    expect(counts.counts['awaiting_receipt'], 2);
    expect(counts.counts['received'], 1);
    expect(counts.counts['cancelled'], 1);
    expect(find.text('確認收貨'), findsNWidgets(2));
    await t.tap(find.text('載入下一頁'));
    await t.pumpAndSettle();
    counts = t.widget<AdminCountStrip>(find.byType(AdminCountStrip));
    expect(counts.counts['awaiting_receipt'], 2);
    expect(counts.counts['all'], 4);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
      'original notice selection precedes composer; exact UID prefill uses actual received quantity without publication',
      (t) async {
    final repo = NoticeRepository(
        client:
            MockClient((_) async => throw StateError('NO_AUTOMATIC_NETWORK')));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AdminNoticePanel(
                repository: repo,
                composeOnly: true,
                initialUids: const ['donor-uid'],
                initialNames: const {'donor-uid': '陳映蓉'},
                initialTitle: '捐贈收貨通知',
                initialContent: '已收到飲水共 4 瓶'))));
    await t.pumpAndSettle();
    expect(find.text('收件者：陳映蓉'), findsOneWidget);
    expect(find.text('已收到飲水共 4 瓶'), findsOneWidget);
    expect(find.text('回報代號及精確識別'), findsNothing);
    expect(find.textContaining('用戶 UID'), findsNothing);
    expect(
        t
            .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, '發送通知'))
            .onPressed,
        isNull);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
      'receipt followed by optional notice preselects exact donor, actual quantity; closing never repeats stock transaction',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    var received = false;
    final calls = <Map>[];
    Map<String, dynamic> row() => {
          'pledgeId': 'donation1',
          'userId': 'donor-exact',
          'userName': '同名居民',
          'itemName': '飲水',
          'qty': 5,
          'unit': '瓶',
          'status': 'pledged',
          'receipt': {
            'status': received ? 'received' : 'pending',
            'version': received ? 1 : 0,
            'receivedQty': received ? 4 : null
          }
        };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = jsonDecode(r.body) as Map;
      calls.add(b);
      Object data = [];
      if (b['type'] == 'getSupplyPledges') data = [row()];
      if (b['type'] == 'getSupplyPledgeById') data = row();
      if (b['type'] == 'confirmSupplyPledgeReceipt') {
        received = true;
        data = {'receivedQty': 4};
      }
      if (b['type'] == 'getFirebaseUserById') {
        expect(b['uid'], 'donor-exact');
        data = {'uid': 'donor-exact', 'name': '同名居民'};
      }
      return http.Response(jsonEncode({'success': true, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await t.pumpAndSettle();
    await t.tap(find.text('確認收貨'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '4');
    await t.tap(find.byType(CheckboxListTile));
    await t.pumpAndSettle();
    await t.tap(find.text('確認收貨並入庫'));
    await t.pumpAndSettle();
    expect(received, true);
    expect(find.text('收貨完成'), findsOneWidget);
    await t.tap(find.text('發送通知'));
    await t.pumpAndSettle();
    expect(find.text('收件者：同名居民'), findsOneWidget);
    expect(find.textContaining('飲水共 4 瓶'), findsOneWidget);
    expect(
        t
            .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, '發送通知'))
            .onPressed,
        isNull);
    await t.tap(find.byTooltip('關閉通知內容'));
    await t.pumpAndSettle();
    expect(received, true);
    expect(calls.where((b) => b['type'] == 'confirmSupplyPledgeReceipt'),
        hasLength(1));
    expect(find.text('確認收貨'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  test(
      'presentation name search reuses only unique source spelling; identity reset clears cache',
      () {
    PresentationMode.reset();
    PresentationMode.response({'uid': 'a', 'name': '林予安（合成）'}, enabled: true);
    final request = {
      'type': 'searchFirebaseUsers',
      'searchField': 'name',
      'keyword': '林予安'
    };
    expect(
        PresentationMode.request(request, enabled: true)['keyword'], '林予安（合成）');
    expect(PresentationMode.request(request, enabled: false), same(request));
    PresentationMode.response({'uid': 'b', 'name': '林予安'}, enabled: true);
    expect(PresentationMode.request(request, enabled: true), same(request),
        reason: 'ambiguous source spellings never guessed');
    PresentationMode.reset();
    expect(PresentationMode.request(request, enabled: true), same(request));
  });
}
