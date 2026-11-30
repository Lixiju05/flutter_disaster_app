import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:flutter_disaster_app/admin_APP/screens/emergency_page.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewmodel.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/mesh_handling.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/core/models/mesh_report.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';

Map<String, dynamic> mesh({bool verified = true}) => {
      'reporterHandle': 'abcdef123456',
      'snapshotKey': 'snapshot-one',
      'uidVerified': false,
      'semanticValid': true,
      'sos': true,
      'status': '重傷',
      'requiresAssistance': true,
      'signatureStatus': verified ? 'signature_verified' : 'invalid',
      'warnings': <String>[],
      'latitude': null,
      'longitude': null,
      'reportTime': '2026-11-29T01:00:00Z'
    };
http.Response ok(Object? data, {Object? next}) => http.Response(
    jsonEncode({'success': true, 'data': data, 'nextPageToken': next}), 200,
    headers: {'content-type': 'application/json'});
void main() {
  setUp(() => AdminApiSession.token = 'synthetic-only');
  tearDown(() => AdminApiSession.token = null);
  testWidgets('background refresh preserves the visible Mesh operation element',
      (t) async {
    t.view.physicalSize = const Size(1280, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    Completer<void>? gate;
    final api = AdminApiClient(client: MockClient((request) async {
      final type = jsonDecode(request.body)['type'];
      if (type == 'getSosEvents') {
        await gate?.future;
        return ok({'events': <Object>[]});
      }
      if (type == 'getMeshReports') return ok([mesh()]);
      return ok({});
    }));
    final vm = EmergencyViewModel(api: api);
    await t.pumpWidget(ChangeNotifierProvider.value(
        value: vm,
        child: const MaterialApp(home: Scaffold(body: EmergencyPage()))));
    await t.pumpAndSettle();
    final element = t.element(find.byType(MeshHandling));
    gate = Completer<void>();
    final loading = vm.loadEmergencies();
    await t.pump();
    expect(find.byType(MeshHandling), findsOneWidget);
    expect(t.element(find.byType(MeshHandling)), same(element));
    gate.complete();
    await loading;
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
    vm.dispose();
    api.transport.close();
  });
  test(
      'online and verified offline SOS share view model without UID/event fabrication',
      () async {
    final api = AdminApiClient(client: MockClient((request) async {
      final type = jsonDecode(request.body)['type'];
      if (type == 'getSosEvents')
        return ok({
          'events': [
            {
              'sosEventId': 'one',
              'reporterUid': 'same-uid',
              'resident': {'state': 'active'},
              'handling': {'status': 'pending', 'version': 0}
            }
          ]
        });
      if (type == 'getMeshReports')
        return ok([
          mesh(),
          {...mesh(verified: false), 'reporterHandle': '000000000000'}
        ]);
      return ok({'countsScope': 'collection'});
    }));
    final vm = EmergencyViewModel(api: api);
    await vm.loadEmergencies();
    expect(vm.emergencies.length, 2);
    final offline = vm.emergencies.singleWhere((e) => e.isMesh);
    expect(offline.sourceLabel, '離線中繼');
    expect(offline.hasCoordinates, false);
    expect(offline.data.containsKey('sosEventId'), false);
    expect(offline.userId, 'abcdef123456');
    expect(vm.meshReports.length, 2);
    vm.dispose();
    api.transport.close();
  });
  test(
      'exact health-report dual source retains provenance, never becomes a SOS event',
      () {
    final report = CloudHealthReport({
      'uid': 'resident',
      'meshSources': [mesh()]
    });
    expect(report.sourceLabel, '一般網路・離線中繼');
    expect(report.hasMeshSource, true);
    expect(report.data.containsKey('sosEventId'), false);
  });
  test('UI HTTP fan-out is bounded to three and never retries writes',
      () async {
    var active = 0, maximum = 0, calls = 0;
    final gate = Completer<void>();
    final api = AdminApiClient(client: MockClient((r) async {
      active++;
      calls++;
      if (active > maximum) maximum = active;
      await gate.future;
      active--;
      return ok({});
    }));
    final requests = List.generate(
        9,
        (_) => api.post({
              'type': 'getMeshReportHandling',
              'reporterHandle': 'abcdef123456'
            }));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(calls, 3);
    expect(maximum, 3);
    gate.complete();
    await Future.wait(requests);
    expect(calls, 9);
    api.transport.close();
  });
  testWidgets(
      'missing lifecycle shows disabled operation and reason, never hides it',
      (t) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: MeshHandling(report: MeshReport(mesh())))));
    expect(find.text('開始處理'), findsOneWidget);
    expect(find.textContaining('尚未核准完整求救週期'), findsOneWidget);
    await t.tap(find.text('開始處理'));
    await t.pump();
    expect(t.takeException(), null);
  });
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets(
        'offline supplies appear within existing request/pledge list $size',
        (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final previous = AdminApiClient.shared;
      AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
        if (jsonDecode(r.body)['type'] == 'getMeshSupplyPackets')
          return ok([
            {
              'packetId': 'packet-one',
              'dedupKey': 'request/exchange-one',
              'exchangeId': 'exchange-one',
              'action': 'request',
              'originPeerId': 'not-a-uid',
              'itemName': '合成飲水',
              'quantity': 2,
              'unit': '瓶',
              'dataQuality': <String>[],
            }
          ]);
        return ok(<Object>[]);
      }));
      addTearDown(() => AdminApiClient.shared = previous);
      await t.pumpWidget(
          const MaterialApp(home: Scaffold(body: CloudSupplyPanel())));
      await t.pumpAndSettle();
      expect(find.text('離線中繼'), findsOneWidget);
      expect(find.text('裝置 not-a-uid'), findsOneWidget);
      expect(find.text('確認出庫'), findsNothing);
      expect(find.text('待核對'), findsOneWidget);
      expect(t.takeException(), null);
    });
  }
}
