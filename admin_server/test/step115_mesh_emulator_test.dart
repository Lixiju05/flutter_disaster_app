import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/mesh_handling_service.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/sos_emulator_fixture.dart';
import 'support/firebase_admin_fixture.dart';
import 'step106_mesh_reader_test.dart' show syntheticMesh;

void main() {
  test(
    'real local transaction pairs status/history, retries, conflicts and preserves signed source',
    () async {
      final project = 'demo-s115-${DateTime.now().microsecondsSinceEpoch}';
      final transport = SosEmulatorClient(project: project);
      final store = FirestoreSupplyStore(
        project: project,
        reader: transport,
        writer: transport,
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final source = FirestoreMeshSource(store),
          identity = FirebaseAdminFixture();
      final service = MeshHandlingService(
        store,
        MeshReportReader(source),
        identity.auth(),
        localWritesApproved: true,
      );
      final packet = syntheticMesh(), handle = packet['reporterHandle'];
      final fields = encodeFirestoreFields(packet);
      for (final k in ['rawPacket', 'announcement'])
        fields[k] = {'bytesValue': base64Encode(packet[k] as List<int>)};
      final response = await transport.post(
        Uri.parse(
          'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents:commit',
        ),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'writes': [
            {
              'update': {
                'name': '${store.database}/documents/mesh_reports/$handle',
                'fields': fields,
              },
              'currentDocument': {'exists': false},
            },
          ],
        }),
      );
      expect(response.statusCode, 200);
      Future<Map<String, Object?>> read() => service.execute(identity.bearer, {
        'type': 'getMeshReportHandling',
        'reporterHandle': handle,
      });
      final original = await source.get(handle as String);
      final a = await read(),
          start = {
            'type': 'startMeshReportProcessing',
            'reporterHandle': handle,
            'snapshotKey': a['snapshotKey'],
            'expectedVersion': 0,
            'clientRequestId': 'one',
          };
      expect(
        (await service.execute(identity.bearer, start))['status'],
        'processing',
      );
      expect((await service.execute(identity.bearer, start))['replayed'], true);
      await expectLater(
        service.execute(identity.bearer, {
          ...start,
          'clientRequestId': 'stale',
        }),
        throwsA(isA<SupplyException>()),
      );
      await service.execute(identity.bearer, {
        'type': 'completeMeshReportProcessing',
        'reporterHandle': handle,
        'snapshotKey': a['snapshotKey'],
        'expectedVersion': 1,
        'clientRequestId': 'complete',
        'confirmationMethod': 'onsite',
        'note': '合成：現場確認',
      });
      expect(((await read())['handling'] as Map)['status'], 'completed');
      final history = await service.execute(identity.bearer, {
        'type': 'getMeshReportActions',
        'reporterHandle': handle,
      });
      expect((history['actions'] as List).length, 2);
      expect(
        MeshHandlingService.evidence((await source.get(handle))!),
        MeshHandlingService.evidence(original!),
      );
      store.close();
      identity.auth().close();
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Explicit localhost Emulator required'
        : false,
  );
}
