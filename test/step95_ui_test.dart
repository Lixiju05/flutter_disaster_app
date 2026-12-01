import 'package:provider/provider.dart';
import 'package:flutter_disaster_app/admin_APP/screens/emergency_page.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewmodel.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/incident_map_layer.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/health_assistance.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/inventory_movement_dialog.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';

void main() {
  testWidgets('shelters remain visible and do not require injury status',
      (t) async {
    var selected = false;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterMap(
                options: const MapOptions(
                    initialCenter: LatLng(23.96, 120.96), initialZoom: 15),
                children: [
          IncidentMapLayer(events: const [], health: const [], shelters: const [
            {'name': '合成避難資料', 'latitude': 23.96, 'longitude': 120.96}
          ], onSos: (_) {}, onHealth: (_) {}, onShelter: (_) => selected = true)
        ]))));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.house_siding), findsOneWidget);
    await t.tap(find.byIcon(Icons.house_siding));
    await t.pumpAndSettle();
    expect(selected, true);
  });
  testWidgets(
      'withdrawn SOS card is never labelled pending and has no processing actions',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final event = {
      'sosEventId': 'e',
      'name': '合成已撤回',
      'reporterUid': 'u',
      'resident': {
        'state': 'withdrawn',
        'reportedAt': '2026-11-25T00:00:00Z',
        'location': null
      },
      'handling': {'status': 'pending', 'version': 0}
    };
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'events': [event],
                'nextPageToken': null
              }
            }),
            200,
            headers: {'content-type': 'application/json'})));
    final vm = EmergencyViewModel();
    addTearDown(() {
      vm.dispose();
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(MaterialApp(
        home: ChangeNotifierProvider.value(
            value: vm, child: const Scaffold(body: EmergencyPage()))));
    await t.pumpAndSettle();
    expect(find.text('已撤回'), findsNWidgets(2));
    await t.enterText(find.byType(TextField).first, 'e');
    await t.pumpAndSettle();
    expect(find.text('合成已撤回'), findsOneWidget);
    expect(find.text('開始處理'), findsNothing);
    expect(find.text('完成處理'), findsNothing);
    expect(find.text('0'), findsWidgets);
    expect(t.takeException(), null);
  });
  test('withdrawal is a view status; raw handling remains unchanged', () {
    final e = SosCase({
      'sosEventId': 'e',
      'reporterUid': 'u',
      'resident': {'state': 'withdrawn'},
      'handling': {'status': 'pending', 'version': 0}
    });
    expect(e.displayStatus, 'withdrawn');
    expect(e.status, 'pending');
    expect(
        healthEffectiveStatus({
          'healthStatus': '安全',
          'handling': {'status': 'pending'}
        }),
        'not_required');
    expect(
        healthEffectiveStatus({
          'healthStatus': '輕傷',
          'handling': {'status': 'processing'},
          'effectiveSource': 'health',
          'effectiveStatus': 'processing',
          'linkedSos': {
            'resident': {'state': 'withdrawn'}
          }
        }),
        'processing');
  });
  for (final sameUser in [true, false])
    testWidgets(
        'same UID and GPS alone never merge distinct source events $sameUser',
        (t) async {
      final e = SosCase({
        'sosEventId': 'e',
        'reporterUid': 'u',
        'name': '合成求救',
        'resident': {
          'state': 'active',
          'location': {'latitude': 23.96, 'longitude': 120.96}
        },
        'handling': {'status': 'pending', 'version': 0}
      });
      var selected = false;
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: FlutterMap(
                  options: const MapOptions(
                      initialCenter: LatLng(23.96, 120.96), initialZoom: 15),
                  children: [
            IncidentMapLayer(
                events: [
                  e
                ],
                health: [
                  {
                    'uid': sameUser ? 'u' : 'other',
                    'name': '合成傷患',
                    'status': '重傷',
                    'latitude': 23.96,
                    'longitude': 120.96
                  }
                ],
                shelters: [],
                onSos: (_) => selected = true,
                onHealth: (_) {},
                onShelter: (_) {})
          ]))));
      await t.pumpAndSettle();
      await t.tap(find.text('SOS'));
      await t.pumpAndSettle();
      expect(selected, false);
      expect(find.text('選擇附近的回報'), findsOneWidget);
      expect(find.text('合成求救'), findsOneWidget);
      expect(find.text('合成傷患'), findsOneWidget);
      await t.tap(find.text('合成求救'));
      await t.pumpAndSettle();
      expect(selected, true);
      expect(t.takeException(), null);
    });
  testWidgets('safe and withdrawn events do not become active map markers',
      (t) async {
    final e = SosCase({
      'sosEventId': 'e',
      'reporterUid': 'u',
      'resident': {
        'state': 'withdrawn',
        'location': {'latitude': 23.96, 'longitude': 120.96}
      },
      'handling': {'status': 'pending', 'version': 0}
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterMap(
                options: const MapOptions(
                    initialCenter: LatLng(23.96, 120.96), initialZoom: 15),
                children: [
          IncidentMapLayer(events: [
            e
          ], health: [
            {'uid': 'h', 'status': '安全', 'latitude': 23.96, 'longitude': 120.96}
          ], shelters: [], onSos: (_) {}, onHealth: (_) {}, onShelter: (_) {})
        ]))));
    await t.pumpAndSettle();
    expect(find.text('SOS'), findsNothing);
    expect(find.byIcon(Icons.local_hospital), findsNothing);
  });
  testWidgets('unissued request cannot invoke completion from the list',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final types = <String>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = jsonDecode(r.body);
      types.add(b['type']);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': [
              {
                'requestId': 'r',
                'userName': '合成用戶',
                'itemName': '水',
                'quantity': 3,
                'unit': '瓶',
                'status': 'pending',
                'handling': {'status': 'processing', 'version': 1},
                'issuance': {'issuedQty': 1, 'remainingQty': 2, 'version': 1}
              }
            ],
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
    await t.tap(find.text('完成處理'));
    await t.pumpAndSettle();
    expect(types.contains('completeSupplyRequestProcessing'), false);
    expect(t.takeException(), null);
  });
  testWidgets(
      'received pledges win over resident cancellation and are counted once',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': [
                {
                  'pledgeId': 'a',
                  'userName': '已收的合成用戶',
                  'itemName': '水',
                  'qty': 4,
                  'status': 'cancelled',
                  'receipt': {'status': 'received', 'receivedQty': 2}
                },
                {
                  'pledgeId': 'b',
                  'userName': '待收的合成用戶',
                  'itemName': '水',
                  'qty': 4,
                  'status': 'delivered',
                  'receipt': {'status': 'pending'}
                },
              ],
              'nextPageToken': null
            }),
            200,
            headers: {'content-type': 'application/json'})));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await t.pumpAndSettle();
    await t.tap(find.text('已收貨').first);
    await t.pumpAndSettle();
    expect(find.textContaining('已收的合成用戶'), findsOneWidget);
    expect(find.textContaining('待收的合成用戶'), findsNothing);
  });
  testWidgets(
      'movement history retains cursor and deduplicates overlapping rows',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    var calls = 0;
    Map row(String id, String time) => {
          'operationId': id,
          'createdAt': time,
          'type': 'issueInventory',
          'qty': -1
        };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      calls++;
      return http.Response(
          jsonEncode({
            'success': true,
            'data': calls == 1
                ? [row('b', '2026-11-25T02:00:00Z')]
                : [
                    row('b', '2026-11-25T02:00:00Z'),
                    row('a', '2026-11-25T01:00:00Z')
                  ],
            'nextPageToken': calls == 1 ? 'next' : null
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: InventoryMovementDialog(itemId: 'water', itemName: '合成水'))));
    await t.pumpAndSettle();
    await t.tap(find.text('載入較舊紀錄'));
    await t.pumpAndSettle();
    expect(find.text('2026/11/25 10:00:00'), findsOneWidget);
    expect(find.text('2026/11/25 09:00:00'), findsOneWidget);
    expect(calls, 2);
    expect(find.text('下一頁'), findsNothing);
  });
}
