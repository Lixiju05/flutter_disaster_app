import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/reverse_geocoding_demo.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';

void main() {
  testWidgets(
      'isolated demo has no fixed password and sends only entered value',
      (t) async {
    final calls = <Map>[];
    await http.runWithClient(() async {
      await t.pumpWidget(const MaterialApp(home: GeocodingDemoPage()));
      await t.tap(find.byType(FilledButton).first);
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      final field = find.byType(TextField);
      expect(t.widget<TextField>(field).obscureText, true);
      await t.enterText(field, 'public-synthetic-unit-input');
      await t.tap(find.byType(FilledButton).first);
      await t.pumpAndSettle();
      expect(calls.single['password'], 'public-synthetic-unit-input');
      expect(t.widget<TextField>(field).controller!.text, isEmpty);
      await t.pumpWidget(const SizedBox());
      AdminApiSession.token = null;
    },
        () => MockClient((request) async {
              calls.add(jsonDecode(request.body) as Map);
              return http.Response(
                  jsonEncode(
                      {'success': true, 'token': 'synthetic-unit-token'}),
                  200);
            }));
  });
}
