import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'firestore_supply_service_test.dart' show supplyError;

void main() {
  late FirebaseAdminFixture fixture;
  late FirebaseAdminAuth auth;
  late MemorySupplyStore store;
  late FirestoreSupplyService service;
  const start = 'startSupplyRequestProcessing',
      complete = 'completeSupplyRequestProcessing';
  Map<String, dynamic> command(String type, String op, int version) => {
    'type': type,
    'requestId': 'request-1',
    'clientRequestId': op,
    'expectedVersion': version,
  };
  Future<Map<String, Object?>> call(String type, String op, int version) =>
      service.execute(fixture.bearer, command(type, op, version));
  setUp(() {
    fixture = FirebaseAdminFixture();
    auth = fixture.auth();
    store = MemorySupplyStore();
    store.documents['supply_items/water'] = syntheticSupplyItem(stock: 5);
    store.documents['supply_requests/request-1'] = {
      'userId': 'synthetic-resident',
      'userName': 'Synthetic',
      'itemId': 'water',
      'itemName': 'Water',
      'quantity': 3,
      'unit': '\u74f6',
      'status': 'pending',
      'createdAt': DateTime.utc(2026, 11, 22),
    };
    store.documents['supply_request_issues/request-1'] = {
      'schemaVersion': 1,
      'requestId': 'request-1',
      'itemId': 'water',
      'unit': '瓶',
      'issuedQty': 3,
      'version': 1,
    };
    service = FirestoreSupplyService(
      store,
      auth,
      readsEnabled: true,
      writesEnabled: true,
      requestIssueTracking: true,
    );
  });
  tearDown(() => auth.close());
  test(
    'A lifecycle leaves resident, inventory and totalRequestedQty unchanged',
    () async {
      final item = Map<String, Object?>.from(
        store.documents['supply_items/water']!,
      );
      final parent = Map<String, Object?>.from(
        store.documents['supply_requests/request-1']!,
      );
      expect((await call(start, 'start', 0))['version'], 1);
      expect(store.documents['supply_items/water'], item);
      expect((await call(complete, 'done', 1))['version'], 2);
      expect(store.documents['supply_items/water'], item);
      expect(store.documents['supply_requests/request-1'], parent);
      final meta = store.documents['supply_request_handling/request-1']!;
      expect(meta['schemaVersion'], 2);
      expect(meta['status'], 'completed');
      expect(meta.containsKey('dispatched'), false);
      for (final phase in ['started', 'completed']) {
        expect(meta['${phase}At'], isA<DateTime>());
        expect(meta['${phase}ByAdminUid'], FirebaseAdminFixture.uid);
      }
      for (final op in ['start', 'done']) {
        final audit = store.documents['supply_operations/$op']!;
        expect(audit['requestId'], 'request-1');
        expect(audit['actorFirebaseUid'], FirebaseAdminFixture.uid);
        expect(audit['createdAt'], isA<DateTime>());
        expect(audit['qty'], null);
      }
    },
  );
  test(
    'independent issue does not change handling or resident status',
    () async {
      await call(start, 'start', 0);
      await call(complete, 'done', 1);
      final meta = Map<String, Object?>.from(
        store.documents['supply_request_handling/request-1']!,
      );
      await service.execute(fixture.bearer, {
        'type': 'issueInventory',
        'itemId': 'water',
        'qty': 2,
        'clientRequestId': 'issue',
      });
      expect(store.documents['supply_items/water']!['inventoryQty'], 3);
      expect(store.documents['supply_request_handling/request-1'], meta);
      expect(
        store.documents['supply_requests/request-1']!['status'],
        'pending',
      );
    },
  );
  test('handling needs no stock or inventory permission', () async {
    store.documents.remove('supply_items/water');
    fixture.grants = {'supply.requests.write'};
    await call(start, 'start', 0);
    await call(complete, 'done', 1);
    expect(store.commits, 2);
  });
  test('cannot skip or repeat stages or use stale versions', () async {
    await expectLater(
      call(complete, 'skip', 0),
      throwsA(supplyError('SUPPLY_HANDLING_CONFLICT')),
    );
    await call(start, 'start', 0);
    await expectLater(
      call(start, 'again', 1),
      throwsA(supplyError('SUPPLY_HANDLING_CONFLICT')),
    );
    await expectLater(
      call(complete, 'stale', 0),
      throwsA(supplyError('SUPPLY_HANDLING_CONFLICT')),
    );
    await call(complete, 'done', 1);
    await expectLater(
      call(complete, 'again-done', 2),
      throwsA(supplyError('SUPPLY_HANDLING_CONFLICT')),
    );
  });
  test(
    'retries preserve original receipt; different payload or actor conflicts',
    () async {
      await call(start, 'start', 0);
      await call(complete, 'done', 1);
      store.documents['supply_requests/request-1']!['status'] = 'cancelled';
      expect((await call(start, 'start', 0))['replayed'], true);
      expect((await call(complete, 'done', 1))['replayed'], true);
      await expectLater(
        call(complete, 'start', 1),
        throwsA(supplyError('SUPPLY_IDEMPOTENCY_CONFLICT')),
      );
      fixture.accountUid = 'other-admin';
      await expectLater(
        call(start, 'start', 0),
        throwsA(supplyError('SUPPLY_IDEMPOTENCY_CONFLICT')),
      );
      expect(store.commits, 2);
    },
  );
  test(
    'cancelled fulfilled unknown parent rejects new start and completion',
    () async {
      for (final state in ['cancelled', 'fulfilled', 'unknown']) {
        store.documents['supply_requests/request-1']!['status'] = state;
        await expectLater(
          call(start, 's-$state', 0),
          throwsA(supplyError('SUPPLY_RESIDENT_STATE_CONFLICT')),
        );
      }
      store.documents['supply_requests/request-1']!['status'] = 'pending';
      await call(start, 'start', 0);
      for (final state in ['cancelled', 'fulfilled', 'unknown']) {
        store.documents['supply_requests/request-1']!['status'] = state;
        await expectLater(
          call(complete, 'c-$state', 1),
          throwsA(supplyError('SUPPLY_RESIDENT_STATE_CONFLICT')),
        );
      }
      expect(
        store.documents['supply_request_handling/request-1']!['status'],
        'processing',
      );
      expect(store.commits, 1);
    },
  );
  test('missing malformed and legacy handling are not converted', () async {
    store.documents['supply_request_handling/request-1'] = {
      'status': 'processing',
    };
    await expectLater(
      call(start, 'invalid', 0),
      throwsA(supplyError('SUPPLY_HANDLING_SCHEMA_INVALID')),
    );
    store.documents['supply_request_handling/request-1'] = {
      'schemaVersion': 1,
      'requestId': 'request-1',
      'status': 'processing',
      'version': 1,
      'dispatched': false,
      'startedAt': DateTime.utc(2026, 11, 22),
      'startedByAdminUid': FirebaseAdminFixture.uid,
    };
    await expectLater(
      call(complete, 'legacy', 1),
      throwsA(supplyError('SUPPLY_LEGACY_HANDLING_REVIEW_REQUIRED')),
    );
    store.documents.remove('supply_requests/request-1');
    await expectLater(
      call(start, 'missing', 0),
      throwsA(supplyError('SUPPLY_REQUEST_NOT_FOUND')),
    );
    expect(store.commits, 0);
  });
  test('two administrators race with one success per version', () async {
    final otherFixture = FirebaseAdminFixture()..accountUid = 'other-admin';
    final otherAuth = otherFixture.auth();
    final other = FirestoreSupplyService(
      store,
      otherAuth,
      readsEnabled: true,
      writesEnabled: true,
      requestIssueTracking: true,
    );
    Future<String> attempt(
      FirestoreSupplyService s,
      String bearer,
      String type,
      String op,
      int version,
    ) async {
      try {
        await s.execute(bearer, command(type, op, version));
        return 'ok';
      } on SupplyException catch (e) {
        return e.code;
      }
    }

    try {
      for (final step in [(start, 0), (complete, 1)]) {
        final results = await Future.wait([
          attempt(service, fixture.bearer, step.$1, 'a-${step.$2}', step.$2),
          attempt(other, otherFixture.bearer, step.$1, 'b-${step.$2}', step.$2),
        ]);
        expect(results.where((r) => r == 'ok'), hasLength(1));
        expect(
          results.where((r) => r == 'SUPPLY_HANDLING_CONFLICT'),
          hasLength(1),
        );
      }
      expect(store.commits, 2);
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
    } finally {
      otherAuth.close();
    }
  });
  test(
    'transaction rollback preserves metadata and audit for both actions',
    () async {
      for (final step in [(start, 'start', 0), (complete, 'done', 1)]) {
        store.failCommit = true;
        await expectLater(
          call(step.$1, step.$2, step.$3),
          throwsA(supplyError('SUPPLY_COMMIT_UNCONFIRMED')),
        );
        expect(
          store.documents.containsKey('supply_operations/${step.$2}'),
          false,
        );
        expect(
          store.documents['supply_request_handling/request-1']?['version'] ?? 0,
          step.$3,
        );
        store.failCommit = false;
        await call(step.$1, step.$2, step.$3);
      }
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
    },
  );
  test(
    'history is request scoped masked and paginated including empty source pages',
    () async {
      store.documents['supply_operations/aaa-unrelated'] = {
        'type': start,
        'requestId': 'other',
        'fingerprint': 'private',
      };
      await call(start, 'start', 0);
      await call(complete, 'done', 1);
      final rows = <Map>[];
      String? token;
      do {
        final page = await service.execute(fixture.bearer, {
          'type': 'getSupplyRequestActions',
          'requestId': 'request-1',
          'limit': 1,
          'pageToken': ?token,
        });
        rows.addAll((page['data'] as List).cast<Map>());
        token = page['nextPageToken'] as String?;
        expect(page['filterScope'], 'source_page');
      } while (token != null);
      expect(rows, hasLength(2));
      expect(rows.map((r) => r['type']).toSet(), {start, complete});
      for (final row in rows) {
        expect(row['requestId'], 'request-1');
        expect(row.containsKey('fingerprint'), false);
        expect(row['createdAt'], isA<String>());
      }
    },
  );
  test('list joins handling and missing history parent returns 404', () async {
    await call(start, 'start', 0);
    final page = await service.execute(fixture.bearer, {
      'type': 'getSupplyRequestDetails',
      'handlingStatus': 'processing',
    });
    final row = (page['data'] as List).single as Map;
    expect(row['status'], 'pending');
    expect(row['handling']['status'], 'processing');
    expect(row['handling']['mode'], 'status_only');
    await expectLater(
      service.execute(fixture.bearer, {
        'type': 'getSupplyRequestActions',
        'requestId': 'missing',
      }),
      throwsA(supplyError('SUPPLY_REQUEST_NOT_FOUND')),
    );
  });
  test(
    'no token resident disabled revoked and insufficient roles are denied',
    () async {
      await expectLater(
        service.execute(null, command(start, 'start', 0)),
        throwsA(isA<FirebaseAdminException>()),
      );
      fixture.missingRole = true;
      await expectLater(
        call(start, 'resident', 0),
        throwsA(isA<FirebaseAdminException>()),
      );
      fixture.missingRole = false;
      fixture.roleEnabled = false;
      await expectLater(
        call(start, 'disabled', 0),
        throwsA(isA<FirebaseAdminException>()),
      );
      fixture.roleEnabled = true;
      fixture.validSince = (fixture.claims()['iat'] as int) + 10;
      await expectLater(
        call(start, 'revoked', 0),
        throwsA(isA<FirebaseAdminException>()),
      );
      fixture.validSince = 0;
      fixture.grants = {'supply.read'};
      await expectLater(
        call(start, 'reader', 0),
        throwsA(isA<FirebaseAdminException>()),
      );
      expect(store.commits, 0);
    },
  );
  test(
    'old allocation dispatch and coupled completion stay explicit 409',
    () async {
      for (final type in [
        'allocate',
        'dispatch',
        'adminDispatchSupplyRequest',
        'adminCompleteSupplyRequest',
      ]) {
        await expectLater(
          service.execute(fixture.bearer, {'type': type}),
          throwsA(
            predicate((e) => e is SupplyException && e.statusCode == 409),
          ),
        );
      }
      expect(store.commits, 0);
    },
  );
  test('version operation ID and history permission mandatory', () async {
    await expectLater(
      service.execute(fixture.bearer, {
        'type': start,
        'requestId': 'request-1',
        'clientRequestId': 'no-version',
      }),
      throwsA(supplyError('SUPPLY_QUANTITY_INVALID')),
    );
    await expectLater(
      service.execute(fixture.bearer, {
        'type': start,
        'requestId': 'request-1',
        'expectedVersion': 0,
      }),
      throwsA(supplyError('CLIENT_REQUEST_ID_REQUIRED')),
    );
    fixture.grants = {'supply.requests.write'};
    await expectLater(
      service.execute(fixture.bearer, {
        'type': 'getSupplyRequestActions',
        'requestId': 'request-1',
      }),
      throwsA(isA<FirebaseAdminException>()),
    );
  });
}
