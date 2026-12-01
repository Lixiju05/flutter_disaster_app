import 'dart:convert';
import 'package:flutter_disaster_app/admin_APP/widgets/disaster_info_panel.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/taiwan_time.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/incident_map_layer.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/health_assistance.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

void main() {
  test('Taiwan UTC, offsets and local legacy have one display instant', () {
    expect(taiwanTime('2026-11-24T00:01:02Z'), '2026/11/24 08:01:02');
    expect(taiwanTime('2026-11-24T08:01:02+08:00'), '2026/11/24 08:01:02');
    expect(taiwanTime('2026-11-24 08:01:02'), '2026/11/24 08:01:02');
    expect(
        taiwanTime(DateTime.utc(2026, 11, 24, 0, 1, 2)), '2026/11/24 08:01:02');
    expect(taiwanTime({'timestampValue': '2026-11-24T00:01:02Z'}),
        '2026/11/24 08:01:02');
    expect(taiwanTime(null), '未提供');
    expect(taiwanTime('bad'), '未提供');
  });
  for (final size in [
    const Size(360, 640),
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets('overlapping markers select reports without changing GPS $size',
        (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      Map<String, dynamic>? chosen;
      final event = SosCase({
        'sosEventId': 'e',
        'reporterUid': 'u',
        'name': '合成 SOS',
        'resident': {
          'state': 'active',
          'location': {'latitude': 23.9625, 'longitude': 120.9615}
        },
        'handling': {'status': 'pending', 'version': 0}
      });
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: FlutterMap(
                  options: const MapOptions(
                      initialCenter: LatLng(23.9625, 120.9615),
                      initialZoom: 15),
                  children: [
            IncidentMapLayer(
                events: [
                  event
                ],
                health: [
                  {
                    'uid': 'h',
                    'name': '合成傷患',
                    'status': '輕傷',
                    'latitude': 23.9625,
                    'longitude': 120.9615
                  },
                  {
                    'uid': 'unknown',
                    'name': '無GPS',
                    'latitude': null,
                    'longitude': null
                  }
                ],
                shelters: [],
                onSos: (_) {},
                onHealth: (h) => chosen = h,
                onShelter: (_) {})
          ]))));
      await t.pumpAndSettle();
      expect(find.text('SOS'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      await t.tap(find.text('SOS'));
      await t.pumpAndSettle();
      expect(find.text('選擇附近的回報'), findsOneWidget);
      await t.tap(find.text('合成傷患'));
      await t.pumpAndSettle();
      expect(chosen?['uid'], 'h');
      expect(chosen?['latitude'], 23.9625);
      expect(t.takeException(), null);
    });
  }
  testWidgets(
      'health handling uses revision and stable request; source health separate',
      (t) async {
    final old = AdminApiClient.shared;
    var status = 'pending';
    var version = 0;
    final commands = <Map>[];
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        baseUrl: 'http://local.invalid',
        client: MockClient((r) async {
          final b = jsonDecode(r.body) as Map;
          Object data;
          if (b['type'] == 'getHealthReportHandling')
            data = {
              'handling': {
                'status': status,
                'version': version,
                'reportRevision': 'r'
              },
              'healthStatus': '輕傷',
              'linkedSos': null,
              'mutualAid': {
                'taskStatus': 'accepted',
                'helperUid': 'synthetic-helper',
                'helperIdentifierType': 'firebase_uid',
                'source': 'health_reports'
              }
            };
          else if (b['type'] == 'getHealthReportActions')
            data = {'actions': [], 'nextPageToken': null};
          else {
            commands.add(b);
            status = b['type'] == 'startHealthReportProcessing'
                ? 'processing'
                : 'completed';
            version++;
            data = {'status': status};
          }
          return http.Response(jsonEncode({'success': true, 'data': data}), 200,
              headers: {'content-type': 'application/json'});
        }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: HealthAssistance(uid: 'u')))));
    await t.pumpAndSettle();
    expect(find.textContaining('協助者 UID：synthetic-helper'), findsOneWidget);
    await t.tap(find.text('開始處理'));
    await t.pumpAndSettle();
    await t.tap(find.text('完成處理'));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButtonFormField<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('已電話聯繫確認').last);
    await t.pumpAndSettle();
    await t.tap(find.text('確認完成'));
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(commands.length, 2);
    expect(commands.last['confirmationMethod'], 'phone');
    expect(commands.first['reportRevision'], 'r');
    expect(commands.last['expectedVersion'], 1);
    expect(find.text('已完成'), findsOneWidget);
  });
  testWidgets('request-linked issue dialog and refreshed issued total',
      (t) async {
    t.view.physicalSize = const Size(1500, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    var issued = 0;
    Map? command;
    Map row() => {
          'requestId': 'r1',
          'userName': '合成申請者',
          'itemId': 'water',
          'itemName': '飲水',
          'unit': '瓶',
          'quantity': 3,
          'status': 'pending',
          'handling': {'status': 'processing', 'version': 1},
          'issuance': {
            'issuedQty': issued,
            'remainingQty': 3 - issued,
            'version': issued == 0 ? 0 : 1
          }
        };
    AdminApiClient.shared = AdminApiClient(
        baseUrl: 'http://local.invalid',
        client: MockClient((r) async {
          final b = jsonDecode(r.body) as Map;
          if (b['type'] == 'issueInventory') {
            command = b;
            issued = 2;
          }
          return http.Response(
              jsonEncode({
                'success': true,
                'data':
                    b['type'] == 'getSupplyRequestDetails' ? [row()] : row(),
                'nextPageToken': null
              }),
              200,
              headers: {'content-type': 'application/json'});
        }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: CloudSupplyPanel())));
    await t.pumpAndSettle();
    await t.tap(find.text('確認出庫'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '2');
    await t.pumpAndSettle();
    await t.tap(find.text('確認出庫').last);
    await t.pumpAndSettle();
    expect(command?['requestId'], 'r1');
    expect(command?['expectedIssueVersion'], 0);
    expect(find.text('累計出庫：2 瓶'), findsOneWidget);
    expect(find.text('剩餘需求：1 瓶'), findsOneWidget);
    expect(t.takeException(), null);
  });
  testWidgets(
      'rescue overview health summary is read-only and never duplicates processing controls',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final calls = <String>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = jsonDecode(r.body) as Map;
      calls.add(b['type']);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': b['type'] == 'getHealthReportActions'
                ? {'actions': [], 'nextPageToken': null}
                : {
                    'handling': {
                      'status': 'processing',
                      'version': 1,
                      'reportRevision': 'r'
                    },
                    'healthStatus': '輕傷',
                    'linkedSos': null,
                    'mutualAid': null
                  }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: HealthAssistance(uid: 'u', readOnly: true))));
    await t.pumpAndSettle();
    expect(find.text('處理中'), findsOneWidget);
    expect(find.text('完成處理'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(calls.every((c) => c.startsWith('get')), true);
  });
  testWidgets(
      'shelter selection changes information tab without inventing capacity',
      (t) async {
    Widget panel(Map<String, dynamic>? shelter) => MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 430,
                height: 600,
                child: DisasterInfoPanel(
                    key: const ValueKey('pane'),
                    events: const [],
                    dashboard: null,
                    onSelect: (_) {},
                    onViewAll: () {},
                    shelter: shelter))));
    await t.pumpWidget(panel(null));
    await t.tap(find.text('健康狀況'));
    await t.pumpAndSettle();
    expect(find.textContaining('點選醫療十字'), findsOneWidget);
    await t.pumpWidget(panel({'name': '合成場所（僅Widget測試）', 'address': '模擬地址'}));
    await t.pumpAndSettle();
    expect(find.text('合成場所（僅Widget測試）'), findsOneWidget);
    expect(find.textContaining('開放狀態未確認'), findsOneWidget);
    expect(t.takeException(), null);
  });
}
