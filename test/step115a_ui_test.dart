import 'package:flutter_disaster_app/admin_APP/screens/user_management_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:flutter_disaster_app/admin_APP/screens/emergency_page.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewmodel.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/mesh_reports_panel.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/models/mesh_report.dart';
import 'package:flutter_disaster_app/core/models/resident_profile_view.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/notice_recipients.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

Map<String, dynamic> mesh() => {
      'reporterHandle': '115c00000001',
      'semanticValid': true,
      'signatureStatus': 'signature_verified',
      'identityStatus': 'signed_packet_unique_registry',
      'uidVerified': true,
      'uid': 'resident',
      'reporterProfile': {'name': '林予安（合成）'},
      'sos': true
    };
void main() {
  setUp(() => AdminApiSession.token = 'synthetic-only');
  tearDown(() => AdminApiSession.token = null);
  test(
      'one shared identity rule; forged/conflicting names never become display names',
      () {
    final d = mesh();
    expect(MeshReport(d).displayName, '林予安（合成）');
    for (final bad in [
      {'uidVerified': false},
      {'signingKeyConflict': true},
      {'signatureStatus': 'invalid'},
      {'semanticValid': false},
      {'identityStatus': 'ambiguous'}
    ]) {
      expect(MeshReport({...d, ...bad}).displayName, '未識別用戶');
    }
  });
  test('no GPS, stale or unknown identity are separate from signature failure',
      () {
    final r = MeshReport({
      ...mesh(),
      'uidVerified': false,
      'latitude': null,
      'freshness': 'stale'
    });
    expect(r.abnormal, false);
    expect(r.hasGps, false);
    expect(r.displayName, '未識別用戶');
    expect(
        MeshReport({
          ...mesh(),
          'hasAnnouncement': false,
          'signatureStatus': 'missing_invalid_or_unsupported_wire'
        }).validationLabel,
        '待驗證');
    expect(
        MeshReport({...mesh(), 'signatureStatus': 'invalid_signature'})
            .validationLabel,
        '驗證失敗');
  });
  test(
      'unknown proof stays pending; unsupported payload is not signature failure',
      () {
    expect(
        MeshReport({...mesh(), 'signatureStatus': 'not_reverified'})
            .validationLabel,
        '待驗證');
    expect(
        MeshReport({...mesh(), 'signatureStatus': 'future_unknown_result'})
            .validationLabel,
        '待驗證');
    expect(
        MeshReport(
                {...mesh(), 'signatureStatus': 'payload_version_unsupported'})
            .validationLabel,
        '格式或版本不支援');
    expect(
        MeshReport({...mesh(), 'signatureStatus': 'payload_location_invalid'})
            .validationReason,
        '原封包座標超出合法範圍');
  });
  testWidgets('reliable name mapping preserves original Handle search',
      (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final api = AdminApiClient(client: MockClient((r) async {
      final type = jsonDecode(r.body)['type'];
      return http.Response(
          jsonEncode({
            'success': true,
            'data': type == 'getSosEvents'
                ? {'events': <Object>[]}
                : type == 'getMeshReports'
                    ? [mesh()]
                    : <String, dynamic>{}
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    final vm = EmergencyViewModel(api: api);
    await t.pumpWidget(ChangeNotifierProvider.value(
        value: vm,
        child: const MaterialApp(home: Scaffold(body: EmergencyPage()))));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '115c00000001');
    await t.pumpAndSettle();
    expect(find.text('林予安（合成）'), findsOneWidget);
    expect(find.textContaining('找不到符合'), findsNothing);
    expect(t.takeException(), null);
    await t.pumpWidget(const SizedBox());
    vm.dispose();
  });
  testWidgets('abnormal viewer excludes valid anonymous no-GPS reports',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': [
                mesh(),
                {
                  ...mesh(),
                  'reporterHandle': '115c00000004',
                  'signatureStatus': 'invalid_signature'
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json'})));
    addTearDown(() => AdminApiClient.shared = old);
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: MeshReportsPanel(abnormalOnly: true))));
    await t.pumpAndSettle();
    expect(find.textContaining('115c00000001'), findsNothing);
    expect(find.textContaining('115c00000004'), findsOneWidget);
    expect(find.textContaining('驗證失敗'), findsOneWidget);
  });
  test(
      'profile empty values do not overwrite report; conflicts remain explicit and immutable',
      () {
    final original = <String, dynamic>{
      'phone': '',
      'bloodType': 'A',
      'emergencyContactPhone': '09XX-222',
      'rescueHealth': {
        'phone': '09XX-111',
        'bloodType': 'B',
        'emergencyContactPhone': '09XX-333',
        'medicalInfo': '合成病史'
      }
    };
    final r = consolidatedResidentProfile(original);
    expect(r['phone'], '09XX-111');
    expect(r['bloodType'], 'A');
    expect((r['profileDifferences'] as Map).keys,
        containsAll(['bloodType', 'emergencyContactPhone']));
    expect(r['emergencyContactPhone'], '09XX-222');
    expect(original['phone'], '');
  });
  testWidgets(
      'fresh authorized user detail consolidates report and conflict cards',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final old = AdminApiClient.shared;
    final detail = <String, dynamic>{
      'uid': 'synthetic-user',
      'name': '合成居民',
      'bloodType': 'A',
      'phone': '',
      'emergencyContactName': '合成家人',
      'rescueHealth': {
        'bloodType': 'B',
        'phone': '09XX-TEST',
        'medicalInfo': '合成病史'
      }
    };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final type = jsonDecode(r.body)['type'];
      return http.Response(
          jsonEncode({
            'success': true,
            'data': type == 'getFirebaseUserById'
                ? detail
                : {
                    'users': [
                      {'uid': 'synthetic-user', 'name': '合成居民'}
                    ]
                  }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() => AdminApiClient.shared = old);
    await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: UserManagementPage())));
    await t.pumpAndSettle();
    await t.tap(find.text('詳情'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('醫療資訊'), findsOneWidget);
    expect(find.text('緊急聯絡人'), findsOneWidget);
    expect(find.text('部分登記與健康回報資料不同'), findsOneWidget);
    expect(find.text('09XX-TEST'), findsOneWidget);
    expect(find.text('救援健康資料（敏感回報）'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('same-name recipients are selected by exact UID and show area',
      (t) async {
    final old = AdminApiClient.shared;
    final queries = <Map>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      queries.add(jsonDecode(r.body) as Map);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'users': [
                {'uid': 'one', 'name': '林予安', 'area': '南門里'},
                {'uid': 'two', 'name': '林予安', 'area': '北門里'}
              ],
              'nextPageToken': null
            }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() => AdminApiClient.shared = old);
    Set<String> chosen = {};
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(
                builder: (c, set) => NoticeRecipients(
                    selected: chosen,
                    onChanged: (v) => set(() => chosen = v))))));
    await t.pumpAndSettle();
    expect(find.textContaining('南門里'), findsOneWidget);
    await t.tap(find.byType(CheckboxListTile).at(1));
    await t.pumpAndSettle();
    expect(chosen, {'two'});
    await t.enterText(find.byType(TextField).first, '林予安');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(queries.last['type'], 'searchFirebaseUsers');
    expect(queries.last['searchField'], 'name');
  });
  for (final status in ['pledged', 'delivered', 'cancelled']) {
    testWidgets(
        'pledge receipt button allows administrator physical receipt of pledged or delivered: $status',
        (t) async {
      final old = AdminApiClient.shared;
      AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
        final type = jsonDecode(r.body)['type'];
        return http.Response(
            jsonEncode({
              'success': true,
              'data': type == 'getSupplyPledges'
                  ? [
                      {
                        'pledgeId': 'p',
                        'userName': '合成捐贈者',
                        'itemName': '合成水',
                        'qty': 5,
                        'unit': '瓶',
                        'status': status,
                        'receipt': {'status': 'pending', 'version': 0}
                      }
                    ]
                  : <Object>[]
            }),
            200,
            headers: {'content-type': 'application/json'});
      }));
      addTearDown(() => AdminApiClient.shared = old);
      await t.pumpWidget(const MaterialApp(
          home: Scaffold(body: CloudSupplyPanel(pledges: true))));
      await t.pumpAndSettle();
      expect(
          find.text('確認收貨'),
          {'pledged', 'delivered'}.contains(status)
              ? findsOneWidget
              : findsNothing);
      expect(find.textContaining('原登記：'), findsNothing);
      expect(t.takeException(), null);
    });
  }
  testWidgets(
      'pledged physical receipt requires explicit on-site confirmation and preserves source',
      (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final old = AdminApiClient.shared;
    final commands = <Map<String, dynamic>>[];
    var received = false;
    final original = <String, dynamic>{
      'pledgeId': 'p',
      'userName': '合成捐贈者',
      'itemName': '合成水',
      'qty': 5,
      'unit': '瓶',
      'status': 'pledged'
    };
    Map<String, dynamic> row() => {
          ...original,
          'receipt': {
            'status': received ? 'received' : 'pending',
            'version': received ? 1 : 0,
            'receivedQty': received ? 2 : null
          }
        };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final input = Map<String, dynamic>.from(jsonDecode(r.body));
      final type = input['type'];
      Object data = <Object>[];
      if (type == 'getSupplyPledges') data = [row()];
      if (type == 'getSupplyPledgeById') data = row();
      if (type == 'confirmSupplyPledgeReceipt') {
        commands.add(input);
        received = true;
        data = {'receivedQty': 2, 'residentStatus': 'pledged'};
      }
      return http.Response(jsonEncode({'success': true, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() => AdminApiClient.shared = old);
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await t.pumpAndSettle();
    await t.tap(find.text('確認收貨'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '2');
    await t.pumpAndSettle();
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '確認收貨並入庫'))
            .onPressed,
        isNull);
    expect(commands, isEmpty);
    await t.tap(find.byType(CheckboxListTile));
    await t.pumpAndSettle();
    expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '確認收貨並入庫'))
            .onPressed,
        isNotNull);
    await t.tap(find.text('確認收貨並入庫'));
    await t.pumpAndSettle();
    expect(find.text('收貨完成'), findsOneWidget);
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    expect(commands, hasLength(1));
    expect(commands.single['receivedQty'], 2);
    expect(commands.single['expectedVersion'], 0);
    expect(commands.single['clientRequestId'], isNotEmpty);
    expect(commands.single.containsKey('status'), false);
    expect(original['status'], 'pledged');
    expect(find.text('確認收貨'), findsNothing);
    expect(find.text('已收貨'), findsWidgets);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
