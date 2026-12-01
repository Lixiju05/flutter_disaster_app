import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';

void main() {
  test(
    'real loopback health event continuity, shared SOS confirmation, source preservation',
    () async {
      expect(Platform.environment['SOS_TEST_EMULATOR_HOST'], '127.0.0.1:9099');
      final project = 'demo-step96-${DateTime.now().microsecondsSinceEpoch}';
      final db = 'projects/$project/databases/(default)';
      final client = SosEmulatorClient(project: project);
      final f = FirebaseAdminFixture();
      final auth = f.auth(singleCenterAdmins: true);
      final supply = FirestoreSupplyStore(
        project: project,
        reader: SosEmulatorClient(project: project),
        writer: SosEmulatorClient(project: project),
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final health = HealthHandlingService(supply, auth, writesEnabled: true);
      final sosStore = FirestoreSosEventStore(
        project,
        SosEmulatorClient(project: project),
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final sos = SosEventService(
        sosStore,
        SosAdminGuard.firebase(auth),
        readsEnabled: true,
        writesEnabled: true,
      );
      Future<void> source(
        String path,
        Map<String, Object?> data, {
        bool fresh = true,
      }) async {
        final result = await client.post(
          Uri.parse('http://127.0.0.1:9099/v1/$db/documents:commit'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name': '$db/documents/$path',
                  'fields': encodeFirestoreFields(data),
                },
                'currentDocument': {'exists': !fresh},
              },
            ],
          }),
        );
        expect(result.statusCode, 200);
      }

      final report = <String, Object?>{
        'id': 'exact-event',
        'reporterId': 'user',
        'status': '重傷',
        'sos': true,
        'reportTime': '2026-11-25T00:00:00Z',
        'helperId': 'helper',
        'taskStatus': 'accepted',
      };
      Future<Map<String, Object?>> read() => health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'user',
      });
      Future<Map<String, Object?>> act(
        String type,
        int version,
        String op,
      ) async => health.execute(f.bearer, {
        'type': type,
        'uid': 'user',
        'reportRevision': ((await read())['handling'] as Map)['reportRevision'],
        'expectedVersion': version,
        'clientRequestId': op,
        if (type.startsWith('complete')) ...{
          'confirmationMethod': 'hospital',
          'note': '合成：確認送醫',
        },
      });
      try {
        await source('users/helper', {'name': '合成協助者'});
        await source('health_reports/user', report);
        await act('startHealthReportProcessing', 0, 'start-health');
        report.addAll({
          'status': '安全',
          'sos': false,
          'taskStatus': 'done',
          'reportTime': '2026-11-25T01:00:00Z',
        });
        await source('health_reports/user', report, fresh: false);
        expect((await read())['effectiveStatus'], 'processing');
        await act('completeHealthReportProcessing', 1, 'complete-health');
        final record = await read();
        expect(record['effectiveStatus'], 'completed');
        expect((record['handling'] as Map)['confirmationMethod'], 'hospital');
        final history = await health.execute(f.bearer, {
          'type': 'getHealthReportActions',
          'uid': 'user',
        });
        expect((history['actions'] as List).length, 2);
        report.addAll({'id': 'new-event', 'status': '重傷', 'sos': true});
        await source('health_reports/user', report, fresh: false);
        expect((await read())['effectiveStatus'], 'pending');
        await source('sos_events/new-event', {
          'schemaVersion': 1,
          'sosEventId': 'new-event',
          'reporterUid': 'user',
          'resident': {
            'state': 'active',
            'healthStatus': '重傷',
            'reportedAt': DateTime.utc(2026, 11, 25, 1),
          },
          'handling': {'status': 'pending', 'version': 0},
        });
        expect(
          ((await sos.read(f.bearer, {'type': 'getSosEvents'}))['events']
                  as List)
              .length,
          1,
        );
        Future<Map<String, Object?>> transition(
          String type,
          int version,
          String op,
        ) => sos.transition(f.bearer, {
          'type': type,
          'sosEventId': 'new-event',
          'expectedVersion': version,
          'clientRequestId': op,
          if (type.startsWith('complete')) ...{
            'confirmationMethod': 'onsite',
            'note': '合成：現場確認',
          },
        });
        await transition('startSosEventProcessing', 0, 'sos-start');
        expect((await read())['effectiveSource'], 'sos');
        expect((await read())['effectiveStatus'], 'processing');
        await transition('completeSosEventProcessing', 1, 'sos-complete');
        expect(
          (await transition(
            'completeSosEventProcessing',
            1,
            'sos-complete',
          ))['replayed'],
          true,
        );
        final actions = await sos.read(f.bearer, {
          'type': 'getSosEventActions',
          'sosEventId': 'new-event',
        });
        final done = (actions['actions'] as List).singleWhere(
          (a) => a['toStatus'] == 'completed',
        );
        expect(done['confirmationMethod'], 'onsite');
        expect(done['actorFirebaseUid'], FirebaseAdminFixture.uid);
        expect(done['actedAt'], isNotNull);
        expect(done['note'], '合成：現場確認');
        expect((await read())['effectiveStatus'], 'completed');
        expect(
          (await supply.get('health_reports', 'user'))!.data['status'],
          '重傷',
        );
      } finally {
        supply.close();
        sosStore.close();
        auth.close();
        client.close();
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Requires explicit loopback Emulator'
        : false,
  );
}
