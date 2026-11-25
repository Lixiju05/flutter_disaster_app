import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';

void main() {
  late FirebaseAdminFixture f;
  late FirebaseAdminAuth auth;
  late MemorySupplyStore store;
  late FirestoreSupplyService service;
  Map<String, dynamic> command({
    String op = 'receipt-op',
    int version = 0,
    Object? qty = 3,
  }) => {
    'type': 'confirmSupplyPledgeReceipt',
    'pledgeId': 'p1',
    'receivedQty': qty,
    'expectedVersion': version,
    'clientRequestId': op,
  };
  Future<Map<String, Object?>> call(Map<String, dynamic> input) =>
      service.execute(f.bearer, input);
  Matcher code(String code) =>
      isA<SupplyException>().having((e) => e.code, 'code', code);
  setUp(() {
    f = FirebaseAdminFixture();
    auth = f.auth();
    store = MemorySupplyStore();
    store.documents['supply_items/water'] = syntheticSupplyItem();
    store.documents['supply_pledges/p1'] = {
      'itemId': 'water',
      'unit': 'bottle',
      'qty': 5,
      'status': 'delivered',
      'userId': 'synthetic-resident',
    };
    // Keep fixture unit explicit, matching the known resident document contract.
    store.documents['supply_items/water']!['unit'] = 'bottle';
    service = FirestoreSupplyService(
      store,
      auth,
      readsEnabled: true,
      writesEnabled: true,
    );
  });
  tearDown(() => auth.close());
  test(
    'resident delivered is not receipt; real receipt atomically increases stock and audit',
    () async {
      final before = Map<String, Object?>.from(
        store.documents['supply_pledges/p1']!,
      );
      final read = await call({
        'type': 'getSupplyPledgeById',
        'pledgeId': 'p1',
      });
      expect((read['data'] as Map)['warehouseReceiptVerified'], false);
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
      final r = await call(command());
      expect(r['stockQty'], 5);
      expect(r['pledgedQty'], 5);
      expect(r['receivedQty'], 3);
      expect(r['version'], 1);
      expect(store.documents['supply_pledges/p1'], before);
      expect(
        store.documents['supply_pledge_receipts/p1']!['receivedByAdminUid'],
        FirebaseAdminFixture.uid,
      );
      expect(
        store.documents['supply_operations/receipt-op']!['pledgeId'],
        'p1',
      );
      expect(store.commits, 1);
      final detail =
          (await call({
                'type': 'getSupplyPledgeById',
                'pledgeId': 'p1',
              }))['data']
              as Map;
      expect(detail['warehouseReceiptVerified'], true);
      expect((detail['receipt'] as Map)['receivedQty'], 3);
    },
  );
  test('same command replays; new command cannot receive twice', () async {
    await call(command());
    expect((await call(command()))['replayed'], true);
    await expectLater(
      call(command(op: 'second')),
      throwsA(code('PLEDGE_RECEIPT_CONFLICT')),
    );
    await expectLater(
      call(command(op: 'second', version: 1)),
      throwsA(code('PLEDGE_RECEIPT_CONFLICT')),
    );
    expect(store.documents['supply_items/water']!['inventoryQty'], 5);
    expect(store.commits, 1);
  });
  test(
    'changed quantity or different actor cannot reuse receipt operation ID',
    () async {
      await call(command());
      await expectLater(
        call(command(qty: 4)),
        throwsA(code('SUPPLY_IDEMPOTENCY_CONFLICT')),
      );
      f.accountUid = 'another-admin';
      await expectLater(
        call(command()),
        throwsA(code('SUPPLY_IDEMPOTENCY_CONFLICT')),
      );
    },
  );
  test('simultaneous administrators only receive once', () async {
    Future<String> receive(String op) async {
      try {
        await call(command(op: op));
        return 'ok';
      } on SupplyException catch (e) {
        return e.code;
      }
    }

    final r = await Future.wait([receive('a'), receive('b')]);
    expect(r.where((e) => e == 'ok').length, 1);
    expect(r, contains('PLEDGE_RECEIPT_CONFLICT'));
    expect(store.commits, 1);
  });
  test('wrong version rejects before writing', () async {
    await expectLater(
      call(command(version: 2)),
      throwsA(code('PLEDGE_RECEIPT_CONFLICT')),
    );
    expect(store.commits, 0);
  });
  for (final qty in [null, 0, -1, 1.5, '3', 9007199254740992]) {
    test('invalid actual quantity $qty is rejected', () async {
      await expectLater(
        call(command(qty: qty)),
        throwsA(code('SUPPLY_QUANTITY_INVALID')),
      );
      expect(store.commits, 0);
    });
  }
  test('cancelled pledge rejects and does not invent receipt', () async {
    store.documents['supply_pledges/p1']!['status'] = 'cancelled';
    await expectLater(
      call(command()),
      throwsA(code('PLEDGE_RESIDENT_STATE_CONFLICT')),
    );
    expect(store.commits, 0);
  });
  test('unit mismatch and missing item reject safely', () async {
    store.documents['supply_pledges/p1']!['unit'] = 'box';
    await expectLater(
      call(command()),
      throwsA(code('SUPPLY_ITEM_METADATA_MISMATCH')),
    );
    store.documents.remove('supply_items/water');
    await expectLater(call(command()), throwsA(code('SUPPLY_ITEM_NOT_FOUND')));
    expect(store.commits, 0);
  });
  test(
    'transaction failure leaves receipt, stock and movement unchanged',
    () async {
      store.failCommit = true;
      await expectLater(
        call(command()),
        throwsA(code('SUPPLY_COMMIT_UNCONFIRMED')),
      );
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
      expect(store.documents.containsKey('supply_pledge_receipts/p1'), false);
      expect(
        store.documents.containsKey('supply_operations/receipt-op'),
        false,
      );
    },
  );
  test('unauthorized, resident role and inventory permission denied', () async {
    await expectLater(
      service.execute(null, command()),
      throwsA(isA<FirebaseAdminException>()),
    );
    f.role = 'resident';
    await expectLater(call(command()), throwsA(isA<FirebaseAdminException>()));
    f.role = 'admin';
    f.grants.remove('inventory.write');
    await expectLater(call(command()), throwsA(isA<FirebaseAdminException>()));
    expect(store.commits, 0);
  });
  test(
    'over-promise actual quantity remains separate and safe bounded addition',
    () async {
      final r = await call(command(qty: 7));
      expect(r['pledgedQty'], 5);
      expect(r['receivedQty'], 7);
      expect(r['stockQty'], 9);
    },
  );
  test(
    'writes disabled prevents receipt; original pledge remains untouched',
    () async {
      service = FirestoreSupplyService(
        store,
        auth,
        readsEnabled: true,
        writesEnabled: false,
      );
      await expectLater(
        call(command()),
        throwsA(code('SUPPLY_WRITES_DISABLED')),
      );
      expect(store.commits, 0);
    },
  );
  test(
    'list joins receipt metadata; movement includes pledge reference',
    () async {
      await call(command());
      final pledges =
          (await call({'type': 'getSupplyPledges'}))['data'] as List;
      expect((pledges.single['receipt'] as Map)['version'], 1);
      final movements =
          (await call({
                'type': 'getInventoryMovements',
                'itemId': 'water',
              }))['data']
              as List;
      expect(movements.single['type'], 'confirmSupplyPledgeReceipt');
      expect(movements.single['pledgeId'], 'p1');
      expect(movements.single['qty'], 3);
    },
  );
  test('stock overflow leaves all receipt writes absent', () async {
    store.documents['supply_items/water']!['inventoryQty'] = maxSupplyQty;
    await expectLater(
      call(command()),
      throwsA(code('SUPPLY_QUANTITY_OVERFLOW')),
    );
    expect(store.documents.containsKey('supply_pledge_receipts/p1'), false);
    expect(store.commits, 0);
  });
  test(
    'malformed existing receipt never gets overwritten or treated as new',
    () async {
      store.documents['supply_pledge_receipts/p1'] = {'version': 1};
      await expectLater(
        call(command()),
        throwsA(code('PLEDGE_RECEIPT_SCHEMA_INVALID')),
      );
      expect(store.commits, 0);
    },
  );
}
