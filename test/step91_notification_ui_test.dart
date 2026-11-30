import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/screens/notification_page.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

NoticeRepository notice() => NoticeRepository(
    live: false,
    verifyAdmin: () async {},
    tokenProvider: () => 'synthetic',
    uidProvider: () => 'admin',
    client: MockClient((r) async => http.Response(
        r.method == 'GET' ? '{}' : '[]', 200,
        headers: {'content-type': 'application/json'})));
void main() {
  setUp(() => AdminApiSession.token = 'synthetic-only');
  tearDown(() => AdminApiSession.token = null);
  testWidgets(
      'legacy notifications are readable and cannot publish unsigned messages',
      (t) async {
    final old = AdminApiClient.shared;
    final calls = <String>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      calls.add(jsonDecode(r.body)['type']);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'notifications': [
                {
                  'title': '社區提醒',
                  'body': '合成內容',
                  'createdAt': '2026-11-24T01:00:00Z'
                }
              ],
              'nextPageToken': null
            }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(() => AdminApiClient.shared = old);
    await t.pumpWidget(
        MaterialApp(home: NotificationPage(noticeRepository: notice())));
    await t.pumpAndSettle();
    await t.tap(find.text('發送紀錄'));
    await t.pumpAndSettle();
    await t.tap(find.text('簽章通知'));
    await t.pumpAndSettle();
    await t.tap(find.text('舊版通知（非簽章）').last);
    await t.pumpAndSettle();
    expect(find.text('社區提醒'), findsOneWidget);
    expect(find.textContaining('只提供查閱'), findsOneWidget);
    expect(calls, contains('getSentNotifications'));
    expect(calls, isNot(contains('sendNotification')));
    expect(t.takeException(), null);
  });
  testWidgets('legacy read errors remain errors, not empty success', (t) async {
    final old = AdminApiClient.shared;
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => http.Response(
            jsonEncode({'success': false, 'code': 'SYNTHETIC_FAILURE'}), 503,
            headers: {'content-type': 'application/json'})));
    addTearDown(() => AdminApiClient.shared = old);
    await t.pumpWidget(
        MaterialApp(home: NotificationPage(noticeRepository: notice())));
    await t.pumpAndSettle();
    await t.tap(find.text('發送紀錄'));
    await t.pumpAndSettle();
    await t.tap(find.text('簽章通知'));
    await t.pumpAndSettle();
    await t.tap(find.text('舊版通知（非簽章）').last);
    await t.pumpAndSettle();
    expect(find.textContaining('舊版通知紀錄讀取失敗'), findsOneWidget);
    expect(find.text('目前沒有舊版通知紀錄'), findsNothing);
  });
}
