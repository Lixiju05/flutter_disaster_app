import 'package:test/test.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';

void main() {
  late FirebaseAdminFixture f;
  late MemorySupplyStore store;
  late HealthHandlingService health;
  late FirestoreSupplyService supply;
  setUp(() {
    f = FirebaseAdminFixture();
    store = MemorySupplyStore();
    final auth = f.auth(singleCenterAdmins: true);
    health = HealthHandlingService(store, auth, writesEnabled: true);
    supply = FirestoreSupplyService(
      store,
      auth,
      readsEnabled: true,
      writesEnabled: true,
      requestIssueTracking: true,
    );
    store.documents.addAll({
      'health_reports/u1': {
        'id': 'report1',
        'reporterId': 'u1',
        'name': '合成用戶',
        'status': '輕傷',
        'sos': false,
        'reportTime': '2026-11-24T00:00:00Z',
        'taskStatus': 'accepted',
        'helperId': 'u2',
      },
      'users/u1': {'name': '合成用戶'},
      'users/u2': {'name': '合成協助者'},
      'supply_items/water': {
        'name': '水',
        'unit': '瓶',
        'inventoryQty': 10,
        'totalRequestedQty': 5,
        'category': '飲水',
      },
      'supply_requests/r1': {
        'userId': 'u1',
        'itemId': 'water',
        'itemName': '水',
        'unit': '瓶',
        'quantity': 5,
        'status': 'pending',
      },
    });
  });
  tearDown(() => health.auth.close());
  Future<Map<String, Object?>> h(
    String type,
    String op,
    int version, {
    String? rev,
  }) async {
    final d = await store.get('health_reports', 'u1');
    return health.execute(f.bearer, {
      'type': type,
      'uid': 'u1',
      'reportRevision': rev ?? HealthHandlingService.revision(d!),
      'expectedVersion': version,
      'clientRequestId': op,
      'note': '合成處理備註',
    });
  }

  Future<Map<String, Object?>> startSupply() => supply.execute(f.bearer, {
    'type': 'startSupplyRequestProcessing',
    'requestId': 'r1',
    'expectedVersion': 0,
    'clientRequestId': 'start',
  });
  Future<Map<String, Object?>> issue(int qty, int v, String op) =>
      supply.execute(f.bearer, {
        'type': 'issueInventory',
        'requestId': 'r1',
        'itemId': 'water',
        'unit': '瓶',
        'qty': qty,
        'expectedIssueVersion': v,
        'clientRequestId': op,
      });
  test(
    'STEP95 completion rejects zero and partial issues, rollback and retry remain atomic',
    () async {
      await startSupply();
      Future<Map<String, Object?>> finish(String op) =>
          supply.execute(f.bearer, {
            'type': 'completeSupplyRequestProcessing',
            'requestId': 'r1',
            'expectedVersion': 1,
            'clientRequestId': op,
          });
      await expectLater(
        finish('zero'),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SUPPLY_REQUEST_NOT_FULLY_ISSUED',
          ),
        ),
      );
      expect(store.documents.containsKey('supply_operations/zero'), false);
      await issue(2, 0, 'partial');
      await expectLater(
        finish('partial-finish'),
        throwsA(isA<SupplyException>()),
      );
      expect(store.documents['supply_items/water']!['inventoryQty'], 8);
      await issue(3, 1, 'rest');
      store.failCommit = true;
      await expectLater(finish('finish'), throwsA(isA<SupplyException>()));
      expect(
        store.documents['supply_request_handling/r1']!['status'],
        'processing',
      );
      expect(store.documents.containsKey('supply_operations/finish'), false);
      store.failCommit = false;
      await finish('finish');
      expect((await finish('finish'))['replayed'], true);
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
      expect(store.documents['supply_requests/r1']!['status'], 'pending');
    },
  );
  for (final safe in [true, false])
    test('STEP95 withdrawn SOS assistance, safe=$safe', () async {
      store.documents['health_reports/u1']!['status'] = safe ? '安全' : '輕傷';
      store.documents['sos_events/report1'] = {
        'schemaVersion': 1,
        'sosEventId': 'report1',
        'reporterUid': 'u1',
        'resident': {'state': 'withdrawn'},
        'handling': {'status': 'pending', 'version': 0},
      };
      final r = await health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'u1',
      });
      expect(r['effectiveStatus'], 'withdrawn');
      expect((r['handling'] as Map)['status'], 'pending');
      await expectLater(
        h('startHealthReportProcessing', 'blocked', 0),
        throwsA(isA<SupplyException>()),
      );
      expect(store.commits, 0);
    });
  test(
    'STEP95 independent injury remains operable after separate SOS withdrawal',
    () async {
      await h('startHealthReportProcessing', 'health-start', 0);
      store.documents['sos_events/report1'] = {
        'schemaVersion': 1,
        'sosEventId': 'report1',
        'reporterUid': 'u1',
        'resident': {'state': 'withdrawn'},
        'handling': {'status': 'pending', 'version': 0},
      };
      final r = await health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'u1',
      });
      expect(r['effectiveSource'], 'health');
      expect(r['effectiveStatus'], 'processing');
      await h('completeHealthReportProcessing', 'health-done', 1);
      expect(
        (store.documents['sos_events/report1']!['resident'] as Map)['state'],
        'withdrawn',
      );
    },
  );
  test('STEP95 safe without need does not invent waiting assistance', () async {
    store.documents['health_reports/u1']!.addAll({
      'status': '安全',
      'sos': false,
      'helperId': null,
      'taskStatus': 'waiting',
    });
    final r = await health.execute(f.bearer, {
      'type': 'getHealthReportHandling',
      'uid': 'u1',
    });
    expect(r['effectiveStatus'], 'not_required');
    expect((r['mutualAid'] as Map)['applicable'], false);
  });

  test(
    'STEP95 cancelled supply is excluded by effective pending query',
    () async {
      store.documents['supply_requests/r1']!['status'] = 'cancelled';
      final pending = await supply.read({
        'type': 'getSupplyRequestDetails',
        'handlingStatus': 'pending',
      });
      expect(pending['data'], isEmpty);
      final cancelled = await supply.read({
        'type': 'getSupplyRequestDetails',
        'handlingStatus': 'cancelled',
      });
      expect(
        (cancelled['data'] as List).single['effectiveStatus'],
        'cancelled',
      );
      expect(
        ((await supply.read({
              'type': 'getSupplyRequestById',
              'requestId': 'r1',
            }))['data']
            as Map)['status'],
        'cancelled',
      );
    },
  );
  test(
    'health transitions retain source health, helper and audit; replay once',
    () async {
      final source = Map.of(store.documents['health_reports/u1']!);
      expect(
        (await h('startHealthReportProcessing', 'h1', 0))['status'],
        'processing',
      );
      expect(
        (await h('startHealthReportProcessing', 'h1', 0))['replayed'],
        true,
      );
      await h('completeHealthReportProcessing', 'h2', 1);
      expect(store.documents['health_reports/u1'], source);
      expect(
        store.documents.keys
            .where((k) => k.startsWith('health_report_operations/'))
            .length,
        2,
      );
      final result = await health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'u1',
      });
      expect((result['mutualAid'] as Map)['helperName'], '合成協助者');
      expect((result['handling'] as Map)['status'], 'completed');
    },
  );
  test(
    'health complete before start and duplicate different operation rejected',
    () async {
      await expectLater(
        h('completeHealthReportProcessing', 'bad', 0),
        throwsA(isA<SupplyException>()),
      );
      await h('startHealthReportProcessing', 'one', 0);
      await expectLater(
        h('startHealthReportProcessing', 'two', 0),
        throwsA(isA<SupplyException>()),
      );
    },
  );
  test(
    'same report ID time update retains progress; stale revision cannot complete',
    () async {
      final old = HealthHandlingService.revision(
        (await store.get('health_reports', 'u1'))!,
      );
      await h('startHealthReportProcessing', 'h1', 0);
      store.documents['health_reports/u1']!['reportTime'] =
          '2026-11-25T00:00:00Z';
      final result = await health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'u1',
      });
      expect((result['handling'] as Map)['status'], 'processing');
      await expectLater(
        h('completeHealthReportProcessing', 'h2', 1, rev: old),
        throwsA(isA<SupplyException>()),
      );
    },
  );
  test(
    'safe and missing report identity do not accept assistance transitions',
    () async {
      store.documents['health_reports/u1']!['status'] = '安全';
      await expectLater(
        h('startHealthReportProcessing', 'h1', 0),
        throwsA(isA<SupplyException>()),
      );
      store.documents['health_reports/u1']!['status'] = '輕傷';
      store.documents['health_reports/u1']!.remove('id');
      await expectLater(
        h('startHealthReportProcessing', 'h1', 0),
        throwsA(isA<SupplyException>()),
      );
    },
  );
  test(
    'trusted same UID and report ID SOS delegates; no independent contradictory status',
    () async {
      store.documents['sos_events/report1'] = {
        'schemaVersion': 1,
        'reporterUid': 'u1',
        'sosEventId': 'report1',
        'handling': {'status': 'processing', 'version': 1},
        'resident': {'state': 'active'},
      };
      final result = await health.execute(f.bearer, {
        'type': 'getHealthReportHandling',
        'uid': 'u1',
      });
      expect(result['linkedSos'], isNotNull);
      await expectLater(
        h('startHealthReportProcessing', 'h1', 0),
        throwsA(isA<SupplyException>()),
      );
      store.documents['sos_events/report1']!['reporterUid'] = 'different';
      expect(
        (await health.execute(f.bearer, {
          'type': 'getHealthReportHandling',
          'uid': 'u1',
        }))['linkedSos'],
        null,
      );
    },
  );
  test('health rollback leaves no handling or audit', () async {
    store.failCommit = true;
    await expectLater(
      h('startHealthReportProcessing', 'h1', 0),
      throwsA(isA<SupplyException>()),
    );
    expect(
      store.documents.keys.any((k) => k.startsWith('health_report_handling/')),
      false,
    );
  });
  test('parallel health administrators have one winner', () async {
    final results = await Future.wait([
      for (final op in ['a', 'b'])
        h(
          'startHealthReportProcessing',
          op,
          0,
        ).then((_) => true).catchError((_) => false),
    ]);
    expect(results.where((v) => v).length, 1);
  });
  test(
    'rescue list excludes registrations without reports and includes report-only users',
    () async {
      store.documents['users/no-report'] = {'name': '只有註冊'};
      final r = await health.execute(f.bearer, {
        'type': 'getRescueUsers',
        'limit': 10,
      });
      expect((r['users'] as List).map((x) => x['uid']), ['u1']);
      expect(r['nextPageToken'], isNotNull);
      await expectLater(
        health.execute(f.bearer, {
          'type': 'getRescueUsers',
          'pageToken': 'bad',
        }),
        throwsA(isA<SupplyException>()),
      );
    },
  );
  test(
    'resident and missing tokens denied before health or supply writes',
    () async {
      f.role = 'resident';
      await expectLater(
        h('startHealthReportProcessing', 'h1', 0),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        health.execute(null, {'type': 'getRescueUsers'}),
        throwsA(isA<Exception>()),
      );
      expect(store.commits, 0);
    },
  );
  test('health writes disabled remains fail closed', () async {
    health = HealthHandlingService(store, health.auth);
    await expectLater(
      h('startHealthReportProcessing', 'h1', 0),
      throwsA(isA<SupplyException>()),
    );
  });
  test(
    'request-linked partial issue, replay and total are atomic; A completion no extra issue',
    () async {
      await startSupply();
      final first = await issue(2, 0, 'issue1');
      expect(first['remainingQty'], 3);
      expect((await issue(2, 0, 'issue1'))['replayed'], true);
      expect(store.documents['supply_items/water']!['inventoryQty'], 8);
      await issue(3, 1, 'issue2');
      final d = await supply.read({
        'type': 'getSupplyRequestById',
        'requestId': 'r1',
      });
      expect(((d['data'] as Map)['issuance'] as Map)['issuedQty'], 5);
      await supply.execute(f.bearer, {
        'type': 'completeSupplyRequestProcessing',
        'requestId': 'r1',
        'expectedVersion': 1,
        'clientRequestId': 'done',
      });
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
      expect(store.documents['supply_requests/r1']!['status'], 'pending');
      expect(store.documents['supply_items/water']!['totalRequestedQty'], 5);
      expect(store.documents['supply_operations/issue1']!['requestId'], 'r1');
    },
  );
  test(
    'issue before start, wrong unit, over-request and stale version rejected',
    () async {
      await expectLater(issue(1, 0, 'bad'), throwsA(isA<SupplyException>()));
      await startSupply();
      await expectLater(issue(6, 0, 'bad2'), throwsA(isA<SupplyException>()));
      await issue(1, 0, 'good');
      await expectLater(issue(1, 0, 'bad3'), throwsA(isA<SupplyException>()));
      expect(store.documents['supply_items/water']!['inventoryQty'], 9);
    },
  );
  test(
    'request issue rollback and stock shortage never increase issue total',
    () async {
      await startSupply();
      store.failCommit = true;
      await expectLater(
        issue(2, 0, 'rollback'),
        throwsA(isA<SupplyException>()),
      );
      expect(store.documents['supply_request_issues/r1'], null);
      expect(store.documents['supply_items/water']!['inventoryQty'], 10);
      store.failCommit = false;
      store.documents['supply_items/water']!['inventoryQty'] = 0;
      await expectLater(issue(1, 0, 'short'), throwsA(isA<SupplyException>()));
      expect(store.documents['supply_request_issues/r1'], null);
    },
  );
  test('parallel request issues conflict without exceeding amount', () async {
    await startSupply();
    final results = await Future.wait([
      for (final op in ['a', 'b'])
        issue(3, 0, op).then((_) => true).catchError((_) => false),
    ]);
    expect(results.where((v) => v).length, 1);
    expect(store.documents['supply_items/water']!['inventoryQty'], 7);
  });
  test(
    'cancelled request cannot issue; independent issue stays available',
    () async {
      await startSupply();
      store.documents['supply_requests/r1']!['status'] = 'cancelled';
      await expectLater(issue(1, 0, 'no'), throwsA(isA<SupplyException>()));
      await supply.execute(f.bearer, {
        'type': 'issueInventory',
        'itemId': 'water',
        'qty': 1,
        'clientRequestId': 'standalone',
      });
      expect(store.documents['supply_items/water']!['inventoryQty'], 9);
    },
  );
}
