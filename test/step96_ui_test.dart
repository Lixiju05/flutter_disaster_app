import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/helper_identity.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/rescue_confirmation_dialog.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/health_assistance.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

void main() {
  testWidgets('helper shows UID not name; exact profile lookup only',
      (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    Map? command;
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      command = jsonDecode(r.body);
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'uid': 'helper-uid',
              'name': '合成用戶',
              'phone': '09XX-00-00',
              'area': '埔里示意'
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
            body: HelperIdentity(aid: {
      'helperUid': 'helper-uid',
      'helperName': '不可顯示姓名',
      'helperIdentifierType': 'firebase_uid',
      'helperProfileAvailable': true
    }))));
    expect(find.textContaining('不可顯示姓名'), findsNothing);
    expect(find.textContaining('協助者 UID：helper-uid'), findsOneWidget);
    await t.tap(find.text('查看用戶資料'));
    await t.pumpAndSettle();
    expect(command?['uid'], 'helper-uid');
    expect(command?['type'], 'getFirebaseUserById');
    expect(find.text('UID：helper-uid'), findsOneWidget);
  });
  testWidgets('unknown helper identifier is not labelled Firebase UID',
      (t) async {
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: HelperIdentity(aid: {
      'helperUid': 'anonymous-handle',
      'helperIdentifierType': 'unknown'
    }))));
    expect(find.textContaining('類型未確認'), findsOneWidget);
    expect(find.text('查看用戶資料'), findsNothing);
  });
  testWidgets(
      'confirmation requires method and other explanation; returns audit note',
      (t) async {
    Map? result;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (c) => TextButton(
                    onPressed: () async {
                      result = await confirmRescueCompletion(c);
                    },
                    child: const Text('結案'))))));
    await t.tap(find.text('結案'));
    await t.pumpAndSettle();
    expect(
        t
            .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, '確認完成'))
            .onPressed,
        isNull);
    await t.tap(find.byType(DropdownButtonFormField<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('其他確認方式').last);
    await t.pumpAndSettle();
    expect(
        t
            .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, '確認完成'))
            .onPressed,
        isNull);
    await t.enterText(find.byType(TextField), '合成現場確認');
    await t.pumpAndSettle();
    await t.tap(find.text('確認完成'));
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 400));
    expect(result?['confirmationMethod'], 'other');
    expect(result?['note'], contains('合成現場確認'));
    expect(t.takeException(), null);
  });
  test('safe with an unfinished exact event does not imply completion', () {
    expect(
        healthEffectiveStatus({
          'healthStatus': '安全',
          'effectiveStatus': 'processing',
          'effectiveSource': 'health',
          'handling': {'status': 'processing'}
        }),
        'processing');
  });
}
