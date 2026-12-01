import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/main.dart';

void main() {
  testWidgets('app opens real admin login, not a fake logged-in dashboard',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('管理員登入'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text('指揮中心'), findsNothing);
    expect(find.textContaining('離線登入'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
