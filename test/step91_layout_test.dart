import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/responsive_sidebar.dart';

void main() {
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets('sidebar scroll and logout remain available at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var loggedOut = false;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SizedBox(
                  width: 244,
                  child: ResponsiveSidebar(
                      header:
                          const SizedBox(height: 190, child: Text('互CARES')),
                      menu: Column(
                          children: List.generate(
                              14,
                              (i) =>
                                  SizedBox(height: 58, child: Text('功能 $i')))),
                      footer: SizedBox(
                          height: 104,
                          child: TextButton(
                              onPressed: () {
                                loggedOut = true;
                              },
                              child: const Text('登出'))))))));
      expect(tester.takeException(), null);
      await tester.tap(find.text('登出'));
      expect(loggedOut, true);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -700));
      await tester.pump();
      expect(tester.takeException(), null);
    });
  }
}
