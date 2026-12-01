import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import '../bin/admin_server.dart' as api;
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'step106_mesh_reader_test.dart' show Source, syntheticMesh;

void main() {
  test(
    'real HTTP envelope for mesh progress/history and default write denial',
    () async {
      final identity = FirebaseAdminFixture(), packet = syntheticMesh();
      final source = Source()
        ..docs = [SupplyDocument(packet['reporterHandle'] as String, packet)];
      final service = FirestoreSupplyService(
        MemorySupplyStore(),
        identity.auth(),
        readsEnabled: true,
        meshReadsEnabled: true,
        meshSource: source,
      );
      api.configuredAdminAuthMode = 'firebase';
      api.firebaseAdminAuth = service.auth;
      api.firestoreSupplyService = service;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
          client = http.Client();
      final serving = api.serveRequests(server, allowedTypes: supplyApiTypes);
      Future<http.Response> post(String type, {bool authorized = true}) =>
          client.post(
            Uri.parse('http://127.0.0.1:${server.port}'),
            headers: {
              'content-type': 'application/json',
              if (authorized) 'authorization': identity.bearer,
            },
            body: jsonEncode({
              'type': type,
              'reporterHandle': packet['reporterHandle'],
            }),
          );
      try {
        for (final type in ['getMeshReportHandling', 'getMeshReportActions']) {
          final response = await post(type);
          expect(response.statusCode, 200);
          final body = jsonDecode(response.body);
          expect(body['data'], isA<Map>());
          expect(
            body['data'].containsKey(
              type.endsWith('Actions') ? 'actions' : 'handling',
            ),
            true,
          );
          expect((await post(type, authorized: false)).statusCode, 401);
        }
        expect((await post('startMeshReportProcessing')).statusCode, 403);
        identity.role = 'resident';
        expect((await post('getMeshReportHandling')).statusCode, 403);
      } finally {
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
