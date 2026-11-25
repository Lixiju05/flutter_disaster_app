import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_disaster_app/admin_APP/screens/notification_page.dart';

void main() {
  late AdminApiClient previous;
  setUp(() {
    previous = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic-id-token';
  });
  tearDown(() {
    AdminApiClient.shared = previous;
    AdminApiSession.token = null;
  });
  http.Response response(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
  testWidgets(
      'notification page consumes actual nested recipients/history and preserves publication semantics',
      (tester) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      expect(r.headers['Authorization'], 'Bearer synthetic-id-token');
      final b = jsonDecode(r.body) as Map;
      return response({
        'success': true,
        'data': b['type'] == 'getNotificationRecipients'
            ? {
                'recipients': [
                  {'uid': 'synthetic-user', 'name': '合成居民', 'area': '埔里鎮南門里'}
                ],
                'nextPageToken': null
              }
            : {
                'notifications': [
                  {
                    'messageId': 'synthetic-message',
                    'title': '社區提醒',
                    'body': '合成內容',
                    'audience': 'broadcast',
                    'status': 'published',
                    'createdAt': '2026-11-24T01:00:00Z',
                    'deliveryStatus': 'not_tracked',
                    'readStatus': 'not_tracked'
                  }
                ],
                'nextPageToken': null
              }
      });
    }));
    await tester.pumpWidget(const MaterialApp(home: NotificationPage()));
    await tester.pumpAndSettle();
    expect(find.text('合成居民'), findsWidgets);
    expect(tester.takeException(), null);
    await tester.tap(find.text('發送紀錄'));
    await tester.pumpAndSettle();
    expect(find.text('社區提醒'), findsWidgets);
    expect(find.textContaining('手機'), findsWidgets);
    expect(tester.takeException(), null);
  });
  testWidgets(
      'backend failure is visible and never rendered as successful publication',
      (tester) async {
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async => response(
            {'success': false, 'code': 'LOCAL_NOTIFICATION_CONFIGURATION'},
            503)));
    await tester.pumpWidget(const MaterialApp(home: NotificationPage()));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('LOCAL_NOTIFICATION_CONFIGURATION'), findsWidgets);
    expect(find.textContaining('已發布（'), findsNothing);
    expect(tester.takeException(), null);
  });
  testWidgets(
      'failed send retains request ID and expiry; success requires backend acknowledgement and fresh compose clears prior success',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sends = <Map<String, dynamic>>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = jsonDecode(r.body) as Map<String, dynamic>;
      if (b['type'] == 'sendNotification') {
        sends.add(b);
        return sends.length == 1
            ? response({'success': false, 'code': 'FIRESTORE_UNCONFIRMED'}, 503)
            : response({
                'success': true,
                'data': {'status': 'published'}
              });
      }
      return response({
        'success': true,
        'data': b['type'] == 'getNotificationRecipients'
            ? {'recipients': [], 'nextPageToken': null}
            : {'notifications': [], 'nextPageToken': null}
      });
    }));
    await tester.pumpWidget(const MaterialApp(home: NotificationPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全體廣播'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('填寫通知內容'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '合成公告');
    await tester.enterText(find.byType(TextField).at(1), '本機合成內容');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ElevatedButton, '發送通知'));
    await tester.tap(find.widgetWithText(ElevatedButton, '發送通知'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已發布（'), findsNothing);
    await tester.ensureVisible(find.text('重新送出'));
    await tester.tap(find.text('重新送出'));
    await tester.pumpAndSettle();
    expect(sends.length, 2);
    expect(sends[0], sends[1]);
    expect(find.textContaining('已發布（published）'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), '新的公告');
    await tester.pump();
    expect(find.textContaining('已發布（'), findsNothing);
    expect(tester.takeException(), null);
  });
}
