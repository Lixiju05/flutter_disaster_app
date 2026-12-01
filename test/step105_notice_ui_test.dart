import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/admin_notice_panel.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

void main() {
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets('notice form UTF8 byte count and no overflow $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final repo = NoticeRepository(
          live: false,
          verifyAdmin: () async {},
          tokenProvider: () => 'synthetic',
          uidProvider: () => 'admin',
          client: MockClient((r) async => http.Response(
              jsonEncode(r.method == 'GET' ? {'fields': {}} : []), 200,
              headers: {'content-type': 'application/json'})));
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: AdminNoticePanel(repository: repo))));
      await t.pumpAndSettle();
      expect(find.text('訊息通知'), findsOneWidget);
      expect(find.text('發送紀錄'), findsOneWidget);
      expect(find.text('回報代號及精確識別'), findsNothing);
      expect(find.text('通知內容'), findsNothing);
      await t.tap(find.text('全體廣播'));
      await t.pumpAndSettle();
      await t.tap(find.text('填寫通知內容'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, '中' * 100);
      await t.pumpAndSettle();
      expect(find.text('300/300 UTF-8 bytes'), findsOneWidget);
      expect(
          t
              .widget<ElevatedButton>(
                  find.widgetWithText(ElevatedButton, '發送通知'))
              .onPressed,
          null);
      if (const bool.fromEnvironment('ADMIN_LIVE_READONLY')) {
        await t.ensureVisible(find.text('安全簽章設定'));
        await t.tap(find.text('安全簽章設定'));
        await t.pumpAndSettle();
        final picker = find.ancestor(
            of: find.text('選取私鑰（僅本頁記憶體）'),
            matching: find.byType(OutlinedButton));
        expect(t.widget<OutlinedButton>(picker).onPressed, null);
        expect(find.textContaining('唯讀環境'), findsOneWidget);
      }
      expect(t.takeException(), null);
    });
  }
}
