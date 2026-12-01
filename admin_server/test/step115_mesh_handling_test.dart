import 'dart:convert';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/mesh_handling_service.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'step106_mesh_reader_test.dart' show syntheticMesh, Source, vectors;

void main() {
  late MemorySupplyStore store;
  late Source source;
  late FirebaseAdminFixture identity;
  late MeshHandlingService service;
  late Map<String, Object?> packet;
  setUp(() {
    store = MemorySupplyStore();
    source = Source();
    identity = FirebaseAdminFixture();
    packet = syntheticMesh();
    store.documents['mesh_reports/${packet['reporterHandle']}'] = packet;
    source.docs = [SupplyDocument(packet['reporterHandle'] as String, packet)];
    service = MeshHandlingService(
      store,
      MeshReportReader(source),
      identity.auth(),
      localWritesApproved: true,
    );
  });
  Future<Map<String, Object?>> read() => service.execute(identity.bearer, {
    'type': 'getMeshReportHandling',
    'reporterHandle': packet['reporterHandle'],
  });
  Future<Map<String, Object?>> command({
    bool complete = false,
    int version = 0,
    String op = 'request-one',
    String? key,
  }) async => {
    'type': complete
        ? 'completeMeshReportProcessing'
        : 'startMeshReportProcessing',
    'reporterHandle': packet['reporterHandle'],
    'snapshotKey': key ?? (await read())['snapshotKey'],
    'expectedVersion': version,
    'clientRequestId': op,
    if (complete) ...{'confirmationMethod': 'hospital', 'note': '合成：現場確認送醫'},
  };
  test(
    'signed snapshot starts/completes with atomic history; resident evidence unchanged',
    () async {
      final original = MeshHandlingService.evidence(
        SupplyDocument(packet['reporterHandle'] as String, packet),
      );
      expect(
        (await service.execute(identity.bearer, await command()))['status'],
        'processing',
      );
      expect(
        (await service.execute(
          identity.bearer,
          await command(complete: true, version: 1, op: 'two'),
        ))['status'],
        'completed',
      );
      final actions = await service.execute(identity.bearer, {
        'type': 'getMeshReportActions',
        'reporterHandle': packet['reporterHandle'],
      });
      expect((actions['actions'] as List).length, 2);
      expect(
        (actions['actions'] as List).last['actorFirebaseUid'],
        FirebaseAdminFixture.uid,
      );
      expect(
        MeshHandlingService.evidence(
          (await store.get(
            'mesh_reports',
            packet['reporterHandle'] as String,
          ))!,
        ),
        original,
      );
      expect(packet['status'], '重傷');
      expect(packet['sos'], true);
      final assessed = (await read())['handling'] as Map;
      expect(assessed['sourceSnapshot']['healthStatus'], '重傷');
      expect(assessed['sourceSnapshot']['reportedSos'], true);
      expect(assessed['sourceSnapshot']['reportTime'], isA<String>());
    },
  );
  test('retry idempotent and request reuse rejected', () async {
    final c = await command();
    await service.execute(identity.bearer, c);
    expect((await service.execute(identity.bearer, c))['replayed'], true);
    expect(store.commits, 1);
    await expectLater(
      service.execute(identity.bearer, {...c, 'note': 'changed'}),
      throwsA(
        isA<SupplyException>().having(
          (e) => e.code,
          'code',
          'MESH_IDEMPOTENCY_CONFLICT',
        ),
      ),
    );
  });
  test('concurrent admins same version only one commit', () async {
    final a = await command(op: 'one'), b = await command(op: 'two');
    final r = await Future.wait(
      [a, b].map((c) async {
        try {
          await service.execute(identity.bearer, c);
          return 'ok';
        } on SupplyException catch (e) {
          return e.code;
        }
      }),
    );
    expect(r, containsAll(['ok', 'MESH_HANDLING_CONFLICT']));
    expect(store.commits, 1);
  });
  test('transaction rollback leaves no status or history', () async {
    store.failCommit = true;
    await expectLater(
      service.execute(identity.bearer, await command()),
      throwsA(isA<SupplyException>()),
    );
    expect(
      store.documents.keys.where((k) => k.startsWith('mesh_report_')),
      isEmpty,
    );
  });
  test('completion requires processing and rescue confirmation', () async {
    await expectLater(
      service.execute(identity.bearer, await command(complete: true)),
      throwsA(isA<SupplyException>()),
    );
    await service.execute(identity.bearer, await command());
    final c = await command(complete: true, version: 1, op: 'two');
    c.remove('confirmationMethod');
    await expectLater(
      service.execute(identity.bearer, c),
      throwsA(
        isA<SupplyException>().having((e) => e.statusCode, 'status', 400),
      ),
    );
  });
  test(
    'signature tamper and unverified assistance cannot be handled',
    () async {
      packet['rawPacket'] = base64Decode(vectors()['rawPacket'])..[30] ^= 1;
      await expectLater(
        service.execute(identity.bearer, await command()),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'MESH_VERIFIED_ASSISTANCE_REQUIRED',
          ),
        ),
      );
    },
  );
  test('missing auth and resident role denied before source access', () async {
    await expectLater(
      service.execute(null, {
        'type': 'getMeshReportHandling',
        'reporterHandle': packet['reporterHandle'],
      }),
      throwsA(anything),
    );
    identity.role = 'resident';
    await expectLater(read(), throwsA(anything));
    expect(store.calls, 0);
  });
  test('writes default off; original source unchanged', () async {
    final disabled = MeshHandlingService(
      store,
      MeshReportReader(source),
      identity.auth(),
    );
    await expectLater(
      disabled.execute(identity.bearer, await command()),
      throwsA(
        isA<SupplyException>().having(
          (e) => e.code,
          'code',
          'MESH_LIFECYCLE_WRITES_NOT_APPROVED',
        ),
      ),
    );
    expect(store.commits, 0);
  });
  test(
    'same signed report in another transport wrapper/Gateway keeps one progress',
    () async {
      final a = await read();
      await service.execute(identity.bearer, await command());
      packet['rawPacket'] = base64Decode(vectors()['v2Packet']);
      packet['gatewayUid'] = 'another-gateway';
      final b = await read();
      expect(b['snapshotKey'], a['snapshotKey']);
      expect((b['handling'] as Map)['status'], 'processing');
      expect(store.commits, 1);
    },
  );
  test('new report never inherits completion from same handle', () async {
    final c = await command();
    await service.execute(identity.bearer, c);
    packet['reportTime'] = DateTime.parse(
      vectors()['reportTime'],
    ).add(const Duration(seconds: 1));
    final r = await read();
    expect((r['handling'] as Map)['status'], 'unknown');
    expect(r['snapshotKey'], isNot(c['snapshotKey']));
    // Altered metadata does NOT pass the original signature, so no new action allowed.
    expect(r['eligible'], false);
  });
  test('source changed after verification is rejected atomically', () async {
    final c = await command();
    store.documents['mesh_reports/${packet['reporterHandle']}'] = {
      ...packet,
      'sos': false,
    };
    await expectLater(
      service.execute(identity.bearer, c),
      throwsA(
        isA<SupplyException>().having(
          (e) => e.code,
          'code',
          'MESH_SNAPSHOT_CHANGED',
        ),
      ),
    );
    expect(store.commits, 0);
  });
  test('history source-page empty with cursor retained', () async {
    store.documents['mesh_report_operations/a'] = {'snapshotKey': 'different'};
    store.documents['mesh_report_operations/b'] = {'snapshotKey': 'different'};
    final r = await service.execute(identity.bearer, {
      'type': 'getMeshReportActions',
      'reporterHandle': packet['reporterHandle'],
      'limit': 1,
    });
    expect(r['actions'], isEmpty);
    expect(r['nextPageToken'], isNotNull);
  });
}
