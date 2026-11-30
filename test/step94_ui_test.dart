import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/admin_list_style.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/health_assistance.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

void main() {
  for (final size in [
    const Size(360, 640),
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets('mascot dock never overlaps scroll content $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: AdminViewport(
                  mascot: const SizedBox(key: Key('mascot')),
                  content: ListView(children: [
                    const SizedBox(height: 1600),
                    TextButton(
                        key: const Key('last'),
                        onPressed: () {},
                        child: const Text('分頁'))
                  ])))));
      final before = t.getRect(find.byKey(const Key('mascot')));
      await t.drag(find.byType(ListView), const Offset(0, -1000));
      await t.pumpAndSettle();
      expect(t.getRect(find.byKey(const Key('mascot'))), before);
      expect(before.bottom, lessThanOrEqualTo(size.height));
      final content = t.getRect(find.byType(ListView));
      expect(content.bottom, lessThanOrEqualTo(before.top));
      expect(t.takeException(), null);
    });
  }
  for (final sample in [
    ('pending', '輕傷', false, false, '開始處理'),
    ('processing', '重傷', false, false, '完成處理'),
    ('completed', '輕傷', false, false, null),
    ('pending', '安全', false, false, null),
    ('pending', '輕傷', true, true, null),
    ('pending', '未宣告', true, false, '開始處理'),
  ]) {
    testWidgets('compact health action eligibility $sample', (t) async {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SizedBox(
                  width: 340,
                  child: HealthAssistance(
                      uid: 'synthetic',
                      compact: true,
                      onDetails: () {},
                      initialData: {
                        'healthStatus': sample.$2,
                        'handling': {'status': sample.$1, 'version': 0},
                        if (sample.$3)
                          'linkedSos': {
                            'sosEventId': 'event',
                            'resident': {
                              'state': sample.$4 ? 'withdrawn' : 'active'
                            },
                            'handling': {'status': sample.$1, 'version': 0}
                          },
                      })))));
      expect(find.text('詳情'), findsOneWidget);
      expect(find.text('開始處理'),
          sample.$5 == '開始處理' ? findsOneWidget : findsNothing);
      expect(find.text('完成處理'),
          sample.$5 == '完成處理' ? findsOneWidget : findsNothing);
      expect(t.takeException(), null);
    });
  }
  testWidgets(
      'compact linked health uses SOS version, retries same command and refreshes callback',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final commands = <Map>[];
    var status = 'pending';
    var version = 3;
    var changed = 0;
    final data = {
      'healthStatus': '輕傷',
      'handling': {'status': 'pending', 'version': 0},
      'linkedSos': {
        'sosEventId': 'event',
        'resident': {'state': 'active'},
        'handling': {'status': status, 'version': version}
      }
    };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final body = jsonDecode(r.body) as Map;
      if (body['type'] == 'startSosEventProcessing') {
        commands.add(body);
        if (commands.length == 1)
          return http.Response(
              jsonEncode({
                'success': false,
                'code': 'NETWORK_FAILURE',
                'message': '合成斷線'
              }),
              503);
        status = 'processing';
        version = 4;
      }
      return http.Response(
          jsonEncode({
            'success': true,
            'data': ['getHealthReportActions', 'getSosEventActions']
                    .contains(body['type'])
                ? {'actions': [], 'nextPageToken': null}
                : {
                    ...data,
                    'linkedSos': {
                      'sosEventId': 'event',
                      'resident': {'state': 'active'},
                      'handling': {'status': status, 'version': version}
                    }
                  }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: HealthAssistance(
                uid: 'synthetic',
                compact: true,
                initialData: Map<String, dynamic>.from(data),
                onDetails: () {},
                onChanged: () async {
                  changed++;
                }))));
    await t.pumpAndSettle();
    await t.tap(find.text('開始處理'));
    await t.pumpAndSettle();
    await t.tap(find.text('開始處理'));
    await t.pumpAndSettle();
    expect(commands.length, 2);
    expect(commands.first, commands.last);
    expect(commands.first['expectedVersion'], 3);
    expect(commands.first['sosEventId'], 'event');
    expect(commands.first.containsKey('reportRevision'), false);
    expect(changed, 1);
    expect(find.text('完成處理'), findsOneWidget);
    expect(t.takeException(), null);
  });
  testWidgets(
      'pledge cards retain quantity semantics and receipt action at narrow width',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': jsonDecode(r.body)['type'] == 'getMeshSupplyPackets'
                  ? []
                  : [
                      {
                        'pledgeId': 'p',
                        'userName': '虛構捐贈者',
                        'itemName': '飲水',
                        'qty': 3,
                        'unit': '瓶',
                        'status': 'delivered',
                        'receipt': {'status': 'pending', 'version': 0}
                      }
                    ],
              'nextPageToken':
                  jsonDecode(r.body)['type'] == 'getMeshSupplyPackets'
                      ? null
                      : 'next'
            }),
            200,
            headers: {'content-type': 'application/json'})));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await t.pumpAndSettle();
    expect(find.text('承諾數量：3 瓶'), findsOneWidget);
    expect(find.text('實收數量：0 瓶'), findsOneWidget);
    expect(find.text('確認收貨'), findsOneWidget);
    expect(find.text('載入下一頁'), findsOneWidget);
    expect(t.takeException(), null);
  });
}
