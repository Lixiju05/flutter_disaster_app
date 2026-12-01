import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/helper_identity.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/mutual_aid_summary.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

void main() {
  test(
      'Android task labels, unknown/old values and nullable health DTO remain independent',
      () {
    expect(mutualAidStatusLabel({'taskStatus': 'waiting'}), '等待協助');
    expect(mutualAidStatusLabel({'taskStatus': 'accepted'}), '協助中');
    expect(mutualAidStatusLabel({'taskStatus': 'done'}), '協助完成');
    expect(mutualAidStatusLabel({'reportedTaskStatus': 'legacy'}),
        contains('未知互助狀態'));
    expect(mutualAidStatusLabel({}), '未提供互助進度');
    expect(
        mutualAidStatusLabel(
            {'taskStatus': 'waiting', 'taskStatusDefaulted': true}),
        '等待協助（舊版預設）');
    final h = CloudHealthReport({
      'uid': 'synthetic',
      'status': '未宣告',
      'sos': true,
      'latitude': null,
      'longitude': null
    });
    expect(h.hasCoordinates, false);
    expect(h.reportTime, null);
    expect(h.status, '未宣告');
  });
  testWidgets(
      'unresolved raw helper survives and source alone never grants profile lookup',
      (t) async {
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: HelperIdentity(aid: {
      'helperId': 'unresolved/identifier',
      'helperIdentifierType': 'unknown',
      'source': 'health_reports',
      'helperProfileAvailable': true
    }))));
    expect(find.textContaining('unresolved/identifier'), findsOneWidget);
    expect(find.textContaining('類型未確認'), findsOneWidget);
    expect(find.text('查看用戶資料'), findsNothing);
  });
  testWidgets(
      'same report mutual aid reads existing endpoint and does not mutate admin progress',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final types = <String>[];
    var state = 'accepted';
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      types.add(jsonDecode(r.body)['type']);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'handling': {'reportId': 'report', 'status': 'processing'},
              'mutualAid': {
                'reportId': 'report',
                'taskStatus': state,
                'helperUid': 'helper',
                'helperIdentifierType': 'firebase_uid'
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
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: MutualAidSummary(uid: 'resident', reportId: 'report'))));
    await t.pumpAndSettle();
    expect(find.text('社區互助：協助中'), findsOneWidget);
    state = 'done';
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: MutualAidSummary(
                key: ValueKey('done'), uid: 'resident', reportId: 'report'))));
    await t.pumpAndSettle();
    expect(find.textContaining('不代表管理端已結案'), findsOneWidget);
    expect(types, everyElement('getHealthReportHandling'));
  });
  testWidgets('stale different report is not presented as same event',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'handling': {'reportId': 'new-report'},
                'mutualAid': {'taskStatus': 'done', 'helperUid': 'someone'}
              }
            }),
            200)));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: MutualAidSummary(uid: 'resident', reportId: 'old-report'))));
    await t.pumpAndSettle();
    expect(find.textContaining('同事件互助資訊'), findsOneWidget);
    expect(find.textContaining('someone'), findsNothing);
  });
}
