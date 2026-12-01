import 'dart:math';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';
import 'support/memory_supply_store.dart';
import 'firestore_supply_service_test.dart' show supplyError;

class _Fixture {
  final prefix =
      's6-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
  final transport = SosEmulatorClient();
  final fixture = FirebaseAdminFixture();
  late final FirebaseAdminAuth auth = fixture.auth();
  late final store = FirestoreSupplyStore(
    project: 'demo-hucares-sos',
    reader: SosEmulatorClient(),
    writer: SosEmulatorClient(),
    emulator: Uri.parse('http://127.0.0.1:9099'),
  );
  late final service = FirestoreSupplyService(
    store,
    auth,
    readsEnabled: true,
    writesEnabled: true,
    requestIssueTracking: true,
  );
  final owned = <String>{};
  String get itemId => '$prefix-water';
  String get userId => '$prefix-resident';
  Uri uri(String path) => Uri.parse(
    'http://127.0.0.1:9099/v1/${SosEmulatorFixture.db}/documents$path',
  );
  Future<void> seed(String path, Map<String, Object?> data) async {
    owned.add(path);
    final r = await transport.post(
      uri(':commit'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name': '${SosEmulatorFixture.db}/documents/$path',
              'fields': encodeFirestoreFields(data),
            },
            'currentDocument': {'exists': false},
          },
        ],
      }),
    );
    expect(r.statusCode, 200);
  }

  Future<void> init() async {
    await seed('supply_items/$itemId', {
      ...syntheticSupplyItem(),
      'name': 'Synthetic Water $prefix',
    });
    await seed('users/$userId', {'name': 'Synthetic Resident'});
  }

  Future<Map<String, Object?>> call(Map<String, dynamic> input) async {
    if (input['clientRequestId'] is String) {
      owned.add('supply_operations/${input['clientRequestId']}');
    }
    if (input['type'] == 'addSupplyRequest') {
      owned.add('supply_requests/${input['requestId']}');
    }
    if (supplyHandlingTypes.contains(input['type'])) {
      owned.add('supply_request_handling/${input['requestId']}');
    }
    final result = await service.execute(fixture.bearer, input);
    if (input['type'] == 'addInventory' && result['itemId'] is String) {
      owned.add('supply_items/${result['itemId']}');
    }
    return result;
  }

  Map<String, dynamic> inbound(String suffix, int qty) => {
    'type': 'updateStock',
    'itemId': itemId,
    'qty': qty,
    'clientRequestId': '$prefix-$suffix',
  };
  Future<int?> stock() async => supplyCount(
    (await store.get('supply_items', itemId))!.data['inventoryQty'],
  );
  Future<void> close() async {
    try {
      for (final path in owned) {
        await transport.delete(uri('/$path'));
      }
    } finally {
      service.close();
      auth.close();
      transport.close();
    }
  }
}

