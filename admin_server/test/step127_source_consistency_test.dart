import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/live_readonly_ui.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'step103_health_emulator_test.dart' show LocalHealthFixture;

void main() {
  final enabled =
      Platform.environment['SOS_TEST_EMULATOR_HOST'] == '127.0.0.1:9099';
  late LocalHealthFixture f;
  setUp(() => f = LocalHealthFixture());
  tearDown(() => f.close());
  LiveReadonlyUi ui(bool writes) => LiveReadonlyUi(
    f.auth,
    f.reader,
    f.transport,
    healthHandling: HealthHandlingService(
      f.store,
      f.auth,
      writesEnabled: writes,
    ),
    databaseOverride: f.database,
  );
  Future<Map<String, Object?>> read(bool writes, String type) =>
      ui(writes).execute(f.identity.bearer, {'type': type});
  test(
    'Reader/Writer share health source, no GPS, undeclared SOS, bounded global handling',
    () async {
      await f.write(
        'health_reports/resident',
        f.report('resident', '重傷', sos: true)
          ..remove('lat')
          ..remove('lng'),
      );
      await f.write(
        'health_reports/unknown',
        f.report('unknown', '未宣告', sos: true),
      );
      final a = await read(false, 'getReadonlySosReports'),
          b = await read(true, 'getReadonlySosReports');
      expect(a, b);
      expect((a['events'] as List).length, 2);
      expect(
        ((a['events'] as List).first as Map)['sourceCollection'],
        'health_reports',
      );
      final da = await read(false, 'getReadonlyDashboard'),
          db = await read(true, 'getReadonlyDashboard');
      for (final k in [
        'activeSosCount',
        'residentSosSnapshotCount',
        'counts',
        'activeCounts',
      ])
        expect(da[k], db[k]);
      expect(da['statisticsStatus'], 'ok');
      expect(da['activeSosCount'], 2);
      expect((da['counts'] as Map)['pending'], 2);
    },
    skip: !enabled,
  );
  test(
    'start/complete, replay/version, unchanged source and shared global state',
    () async {
      final original = f.report('resident', '未宣告', sos: true);
      await f.write('health_reports/resident', original);
      await f.act('startHealthReportProcessing', 0, 's127-start');
      await expectLater(
        f.act('startHealthReportProcessing', 0, 's127-old'),
        throwsA(isA<SupplyException>()),
      );
      final done = await f.act(
        'completeHealthReportProcessing',
        1,
        's127-done',
      );
      expect(done['version'], 2);
      expect(
        (await f.act(
          'completeHealthReportProcessing',
          1,
          's127-done',
        ))['replayed'],
        true,
      );
      expect((await f.store.get('health_reports', 'resident'))!.data, original);
      for (final writes in [false, true]) {
        final list = await read(writes, 'getReadonlySosReports');
        final e = (list['events'] as List).single as Map;
        expect((e['handling'] as Map)['status'], 'completed');
        final d = await read(writes, 'getReadonlyDashboard');
        expect(d['activeSosCount'], 0);
        expect(d['residentSosSnapshotCount'], 1);
      }
    },
    skip: !enabled,
  );
  test(
    'withdrawal/new UUID race, replay receipt and uncertain same UUID restart',
    () async {
      var doc = f.report('resident', '重傷', sos: true);
      await f.write('health_reports/resident', doc);
      final current = await f.read();
      final request = {
        'type': 'startHealthReportProcessing',
        'uid': 'resident',
        'reportRevision': (current['handling'] as Map)['reportRevision'],
        'expectedVersion': 0,
        'clientRequestId': 's127-race',
        'requireActiveSos': true,
      };
      doc = {...doc, 'sos': false};
      await f.write('health_reports/resident', doc, fresh: false);
      await expectLater(
        f.handling.execute(f.identity.bearer, request),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SOS_REPORT_NOT_ACTIVE',
          ),
        ),
      );
      expect((await read(true, 'getReadonlySosReports'))['events'], isEmpty);
      doc = {...doc, 'id': '22222222-2222-4222-8222-222222222222', 'sos': true};
      await f.write('health_reports/resident', doc, fresh: false);
      await expectLater(
        f.handling.execute(f.identity.bearer, request),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'HEALTH_REPORT_CHANGED',
          ),
        ),
      );
      await f.act('startHealthReportProcessing', 0, 's127-new');
      await f.act('completeHealthReportProcessing', 1, 's127-new-done');
      doc = {...doc, 'reportTime': '2026-11-25T02:00:00Z'};
      await f.write('health_reports/resident', doc, fresh: false);
      final e =
          ((await read(true, 'getReadonlySosReports'))['events'] as List).single
              as Map;
      expect(e['lifecycleReviewRequired'], true);
      expect(e['handlingSupported'], false);
      expect((e['handling'] as Map)['status'], 'unknown');
    },
    skip: !enabled,
  );
  test(
    'only exact UUID plus reporter identity shares canonical progress; UID alone is not an event',
    () async {
      final doc = f.report('resident', '重傷', sos: true);
      await f.write('health_reports/resident', doc);
      final event = {
        'schemaVersion': 1,
        'sosEventId': doc['id'],
        'reporterUid': 'another-resident',
        'resident': {'state': 'active'},
        'handling': {'status': 'processing', 'version': 1},
      };
      await f.write('sos_events/${doc['id']}', event);
      var row =
          ((await read(true, 'getReadonlySosReports'))['events'] as List).single
              as Map;
      expect(row['linkedSosEventId'], null);
      expect(row['handling']['status'], 'pending');
      event['reporterUid'] = 'resident';
      await f.write('sos_events/${doc['id']}', event, fresh: false);
      for (final writes in [false, true]) {
        row =
            ((await read(writes, 'getReadonlySosReports'))['events'] as List)
                    .single
                as Map;
        expect(row['linkedSosEventId'], doc['id']);
        expect(row['handling']['status'], 'processing');
        expect(
          row['handlingSupported'],
          false,
        ); // No non-atomic cross-source fallback.
        final dashboard = await read(writes, 'getReadonlyDashboard');
        expect((dashboard['counts'] as Map)['processing'], 1);
      }
      doc['id'] = '33333333-3333-4333-8333-333333333333';
      await f.write('health_reports/resident', doc, fresh: false);
      row =
          ((await read(true, 'getReadonlySosReports'))['events'] as List).single
              as Map;
      expect(row['linkedSosEventId'], null);
      expect(row['handling']['status'], 'pending');
    },
    skip: !enabled,
  );

  test(
    'concurrent administrators cannot overwrite the same health handling version',
    () async {
      await f.write(
        'health_reports/resident',
        f.report('resident', '重傷', sos: true),
      );
      final current = await f.read();
      final revision = (current['handling'] as Map)['reportRevision'];
      Future<Object> start(String op) async {
        try {
          return await f.handling.execute(f.identity.bearer, {
            'type': 'startHealthReportProcessing',
            'uid': 'resident',
            'reportRevision': revision,
            'expectedVersion': 0,
            'clientRequestId': op,
            'requireActiveSos': true,
          });
        } catch (e) {
          return e;
        }
      }

      final outcomes = await Future.wait([
        start('parallel-one'),
        start('parallel-two'),
      ]);
      expect(outcomes.whereType<Map>().length, 1);
      expect(outcomes.whereType<SupplyException>().length, 1);
      final state = await f.read();
      expect((state['handling'] as Map)['version'], 1);
      expect(state['effectiveStatus'], 'processing');
      final actions = await f.handling.execute(f.identity.bearer, {
        'type': 'getHealthReportActions',
        'uid': 'resident',
      });
      expect((actions['actions'] as List).length, 1);
    },
    skip: !enabled,
  );
}
