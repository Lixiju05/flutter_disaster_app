import 'package:flutter_disaster_app/admin_APP/screens/gov_shelter_service.dart';
import 'package:flutter_disaster_app/admin_APP/screens/health_report_page.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/community_summary.dart';
import 'package:flutter_disaster_app/admin_APP/screens/user_management_page.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';

void main() {
  test('unknown GPS is never invented or marked valid', () {
    for (final p in [
      [null, null],
      [0, 0],
      [91, 120],
      [23, 181],
      [double.nan, 120]
    ]) {
      expect(validCommunityGps(p[0], p[1]), false);
    }
    expect(validCommunityGps(23.962, 120.96), true);
  });
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets('community overview honest totals and quick links at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var clicked = 0;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: CommunitySummary(
                  data: {
            'statisticsStatus': 'ok',
            'activeCounts': {'pending': 4, 'processing': 2},
            'overview': {
              'metrics': {
                'registeredResidents': 18,
                'injuredResidents': 8,
                'pendingSupplyRequests': 7,
                'pendingPledgeReceipts': 4
              },
              'healthCounts': {
                'safe': 6,
                'injured': 5,
                'critical': 3,
                'unknown': 4
              },
              'errors': {},
              'readTime': '2026-11-24T00:00:00Z'
            }
          },
                  onHealth: () {
                    clicked++;
                  },
                  onSos: () {},
                  onSupply: () {}))));
      expect(find.text('安全：6'), findsOneWidget);
      expect(find.text('待確認收貨：4'), findsOneWidget);
      await tester.tap(find.text('輕傷：5'));
      expect(clicked, 1);
      expect(tester.takeException(), null);
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: CommunitySummary(data: {
        'overview': {
          'metrics': {},
          'errors': {'health': 'UNAVAILABLE'}
        }
      }, onHealth: () {}, onSos: () {}, onSupply: () {}))));
      expect(find.text('安全：未確認'), findsOneWidget);
      expect(find.textContaining('無法確認'), findsOneWidget);
      expect(find.text('安全：0'), findsNothing);
    });
  }
  testWidgets(
      'user contact is supplied by API; embedded rescue view hides duplicate user heading',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    AdminApiSession.token = 'synthetic';
    final previous = AdminApiClient.shared;
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'users': [
                  {
                    'uid': 'u1',
                    'name': '合成居民',
                    'phone': '09XX-00-01（示意）',
                    'area': '埔里鎮南門里',
                    'registeredAt': null
                  }
                ],
                'nextPageToken': null
              }
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'})));
    try {
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: UserManagementPage(embedded: true))));
      await tester.pumpAndSettle();
      expect(find.text('09XX-00-01（示意）'), findsOneWidget);
      expect(find.text('未提供／未授權'), findsNothing);
      expect(find.text('USER MANAGEMENT'), findsNothing);
      expect(tester.takeException(), null);
      await tester.pumpWidget(const SizedBox());
    } finally {
      AdminApiClient.shared = previous;
      AdminApiSession.token = null;
    }
  });
  test(
      'expired identity and revoked admin role clear session and require login',
      () async {
    SharedPreferences.setMockInitialValues({});
    for (final status in [401, 403]) {
      final session = AdminSession();
      AdminApiSession.token = 'synthetic';
      final api = AdminApiClient(
          session: session,
          client: MockClient((r) async => http.Response(
              jsonEncode({
                'success': false,
                'code': status == 401 ? 'EXPIRED' : 'FIREBASE_ADMIN_REQUIRED'
              }),
              status)));
      await expectLater(api.post({'type': 'getFirebaseUsers'}),
          throwsA(isA<AdminApiError>()));
      expect(session.signedIn, false);
      expect(session.authNotice, contains('重新登入'));
    }
  });
  testWidgets(
      'health detail scrolls with long UID and displays API contact source without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    AdminApiSession.token = 'synthetic';
    final previous = AdminApiClient.shared;
    final report = {
      'uid': List.filled(100, 'u').join(),
      'name': '合成居民',
      'status': '重傷',
      'sos': true,
      'latitude': null,
      'longitude': null,
      'reportTime': null,
      'description': List.filled(30, '合成說明').join()
    };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final type = (jsonDecode(r.body) as Map)['type'];
      return http.Response(
          jsonEncode({
            'success': true,
            'data': type == 'getFirebaseHealthReports'
                ? {
                    'reports': [report],
                    'nextPageToken': null
                  }
                : type == 'getFirebaseHealthReportById'
                    ? report
                    : {
                        'uid': report['uid'],
                        'phone': '09XX-00-01（示意）',
                        'emergencyContactName': '合成家屬',
                        'emergencyContactPhone': '09XX-88-01（示意）',
                        'bloodType': '合成A型',
                        'medicalInfo': '合成過敏資訊'
                      }
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    try {
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: HealthReportPage(showSearch: true))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('詳情'));
      await tester.pumpAndSettle();
      expect(find.text('09XX-00-01（示意）'), findsOneWidget);
      expect(find.textContaining('聯絡資訊為用戶最新填寫資料'), findsOneWidget);
      expect(tester.takeException(), null);
      await tester.pumpWidget(const SizedBox());
    } finally {
      AdminApiClient.shared = previous;
      AdminApiSession.token = null;
    }
  });
  testWidgets(
      'resident detail contact and medical source sections remain bounded',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    AdminApiSession.token = 'synthetic';
    final previous = AdminApiClient.shared;
    final profile = {
      'uid': 'u1',
      'name': '合成居民',
      'phone': '09XX-00-01（示意）',
      'emergencyContactName': '合成家屬',
      'emergencyContactPhone': '09XX-88-01（示意）',
      'area': '埔里鎮',
      'rescueHealth': {'phone': '09XX-00-01（示意）', 'medicalInfo': '合成過敏示例'},
      'residentSummary': {
        'health': {'status': '重傷'},
        'sosEvents': [
          {
            'sosEventId': 'event-a',
            'residentState': 'withdrawn',
            'handlingStatus': 'processing'
          }
        ],
        'supplyRequests': []
      }
    };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = jsonDecode(r.body) as Map;
      if (b['type'] == 'getFirebaseUserById') expect(b['includeCases'], true);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': b['type'] == 'getFirebaseUsers'
                ? {
                    'users': [profile],
                    'nextPageToken': null
                  }
                : profile
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    try {
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: UserManagementPage(embedded: true))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('詳情'));
      await tester.pumpAndSettle();
      expect(find.text('合成家屬'), findsWidgets);
      expect(find.textContaining('處理：處理中'), findsOneWidget);
      expect(tester.takeException(), null);
      await tester.pumpWidget(const SizedBox());
    } finally {
      AdminApiClient.shared = previous;
      AdminApiSession.token = null;
    }
  });
  test(
      'shelter adapter preserves source and parses configured coordinates without invented defaults',
      () {
    final good = GovShelterService.normalize(
        {'名稱': '測試來源場所', '緯度': '23.96', '經度': '120.96'});
    expect(good['latitude'], 23.96);
    expect(good['source'], 'configured_government_data');
    final missing = GovShelterService.normalize({'name': '座標缺漏'});
    expect(missing['latitude'], null);
    expect(missing['longitude'], null);
    expect(missing['locationStatus'], 'unknown');
  });
}