void main() {
  group(
    'REAL local Firestore supply transactions, Auth is Mock',
    () {
      late _Fixture f;
      setUp(() async {
        if (Platform.environment['SOS_TEST_EMULATOR_HOST'] !=
            '127.0.0.1:9099') {
          throw StateError('Only approved local emulator');
        }
        f = _Fixture();
        await f.init();
      });
      tearDown(() async => f.close());
      test(
        'physical intake 2+3, exact replay and stored audit survive new client',
        () async {
          await f.call(f.inbound('in', 3));
          expect((await f.call(f.inbound('in', 3)))['replayed'], true);
          expect(await f.stock(), 5);
          final other = FirestoreSupplyStore(
            project: 'demo-hucares-sos',
            reader: SosEmulatorClient(),
            emulator: Uri.parse('http://127.0.0.1:9099'),
          );
          try {
            final ledger = (await other.get(
              'supply_operations',
              '${f.prefix}-in',
            ))!;
            expect(ledger.data['beforeQty'], 2);
            expect(ledger.data['afterQty'], 5);
            expect(ledger.data['createdAt'], isA<DateTime>());
            expect(
              (await other.get('supply_items', f.itemId))!.data['inventoryQty'],
              5,
            );
            final raw = await f.transport.get(
              f.uri('/supply_items/${f.itemId}'),
            );
            expect(
              jsonDecode(
                raw.body,
              )['fields']['unknownFutureField']['stringValue'],
              'preserve',
            );
          } finally {
            other.close();
          }
        },
      );
      test(
        'resident request shape, Timestamp, edits, query and cancellation are compatible',
        () async {
          final request = '${f.prefix}-request';
          await f.call({
            'type': 'addSupplyRequest',
            'requestId': request,
            'userId': f.userId,
            'itemId': f.itemId,
            'quantity': 2,
            'clientRequestId': '${f.prefix}-req',
          });
          var doc = (await f.store.get('supply_requests', request))!;
          expect(doc.data['quantity'], 2);
          expect(doc.data.containsKey('qty'), false);
          expect(doc.data.containsKey('stationId'), false);
          expect(doc.data['status'], 'pending');
          expect(doc.data['createdAt'], isA<DateTime>());
          await f.call({
            'type': 'updateSupplyRequest',
            'requestId': request,
            'qty': 4,
            'expectedQuantity': 2,
            'clientRequestId': '${f.prefix}-edit',
          });
          expect(
            (await f.store.get(
              'supply_items',
              f.itemId,
            ))!.data['totalRequestedQty'],
            4,
          );
          await f.call({
            'type': 'updateSupplyRequestStatus',
            'requestId': request,
            'status': 'cancelled',
            'clientRequestId': '${f.prefix}-cancel',
          });
          final detail = await f.call({
            'type': 'getSupplyRequestById',
            'requestId': request,
          });
          expect((detail['data'] as Map)['status'], 'cancelled');
          expect((detail['data'] as Map)['createdAt'], isA<String>());
          doc = (await f.store.get('supply_requests', request))!;
          expect(doc.data['userId'], f.userId);
          expect(await f.stock(), 2);
        },
      );
      test(
        'pledge record with delivered label is not a warehouse receipt',
        () async {
          final pledge = '${f.prefix}-pledge';
          await f.seed('supply_pledges/$pledge', {
            'userId': f.userId,
            'userName': 'Synthetic',
            'itemId': f.itemId,
            'itemName': 'Synthetic Water ${f.prefix}',
            'unit': '瓶',
            'qty': 10,
            'status': 'delivered',
            'pledgedAt': DateTime.utc(2026, 11, 22),
          });
          final detail = await f.call({
            'type': 'getSupplyPledgeById',
            'pledgeId': pledge,
          });
          expect((detail['data'] as Map)['qty'], 10);
          expect((detail['data'] as Map)['warehouseReceiptVerified'], false);
          expect(await f.stock(), 2);
        },
      );
      test(
        'simultaneous identical intake and competing issues apply at most once',
        () async {
          final receipts = await Future.wait([
            f.call(f.inbound('same', 3)),
            f.call(f.inbound('same', 3)),
          ]);
          expect(receipts.where((r) => r['replayed'] == true), hasLength(1));
          expect(await f.stock(), 5);
          Future<String> issue(String suffix) async {
            try {
              await f.call({
                'type': 'issueInventory',
                'itemId': f.itemId,
                'qty': 4,
                'clientRequestId': '${f.prefix}-$suffix',
              });
              return 'ok';
            } on SupplyException catch (e) {
              return e.code;
            }
          }

          final result = await Future.wait([issue('out-a'), issue('out-b')]);
          expect(
            result.where((s) => s == 'ok'),
            hasLength(1),
            reason: 'Outcomes: $result',
          );
          expect(result, contains('INSUFFICIENT_STOCK'));
          expect(await f.stock(), 1);
        },
      );
      test(
        'new item identity and quantity remain unique across concurrent creates',
        () async {
          final command = {
            'type': 'addInventory',
            'name': 'Synthetic New ${f.prefix}',
            'unit': '包',
            'category': '食品飲水',
            'stockQty': 2,
          };
          final results = await Future.wait([
            f.call({...command, 'clientRequestId': '${f.prefix}-new-a'}),
            f.call({...command, 'clientRequestId': '${f.prefix}-new-b'}),
          ]);
          expect(results[0]['itemId'], results[1]['itemId']);
          expect(
            (await f.store.get(
              'supply_items',
              results[0]['itemId'] as String,
            ))!.data['inventoryQty'],
            4,
          );
        },
      );
      test(
        'A mode persists handling and history without changing inventory or resident data',
        () async {
          final request = '${f.prefix}-handling';
          await f.call({
            'type': 'addSupplyRequest',
            'requestId': request,
            'userId': f.userId,
            'itemId': f.itemId,
            'qty': 1,
            'clientRequestId': '${f.prefix}-create',
          });
          await f.call({
            'type': 'startSupplyRequestProcessing',
            'requestId': request,
            'expectedVersion': 0,
            'clientRequestId': '${f.prefix}-start',
          });
          await f.call({
            'type': 'issueInventory',
            'requestId': request,
            'itemId': f.itemId,
            'unit': '瓶',
            'qty': 1,
            'expectedIssueVersion': 0,
            'clientRequestId': '${f.prefix}-linked-issue',
          });
          f.owned.add('supply_request_issues/$request');
          expect(await f.stock(), 1);
          await f.call({
            'type': 'completeSupplyRequestProcessing',
            'requestId': request,
            'expectedVersion': 1,
            'clientRequestId': '${f.prefix}-done',
          });
          expect(await f.stock(), 1);
          final raw = (await f.store.get('supply_requests', request))!;
          expect(raw.data['status'], 'pending');
          expect(raw.data.containsKey('handling'), false);
          final detail = await f.call({
            'type': 'getSupplyRequestById',
            'requestId': request,
          });
          final handling = (detail['data'] as Map)['handling'] as Map;
          expect(handling['status'], 'completed');
          expect(handling['version'], 2);
          for (final phase in ['started', 'completed']) {
            expect(handling['${phase}At'], isA<String>());
            expect(handling['${phase}ByAdminUid'], FirebaseAdminFixture.uid);
          }
          final page = await f.call({
            'type': 'getSupplyRequestDetails',
            'handlingStatus': 'completed',
          });
          expect(
            (page['data'] as List).where((r) => r['requestId'] == request),
            hasLength(1),
          );
          expect(
            (await f.store.get(
              'supply_operations',
              '${f.prefix}-done',
            ))!.data['requestId'],
            request,
          );
        },
      );
      test(
        'two administrators cannot complete the same request twice in real Firestore',
        () async {
          final request = '${f.prefix}-race-request';
          await f.call({
            'type': 'addSupplyRequest',
            'requestId': request,
            'userId': f.userId,
            'itemId': f.itemId,
            'qty': 1,
            'clientRequestId': '${f.prefix}-create',
          });
          await f.call({
            'type': 'startSupplyRequestProcessing',
            'requestId': request,
            'expectedVersion': 0,
            'clientRequestId': '${f.prefix}-start',
          });
          await f.call({
            'type': 'issueInventory',
            'requestId': request,
            'itemId': f.itemId,
            'unit': '瓶',
            'qty': 1,
            'expectedIssueVersion': 0,
            'clientRequestId': '${f.prefix}-linked-issue',
          });
          f.owned.add('supply_request_issues/$request');
          final otherFixture = FirebaseAdminFixture()
            ..accountUid = 'other-synthetic-admin';
          final otherAuth = otherFixture.auth();
          final other = FirestoreSupplyService(
            f.store,
            otherAuth,
            readsEnabled: true,
            writesEnabled: true,
            requestIssueTracking: true,
          );
          Future<String> issue(
            FirestoreSupplyService service,
            String bearer,
            String op,
          ) async {
            f.owned.add('supply_operations/$op');
            try {
              await service.execute(bearer, {
                'type': 'completeSupplyRequestProcessing',
                'requestId': request,
                'expectedVersion': 1,
                'clientRequestId': op,
              });
              return 'ok';
            } on SupplyException catch (e) {
              return e.code;
            }
          }

          try {
            final results = await Future.wait([
              issue(f.service, f.fixture.bearer, '${f.prefix}-out-a'),
              issue(other, otherFixture.bearer, '${f.prefix}-out-b'),
            ]);
            expect(
              results.where((r) => r == 'ok'),
              hasLength(1),
              reason: 'Outcomes: $results',
            );
            expect(await f.stock(), 1);
            expect(
              (await f.store.get(
                'supply_request_handling',
                request,
              ))!.data['version'],
              2,
            );
          } finally {
            otherAuth.close();
          }
        },
      );
      test(
        'handling and audit roll back together when second write fails',
        () async {
          final request = '${f.prefix}-atomic-request',
              op = '${f.prefix}-existing-audit';
          await f.call({
            'type': 'addSupplyRequest',
            'requestId': request,
            'userId': f.userId,
            'itemId': f.itemId,
            'qty': 1,
            'clientRequestId': '${f.prefix}-create',
          });
          await f.call({
            'type': 'startSupplyRequestProcessing',
            'requestId': request,
            'expectedVersion': 0,
            'clientRequestId': '${f.prefix}-start',
          });
          await f.seed('supply_operations/$op', {'type': 'sentinel'});
          await expectLater(
            f.store.transaction((tx) async {
              final handling = (await tx.get(
                'supply_request_handling',
                request,
              ))!;
              tx.update('supply_request_handling', handling, {
                'version': 2,
                'status': 'completed',
              });
              tx.create('supply_operations', op, {
                'type': 'completeSupplyRequestProcessing',
              });
            }),
            throwsA(supplyError('SUPPLY_RETRY_REQUIRED')),
          );
          expect(await f.stock(), 2);
          expect(
            (await f.store.get(
              'supply_request_handling',
              request,
            ))!.data['version'],
            1,
          );
        },
      );
      test(
        'Firestore second-write failure rolls back first stock write',
        () async {
          final op = '${f.prefix}-existing';
          await f.seed('supply_operations/$op', {'type': 'sentinel'});
          await expectLater(
            f.store.transaction((tx) async {
              final doc = (await tx.get('supply_items', f.itemId))!;
              tx.update('supply_items', doc, {'inventoryQty': 999});
              tx.create('supply_operations', op, {'type': 'updateStock'});
            }),
            throwsA(supplyError('SUPPLY_RETRY_REQUIRED')),
          );
          expect(await f.stock(), 2);
          expect(
            (await f.store.get('supply_operations', op))!.data['type'],
            'sentinel',
          );
        },
      );
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] == null
        ? 'Requires REAL local Firestore at 127.0.0.1:9099; never cloud'
        : false,
  );
}
