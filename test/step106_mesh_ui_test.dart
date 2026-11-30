import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/models/mesh_report.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/mesh_reports_panel.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;

Map<String, dynamic> row(
        {String time = '2026-11-26T00:00:00Z', String key = 'one'}) =>
    {
      'reporterHandle': 'aabbccddeeff',
      'snapshotKey': key,
      'uid': null,
      'uidVerified': false,
      'status': '重傷',
      'sos': true,
      'semanticValid': true,
      'requiresAssistance': true,
      'latitude': null,
      'longitude': null,
      'reportTime': time,
      'uploadedAt': time,
      'freshness': 'within_gateway_window',
      'warnings': <String>[],
      'gatewayUid': 'not-reporter',
      'signatureStatus': 'not_reverified',
      'identityStatus': 'unknown'
    };
void main() {
  test(
      'same Handle duplicates count once; older delayed page never replaces newer; new report stays distinct snapshot',
      () {
    final a = MeshReport(row(time: '2026-11-26T00:00:05Z'));
    final old = MeshReport(row());
    final merged = mergeMeshReports([a], [old, a]);
    expect(merged.length, 1);
    expect(merged.single.time, a.time);
    final next = MeshReport(row(time: '2026-11-26T00:00:06Z', key: 'two'));
    expect(mergeMeshReports(merged, [next]).single.key, 'two');
  });
  test(
      'same snapshot refresh replaces revoked registry evidence without rolling health back',
      () {
    final before = MeshReport({...row(), 'uid': 'old', 'uidVerified': true});
    final after = MeshReport({
      ...row(),
      'uid': null,
      'uidVerified': false,
      'identityStatus': 'ambiguous'
    });
    expect(
        mergeMeshReports([before], [after]).single.data['uidVerified'], false);
  });
  test('UID alone never hides mesh marker; exact verified ADR0010 match only',
      () {
    final d = row();
    d['uid'] = 'u';
    d['uidVerified'] = true;
    d['cloudRelation'] = 'same_report_adr0010';
    final cloud = {
      'uid': 'u',
      'reportTime': '2026-11-26T00:00:00.999Z',
      'status': '重傷',
      'sos': true,
      'latitude': null,
      'longitude': null
    };
    expect(meshMatchesVisibleCloud(MeshReport(d), cloud), true);
    expect(
        meshMatchesVisibleCloud(
            MeshReport(d), {...cloud, 'reportTime': '2026-11-26T00:00:01Z'}),
        false);
    d['uidVerified'] = false;
    expect(meshMatchesVisibleCloud(MeshReport(d), cloud), false);
  });
  for (final size in [
    const Size(1280, 720),
    const Size(1366, 768),
    const Size(1920, 1080)
  ]) {
    testWidgets(
        'anonymous no-GPS report stays visible, page dedup and read-only details $size',
        (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final previous = AdminApiClient.shared;
      AdminApiSession.token = 'synthetic';
      var page = 0;
      final types = <String>[];
      AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
        final d = jsonDecode(r.body);
        types.add(d['type']);
        if (d['type'] == 'getMeshReportByHandle')
          return http.Response(
              jsonEncode({'success': true, 'data': row()}), 200,
              headers: {'content-type': 'application/json'});
        page++;
        return http.Response(
            jsonEncode({
              'success': true,
              'data': [row()],
              'nextPageToken': page == 1 ? 'second' : null
            }),
            200,
            headers: {'content-type': 'application/json'});
      }));
      addTearDown(() {
        AdminApiClient.shared = previous;
        AdminApiSession.token = null;
      });
      await t.pumpWidget(
          const MaterialApp(home: Scaffold(body: MeshReportsPanel())));
      await t.pumpAndSettle();
      expect(find.textContaining('GPS 未提供'), findsOneWidget);
      await t.tap(find.text('載入下一頁（空頁仍可繼續）'));
      await t.pumpAndSettle();
      expect(find.textContaining('已載入 1 個Handle快照'), findsOneWidget);
      await t.tap(find.text('詳情'));
      await t.pumpAndSettle();
      expect(find.text('查看唯一登記對應用戶'), findsNothing);
      expect(find.text('開始處理'), findsOneWidget);
      expect(find.textContaining('尚未核准完整求救週期'), findsOneWidget);
      expect(find.text('離線通訊與傳輸資訊'), findsOneWidget);
      expect(find.textContaining('not-reporter'), findsNothing);
      await t.ensureVisible(find.text('離線通訊與傳輸資訊'));
      await t.tap(find.text('離線通訊與傳輸資訊'));
      await t.pumpAndSettle();
      expect(find.textContaining('not-reporter'), findsOneWidget);
      expect(t.takeException(), null);
      expect(
          types.every(
              (s) => ['getMeshReports', 'getMeshReportByHandle'].contains(s)),
          true);
    });
  }
  testWidgets(
      'mesh map only places valid GPS; marker selects exact source snapshot',
      (t) async {
    final known = MeshReport({
      ...row(),
      'latitude': 23.9520711,
      'longitude': 120.927849,
      'signatureStatus': 'signature_verified'
    });
    final absent = MeshReport({...row(), 'reporterHandle': '112233445566'});
    MeshReport? selected;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterMap(
                options: const MapOptions(
                    initialCenter: LatLng(23.9520711, 120.927849),
                    initialZoom: 14),
                children: [
          MeshMapLayer(reports: [known, absent], onSelect: (r) => selected = r)
        ]))));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.sos), findsOneWidget);
    await t.tap(find.byIcon(Icons.sos));
    await t.pumpAndSettle();
    expect(selected?.handle, known.handle);
    expect(t.takeException(), null);
  });
  test('management progress requires matching verified report/key fingerprint',
      () {
    final current = MeshReport({...row(), 'handlingSnapshotKey': 'signed-one'});
    final wrong = MeshReport({
      ...row(),
      'handlingSnapshotKey': 'signed-two',
      'handling': {'status': 'completed'}
    });
    expect(attachVerifiedMeshHandling(current, [wrong]).data['handling'], null);
    final correct = MeshReport({
      ...row(),
      'handlingSnapshotKey': 'signed-one',
      'handling': {'status': 'completed'}
    });
    expect(
        attachVerifiedMeshHandling(current, [correct]).activeAdministrativeSos,
        false);
    expect(
        attachVerifiedMeshHandling(MeshReport(row()), [correct])
            .data['handling'],
        null);
  });
  testWidgets(
      'completed offline rescue keeps injury marker without an active SOS icon',
      (t) async {
    final report = MeshReport({
      ...row(),
      'signatureStatus': 'signature_verified',
      'latitude': 23.95,
      'longitude': 120.92,
      'handling': {'status': 'completed'}
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterMap(
                options: const MapOptions(
                    initialCenter: LatLng(23.95, 120.92), initialZoom: 14),
                children: [
          MeshMapLayer(reports: [report], onSelect: (_) {})
        ]))));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.sos), findsNothing);
    expect(find.byIcon(Icons.medical_services), findsOneWidget);
    expect(report.data['status'], '重傷');
    expect(report.sos, true);
    expect(t.takeException(), null);
  });
  testWidgets('query error preserved, not empty success', (t) async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((_) async => http.Response(
            jsonEncode({'success': false, 'code': 'MESH_INDEX_REQUIRED'}), 503,
            headers: {'content-type': 'application/json'})));
    addTearDown(() {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    });
    await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: MeshReportsPanel())));
    await t.pumpAndSettle();
    expect(find.textContaining('先前資料可能過期'), findsOneWidget);
  });
}
