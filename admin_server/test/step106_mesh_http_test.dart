import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import '../bin/admin_server.dart' as api;
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'step106_mesh_reader_test.dart' show Source;

class DelayedSource extends Source {
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<MeshPage> list(int limit, String? token) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return super.list(limit, token);
  }
}

void main() {
  test(
    'real isolated HTTP auth and slow mesh read do not block independent service request, no SQLite',
    () async {
      final f = FirebaseAdminFixture(), source = DelayedSource();
      final service = FirestoreSupplyService(
        MemorySupplyStore(),
        f.auth(),
        readsEnabled: true,
        meshReadsEnabled: true,
        meshSource: source,
      );
      api.configuredAdminAuthMode = 'firebase';
      api.firebaseAdminAuth = service.auth;
      api.firestoreSupplyService = service;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serving = api.serveRequests(
        server,
        allowedTypes: {
          'getMeshReports',
          'getMeshReportByHandle',
          'getServiceStatus',
        },
      );
      final client = http.Client();
      final url = Uri.parse('http://127.0.0.1:${server.port}');
      try {
        final denied = await client.post(
          url,
          headers: {'content-type': 'application/json'},
          body: '{"type":"getMeshReports"}',
        );
        expect(denied.statusCode, 401);
        final pending = client.post(
          url,
          headers: {
            'content-type': 'application/json',
            'authorization': f.bearer,
          },
          body: '{"type":"getMeshReports","limit":1}',
        );
        await source.entered.future.timeout(const Duration(seconds: 5));
        final ping = await client
            .post(
              url,
              headers: {'content-type': 'application/json'},
              body: '{"type":"getServiceStatus"}',
            )
            .timeout(const Duration(seconds: 2));
        expect(ping.statusCode, 200);
        expect(jsonDecode(ping.body)['data']['sqlite'], false);
        source.release.complete();
        final result = await pending;
        expect(result.statusCode, 200);
        expect(jsonDecode(result.body)['collection'], 'mesh_reports');
      } finally {
        if (!source.release.isCompleted) source.release.complete();
        await server.close(force: true);
        await serving;
        client.close();
        service.auth.close();
        api.firestoreSupplyService = null;
        api.firebaseAdminAuth = null;
      }
    },
  );
}
