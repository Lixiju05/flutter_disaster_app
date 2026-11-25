import 'package:test/test.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'support/memory_sos_store.dart';

void main() {
  late FirebaseAdminFixture f;
  late MemorySupplyStore store;
  late HealthHandlingService h;
  late MemorySosStore sos;
  late SosEventService service;
  setUp(() {
    f = FirebaseAdminFixture();
    final auth = f.auth(singleCenterAdmins: true);
    store = MemorySupplyStore()
      ..documents.addAll({
        'users/helper': {'name': '不得作為身分對應的姓名'},
        'health_reports/user': {
          'id': 'event-1',
          'reporterId': 'user',
          'status': '重傷',
          'sos': true,
          'reportTime': '2026-11-25T00:00:00Z',
          'taskStatus': 'accepted',
          'helperId': 'helper',
        },
      });
    h = HealthHandlingService(store, auth, writesEnabled: true);
    sos = MemorySosStore()
      ..documents['sos_events/event-1'] = syntheticSos()
      ..documents['sos_events/event-1']!['reporterUid'] = 'user';
    service = SosEventService(
      sos,
      SosAdminGuard.firebase(auth),
      writesEnabled: true,
      readsEnabled: true,
    );
  });
  tearDown(() => h.auth.close());
  Future<Map<String, Object?>> read() =>
      h.execute(f.bearer, {'type': 'getHealthReportHandling', 'uid': 'user'});
  Future<Map<String, Object?>> health(
    String type,
    int v,
    String op, {
    Map<String, Object?> extra = const {},
  }) async => h.execute(f.bearer, {
    'type': type,
    'uid': 'user',
    'reportRevision': HealthHandlingService.revision(
      (await store.get('health_reports', 'user'))!,
    ),
    'expectedVersion': v,
    'clientRequestId': op,
    ...extra,
  });
  Future<Map<String, Object?>> transition(
    String type,
    int v,
    String op, {
    Map<String, Object?> extra = const {},
  }) => service.transition(f.bearer, {
    'type': type,
    'sosEventId': 'event-1',
    'expectedVersion': v,
    'clientRequestId': op,
    ...extra,
  });
  test(
    'helper accept and done are evidence only, never admin completion',
    () async {
      final a = await read();
      expect((a['mutualAid'] as Map)['helperUid'], 'helper');
      expect((a['mutualAid'] as Map)['helperIdentifierType'], 'firebase_uid');
      expect((a['mutualAid'] as Map)['helperProfileAvailable'], true);
      expect(a['effectiveStatus'], 'pending');
      await health('startHealthReportProcessing', 0, 's');
      store.documents['health_reports/user']!['taskStatus'] = 'done';
      expect((await read())['effectiveStatus'], 'processing');
      expect(sos.commits, 0);
    },
  );
  test(
    'same exact report safety update retains unfinished handling and needs admin confirmation',
    () async {
      await health('startHealthReportProcessing', 0, 's');
      store.documents['health_reports/user']!.addAll({
        'status': '安全',
        'sos': false,
        'reportTime': '2026-11-25T01:00:00Z',
      });
      expect((await read())['effectiveStatus'], 'processing');
      await health(
        'completeHealthReportProcessing',
        1,
        'c',
        extra: {'confirmationMethod': 'phone', 'note': '已電話確認'},
      );
      expect((await read())['effectiveStatus'], 'completed');
      expect(store.documents['health_reports/user']!['status'], '安全');
      final history = await h.execute(f.bearer, {
        'type': 'getHealthReportActions',
        'uid': 'user',
      });
      expect((history['actions'] as List).length, 2);
      expect(
        (history['actions'] as List).singleWhere(
          (e) => e['action'] == 'completeHealthReportProcessing',
        )['confirmationMethod'],
        'phone',
      );
    },
  );
  test(
    'same UID different report cannot borrow prior completion or history',
    () async {
      await health('startHealthReportProcessing', 0, 's');
      await health(
        'completeHealthReportProcessing',
        1,
        'c',
        extra: {'note': '確認送醫', 'confirmationMethod': 'hospital'},
      );
      store.documents['health_reports/user']!['id'] = 'different-event';
      expect((await read())['effectiveStatus'], 'pending');
      final history = await h.execute(f.bearer, {
        'type': 'getHealthReportActions',
        'uid': 'user',
      });
      expect(history['actions'], isEmpty);
    },
  );
  test(
    'shared SOS exact ID uses same handling and refuses duplicate health writes',
    () async {
      store.documents['sos_events/event-1'] =
          sos.documents['sos_events/event-1']!;
      await transition('startSosEventProcessing', 0, 's');
      store.documents['sos_events/event-1'] =
          sos.documents['sos_events/event-1']!;
      expect((await read())['effectiveStatus'], 'processing');
      expect((await read())['effectiveSource'], 'sos');
      await expectLater(
        health('completeHealthReportProcessing', 0, 'bad'),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'HEALTH_USE_LINKED_SOS',
          ),
        ),
      );
      await transition(
        'completeSosEventProcessing',
        1,
        'c',
        extra: {'confirmationMethod': 'hospital', 'note': '已確認送醫'},
      );
      store.documents['sos_events/event-1'] =
          sos.documents['sos_events/event-1']!;
      expect((await read())['effectiveStatus'], 'completed');
      expect(store.documents['health_reports/user']!['status'], '重傷');
    },
  );
  test(
    'withdrawal is not rescue completed; safe health cannot close active SOS',
    () async {
      await transition('startSosEventProcessing', 0, 's');
      store.documents['health_reports/user']!['status'] = '安全';
      expect(
        (sos.documents['sos_events/event-1']!['handling'] as Map)['status'],
        'processing',
      );
      (sos.documents['sos_events/event-1']!['resident'] as Map)['state'] =
          'withdrawn';
      await expectLater(
        transition(
          'completeSosEventProcessing',
          1,
          'c',
          extra: {'confirmationMethod': 'phone', 'note': '測試'},
        ),
        throwsA(
          isA<SosException>().having((e) => e.code, 'code', 'SOS_WITHDRAWN'),
        ),
      );
      expect(
        sos.documents.keys.where((e) => e.contains('/actions/')).length,
        1,
      );
    },
  );
  test(
    'confirmation is atomic, idempotent, and changed evidence conflicts',
    () async {
      await transition('startSosEventProcessing', 0, 's');
      final extra = {'confirmationMethod': 'onsite', 'note': '現場確認'};
      await transition('completeSosEventProcessing', 1, 'c', extra: extra);
      expect(
        (await transition(
          'completeSosEventProcessing',
          1,
          'c',
          extra: extra,
        ))['replayed'],
        true,
      );
      await expectLater(
        transition(
          'completeSosEventProcessing',
          1,
          'c',
          extra: {'confirmationMethod': 'phone', 'note': '不同證據'},
        ),
        throwsA(
          isA<SosException>().having(
            (e) => e.code,
            'code',
            'SOS_IDEMPOTENCY_CONFLICT',
          ),
        ),
      );
      final out = await service.read(f.bearer, {
        'type': 'getSosEventActions',
        'sosEventId': 'event-1',
      });
      expect((out['actions'] as List).last['note'], '現場確認');
      expect(sos.commits, 2);
    },
  );
  test(
    'failed health confirmation transaction preserves all source and history',
    () async {
      await health('startHealthReportProcessing', 0, 's');
      store.failCommit = true;
      await expectLater(
        health(
          'completeHealthReportProcessing',
          1,
          'c',
          extra: {'confirmationMethod': 'phone', 'note': '測試確認'},
        ),
        throwsA(anything),
      );
      expect((await read())['effectiveStatus'], 'processing');
      expect(store.documents['health_report_operations/c'], null);
      expect(store.documents['health_reports/user']!['taskStatus'], 'accepted');
    },
  );
  test(
    'resident role and missing credentials rejected before operation',
    () async {
      await expectLater(
        h.execute(null, {'type': 'getHealthReportHandling', 'uid': 'user'}),
        throwsA(anything),
      );
      f.role = 'resident';
      await expectLater(
        transition('startSosEventProcessing', 0, 's'),
        throwsA(anything),
      );
      expect(sos.commits, 0);
    },
  );
  test('invalid confirmation value is rejected without writes', () async {
    await expectLater(
      transition(
        'completeSosEventProcessing',
        1,
        'c',
        extra: {'confirmationMethod': 'invented', 'note': 'x'},
      ),
      throwsA(
        isA<SosException>().having(
          (e) => e.code,
          'code',
          'SOS_INVALID_ARGUMENT',
        ),
      ),
    );
    expect(sos.commits, 0);
  });
}
