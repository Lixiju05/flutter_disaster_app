import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_disaster_app/admin_APP/screens/health_report_page.dart';

void main() {
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets(
        'health counts, unknown separate from SOS undeclared and long UID respect loaded-page scope at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final old = AdminApiClient.shared;
      AdminApiSession.token = 'synthetic';
      addTearDown(() {
        AdminApiClient.shared = old;
        AdminApiSession.token = null;
      });
      AdminApiClient.shared = AdminApiClient(
          client: MockClient((r) async => http.Response(
              jsonEncode({
                'success': true,
                'data': jsonDecode(r.body)['type'] == 'getMeshReports'
                    ? []
                    : {
                        'reports': [
                          for (final status in ['安全', '輕傷', '重傷', '未宣告'])
                            {
                              'uid': '${List.filled(100, 'x').join()}-$status',
                              'eventId': null,
                              'name': '合成居民$status',
                              'status': status,
                              'sos': false,
                              'latitude': null,
                              'longitude': null,
                              'reportTime': null
                            }
                        ],
                        'nextPageToken': null
                      }
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'})));
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: HealthReportPage(showSearch: true))));
      await tester.pumpAndSettle();
      expect(find.text('已載入傷患回報 2 筆'), findsOneWidget);
      expect(find.text('一般網路'), findsWidgets);
      expect(find.textContaining('非全庫'), findsOneWidget);
      expect(tester.takeException(), null);
      await tester.tap(find.text('狀態待確認 1 筆'));
      await tester.pumpAndSettle();
      expect(find.text('健康回報・資料待確認'), findsOneWidget);
      expect(find.textContaining('目前顯示 1 筆'), findsOneWidget);
      expect(find.text('合成居民未宣告'), findsOneWidget);
      expect(find.text('合成居民安全'), findsNothing);
      expect(tester.takeException(), null);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
