import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/admin_APP/screens/supply_page.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;

void main() {
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets(
        'readonly inventory hides create, disables intake/issue and preserves history $size',
        (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final old = AdminApiClient.shared;
      AdminApiSession.token = 'synthetic-unit-token';
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(jsonDecode(r.body)['type'], 'getInventory');
        return http.Response(
            jsonEncode({
              'success': true,
              'data': [
                {
                  'itemId': 'synthetic-item',
                  'name': '合成測試物資',
                  'category': '飲水',
                  'unit': '瓶',
                  'stockQty': 5,
                  'availableQty': 5
                }
              ],
              'nextPageToken': null
            }),
            200,
            headers: {'content-type': 'application/json'});
      });
      AdminApiClient.shared = AdminApiClient(client: client);
      addTearDown(() {
        AdminApiClient.shared = old;
        AdminApiSession.token = null;
        client.close();
      });
      await t.pumpWidget(const MaterialApp(home: SupplyPage()));
      await t.pumpAndSettle();
      expect(find.text('合成測試物資'), findsOneWidget);
      expect(find.text('新增物資'), findsNothing);
      for (final label in ['補貨', '確認出庫']) {
        final button = find.descendant(
            of: find.byTooltip(label), matching: find.byType(InkWell));
        expect(t.widget<InkWell>(button).onTap, isNull);
      }
      expect(
          t
              .widget<InkWell>(find.descendant(
                  of: find.byTooltip('庫存異動紀錄'), matching: find.byType(InkWell)))
              .onTap,
          isNotNull);
      expect(calls, 1);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    }, skip: !ApiConfig.businessWritesDisabled);
  }
}
