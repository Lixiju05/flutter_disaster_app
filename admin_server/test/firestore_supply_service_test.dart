import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';

Matcher supplyError(String code) =>
    isA<SupplyException>().having((e) => e.code, 'code', code);
void main() {
  late FirebaseAdminFixture fixture;
  late FirebaseAdminAuth auth;
  late MemorySupplyStore store;
  late FirestoreSupplyService service;
  Future<Map<String, Object?>> call(Map<String, dynamic> input) =>
      service.execute(fixture.bearer, input);
  Map<String, dynamic> inbound(String op, int qty) => {
    'type': 'updateStock',
    'itemId': 'water',
    'qty': qty,
    'clientRequestId': op,
  };
  setUp(() {
    fixture = FirebaseAdminFixture();
    auth = fixture.auth();
    store = MemorySupplyStore();
    store.documents['supply_items/water'] = syntheticSupplyItem();
    store.documents['users/resident-1'] = {
      'name': 'Synthetic resident',
      'medicalInfo': 'DO_NOT_COPY',
    };
    service = FirestoreSupplyService(
      store,
      auth,
      readsEnabled: true,
      writesEnabled: true,
    );
  });
  tearDown(() => auth.close());
  test('2 + 3 = 5, idempotent retry and audit commit together', () async {
    expect((await call(inbound('receipt-1', 3)))['stockQty'], 5);
    expect((await call(inbound('receipt-1', 3)))['replayed'], true);
    expect(store.commits, 1);
    expect(store.documents['supply_items/water']!['inventoryQty'], 5);
    final receipt = store.documents['supply_operations/receipt-1']!;
    expect(receipt['actorFirebaseUid'], FirebaseAdminFixture.uid);
    expect(receipt['beforeQty'], 2);
    expect(receipt['afterQty'], 5);
    expect(receipt.containsKey('userName'), false);
  });
  test('concurrent additions do not lose stock updates', () async {
    await Future.wait([call(inbound('in-1', 3)), call(inbound('in-2', 4))]);
    expect(store.documents['supply_items/water']!['inventoryQty'], 9);
    expect(store.commits, 2);
  });
  test(
    'concurrent physical issues cannot overdraw; no donor or request marked delivered',
    () async {
      Future<String> issue(String op) async {
        try {
          await call({
            'type': 'issueInventory',
            'itemId': 'water',
            'qty': 2,
            'clientRequestId': op,
          });
          return 'ok';
        } on SupplyException catch (e) {
          return e.code;
        }
      }

      final result = await Future.wait([issue('out-1'), issue('out-2')]);
      expect(result.where((r) => r == 'ok'), hasLength(1));
      expect(result, contains('INSUFFICIENT_STOCK'));
      expect(store.documents['supply_items/water']!['inventoryQty'], 0);
      expect(store.commits, 1);
    },
  );
  test('same ID with changed command or actor is rejected', () async {
    await call(inbound('receipt-1', 3));
    await expectLater(
      call(inbound('receipt-1', 4)),
      throwsA(supplyError('SUPPLY_IDEMPOTENCY_CONFLICT')),
    );
    fixture.accountUid = 'another-synthetic-admin';
    await expectLater(
      call(inbound('receipt-1', 3)),
      throwsA(supplyError('SUPPLY_IDEMPOTENCY_CONFLICT')),
    );
    expect(store.commits, 1);
  });
  for (final bad in [null, 0, -1, 1.5, '3', true, 9007199254740992]) {
    test('invalid quantity $bad never changes stock', () async {
      await expectLater(
        call({...inbound('invalid', 1), 'qty': bad}),
        throwsA(supplyError('SUPPLY_QUANTITY_INVALID')),
      );
      expect(store.commits, 0);
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
    });
  }
  test(
    'overflow and malformed existing stock never fall back to old stockQty',
    () async {
      store.documents['supply_items/water']!['inventoryQty'] = maxSupplyQty;
      await expectLater(
        call(inbound('overflow', 1)),
        throwsA(supplyError('SUPPLY_QUANTITY_OVERFLOW')),
      );
      store.documents['supply_items/water']!
        ..remove('inventoryQty')
        ..['stockQty'] = 100;
      await expectLater(
        call(inbound('malformed', 1)),
        throwsA(supplyError('SUPPLY_ITEM_SCHEMA_INVALID')),
      );
      final page = await call({'type': 'getInventory'});
      expect((page['data'] as List).single['stockQty'], null);
      expect(store.commits, 0);
    },
  );
  test(
    'add item merges same name/unit, separates different units, preserves unknown fields',
    () async {
      Map<String, dynamic> create(String op, String unit) => {
        'type': 'addInventory',
        'name': 'Synthetic water',
        'unit': unit,
        'category': '食品飲水',
        'stockQty': 3,
        'neededQty': 0,
        'clientRequestId': op,
      };
      expect((await call(create('same-unit', '瓶')))['itemId'], 'water');
      final newUnit = await call(create('new-unit', '箱'));
      expect(newUnit['itemId'], isNot('water'));
      expect(newUnit['stockQty'], 3);
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
      expect(
        store.documents['supply_items/water']!['unknownFutureField'],
        'preserve',
      );
      await expectLater(
        call({...inbound('unit-mismatch', 1), 'unit': '箱'}),
        throwsA(supplyError('SUPPLY_ITEM_METADATA_MISMATCH')),
      );
    },
  );
  test(
    'new item concurrency uses stable identity and does not duplicate quantities',
    () async {
      final command = {
        'type': 'addInventory',
        'name': 'Synthetic new',
        'unit': '包',
        'category': '食品飲水',
        'stockQty': 2,
      };
      final results = await Future.wait([
        call({...command, 'clientRequestId': 'new-1'}),
        call({...command, 'clientRequestId': 'new-2'}),
      ]);
      expect(results[0]['itemId'], results[1]['itemId']);
      expect(
        store
            .documents['supply_items/${results[0]['itemId']}']!['inventoryQty'],
        4,
      );
    },
  );
  test(
    'request creation and quantity edit preserve resident schema and aggregate atomically',
    () async {
      final command = {
        'type': 'addSupplyRequest',
        'requestId': 'request-1',
        'userId': 'resident-1',
        'itemId': 'water',
        'qty': 3,
        'clientRequestId': 'req-create',
      };
      await call(command);
      await call(command);
      final request = store.documents['supply_requests/request-1']!;
      expect(
        request.keys,
        unorderedEquals([
          'userId',
          'userName',
          'itemId',
          'itemName',
          'unit',
          'quantity',
          'status',
          'createdAt',
        ]),
      );
      expect(request['userName'], 'Synthetic resident');
      expect(request['quantity'], 3);
      expect(request['status'], 'pending');
      expect(store.documents['supply_items/water']!['totalRequestedQty'], 3);
      await call({
        'type': 'updateSupplyRequest',
        'requestId': 'request-1',
        'quantity': 5,
        'expectedQuantity': 3,
        'clientRequestId': 'req-edit',
      });
      expect(store.documents['supply_requests/request-1']!['quantity'], 5);
      expect(store.documents['supply_items/water']!['totalRequestedQty'], 5);
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
    },
  );
  test(
    'missing UID, wrong unit, stale quantity and unknown fields fail without partial requests',
    () async {
      final command = {
        'type': 'addSupplyRequest',
        'requestId': 'request-1',
        'userId': 'missing',
        'itemId': 'water',
        'quantity': 2,
        'clientRequestId': 'req',
      };
      await expectLater(
        call(command),
        throwsA(supplyError('SUPPLY_ITEM_OR_USER_NOT_FOUND')),
      );
      await expectLater(
        call({...command, 'userId': 'resident-1', 'unit': '箱'}),
        throwsA(supplyError('SUPPLY_ITEM_METADATA_MISMATCH')),
      );
      await expectLater(
        call({...command, 'adminId': 1}),
        throwsA(supplyError('SUPPLY_ARGUMENT_INVALID')),
      );
      expect(store.commits, 0);
      expect(store.documents.containsKey('supply_requests/request-1'), false);
    },
  );
  test(
    'cancel preserves original aggregate semantics; cannot fake fulfilled or SQLite dispatch states',
    () async {
      await call({
        'type': 'addSupplyRequest',
        'requestId': 'r1',
        'userId': 'resident-1',
        'itemId': 'water',
        'qty': 2,
        'clientRequestId': 'add-r',
      });
      await expectLater(
        call({
          'type': 'updateSupplyRequestStatus',
          'requestId': 'r1',
          'status': 'fulfilled',
          'clientRequestId': 'close-r',
        }),
        throwsA(supplyError('SUPPLY_FULFILLMENT_CONTRACT_REQUIRED')),
      );
      await call({
        'type': 'updateSupplyRequestStatus',
        'requestId': 'r1',
        'status': 'cancelled',
        'clientRequestId': 'cancel-r',
      });
      expect(store.documents['supply_items/water']!['totalRequestedQty'], 2);
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
      await expectLater(
        call({'type': 'batchDispatchSupplyRequests', 'requestId': 'r1'}),
        throwsA(supplyError('SUPPLY_WORKFLOW_CONTRACT_REQUIRED')),
      );
    },
  );
  test(
    'donation declaration or delivered label never credits physical inventory; legacy pledges not mixed',
    () async {
      store.documents['supply_pledges/pledge-1'] = {
        'qty': 10,
        'itemId': 'water',
        'unit': '瓶',
        'status': 'delivered',
      };
      store.documents['pledges/legacy'] = {
        'quantity': 999,
        'status': 'received',
      };
      final page = await call({'type': 'getSupplyPledges'});
      expect(page['data'], hasLength(1));
      expect(page['collection'], 'supply_pledges');
      expect((page['data'] as List).single['warehouseReceiptVerified'], false);
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
      expect(store.commits, 0);
    },
  );
  test(
    'empty filtered page retains cursor and missing document is 404',
    () async {
      store.documents['supply_pledges/a'] = {'qty': 1, 'status': 'pledged'};
      store.documents['supply_pledges/b'] = {'qty': 2, 'status': 'delivered'};
      final page = await call({
        'type': 'getSupplyPledges',
        'status': 'delivered',
        'limit': 1,
      });
      expect(page['data'], isEmpty);
      expect(page['nextPageToken'], isNotNull);
      expect(
        (await call({
          'type': 'getSupplyPledges',
          'status': 'delivered',
          'limit': 1,
          'pageToken': page['nextPageToken'],
        }))['data'],
        hasLength(1),
      );
      await expectLater(
        call({'type': 'getSupplyPledgeById', 'pledgeId': 'missing'}),
        throwsA(supplyError('SUPPLY_NOT_FOUND')),
      );
    },
  );
  test('commit failure leaves stock, request and receipt unchanged', () async {
    store.failCommit = true;
    await expectLater(
      call(inbound('failed-stock', 3)),
      throwsA(supplyError('SUPPLY_COMMIT_UNCONFIRMED')),
    );
    await expectLater(
      call({
        'type': 'addSupplyRequest',
        'userId': 'resident-1',
        'itemId': 'water',
        'qty': 2,
        'requestId': 'failed-request',
        'clientRequestId': 'failed-req',
      }),
      throwsA(supplyError('SUPPLY_COMMIT_UNCONFIRMED')),
    );
    expect(store.documents['supply_items/water']!['inventoryQty'], 2);
    expect(store.documents['supply_items/water']!['totalRequestedQty'], 0);
    expect(
      store.documents.keys.any(
        (p) =>
            p.startsWith('supply_operations/') ||
            p.startsWith('supply_requests/'),
      ),
      false,
    );
  });
  test(
    'permissions, resident rejection, feature gate, center and publication guards',
    () async {
      fixture.role = 'resident';
      await expectLater(
        call({'type': 'getInventory'}),
        throwsA(isA<FirebaseAdminException>()),
      );
      expect(store.calls, 0);
      fixture.role = 'admin';
      fixture.grants = {'supply.read'};
      await expectLater(
        call(inbound('denied', 3)),
        throwsA(isA<FirebaseAdminException>()),
      );
      fixture.grants = {...FirebaseAdminAuth.permissions};
      await expectLater(
        call({'type': 'getStationInventory', 'stationId': 'S001'}),
        throwsA(supplyError('SINGLE_CENTER_ONLY')),
      );
      await expectLater(
        call({'type': 'updateNeeded', 'itemId': 'water', 'neededQty': 10}),
        throwsA(supplyError('MANAGEMENT_DEMAND_CONTRACT_REQUIRED')),
      );
      final readOnly = FirestoreSupplyService(store, auth, readsEnabled: true);
      await expectLater(
        readOnly.execute(fixture.bearer, inbound('disabled', 3)),
        throwsA(supplyError('SUPPLY_WRITES_DISABLED')),
      );
      expect(store.commits, 0);
    },
  );
}
