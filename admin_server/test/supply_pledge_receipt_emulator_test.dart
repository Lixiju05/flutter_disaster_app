import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';

class _FailCommit extends http.BaseClient {
  final inner = SosEmulatorClient();
  bool fail = false;
  int rollbacks = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (fail && r.url.path.endsWith(':commit')) {
      return http.StreamedResponse(Stream.value(utf8.encode('{}')), 503);
    }
    if (r.url.path.endsWith(':rollback')) rollbacks++;
    return inner.send(r);
  }

  @override
  void close() => inner.close();
}

void main() {
  group(
    'real local receipt transactions (synthetic Auth fixture)',
    () {
      late String prefix;
      late SosEmulatorClient client;
      late _FailCommit writer;
      late FirestoreSupplyStore store;
      late FirebaseAdminFixture f, g;
      late FirestoreSupplyService service, other;
      const database = 'projects/demo-hucares-sos/databases/(default)';
      Map<String, dynamic> command(String suffix) => {
        'type': 'confirmSupplyPledgeReceipt',
        'pledgeId': prefix,
        'receivedQty': 3,
        'expectedVersion': 0,
        'clientRequestId': '$prefix-$suffix',
      };
      setUp(() async {
        expect(
          Platform.environment['SOS_TEST_EMULATOR_HOST'],
          '127.0.0.1:9099',
        );
        prefix =
            'receipt-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
        client = SosEmulatorClient();
        writer = _FailCommit();
        store = FirestoreSupplyStore(
          project: 'demo-hucares-sos',
          reader: SosEmulatorClient(),
          writer: writer,
          emulator: Uri.parse('http://127.0.0.1:9099'),
        );
        f = FirebaseAdminFixture();
        g = FirebaseAdminFixture()..accountUid = 'second-synthetic-admin';
        service = FirestoreSupplyService(
          store,
          f.auth(),
          readsEnabled: true,
          writesEnabled: true,
        );
        other = FirestoreSupplyService(
          store,
          g.auth(),
          readsEnabled: true,
          writesEnabled: true,
        );
        final r = await client.post(
          Uri.parse('http://127.0.0.1:9099/v1/$database/documents:commit'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'writes': [
              for (final entry in {
                'supply_items/$prefix': {
                  'name': 'Local receipt item',
                  'unit': 'bottle',
                  'inventoryQty': 2,
                  'totalRequestedQty': 0,
                  'totalPledgedQty': 5,
                },
                'supply_pledges/$prefix': {
                  'itemId': prefix,
                  'unit': 'bottle',
                  'qty': 5,
                  'status': 'delivered',
                },
              }.entries)
                {
                  'update': {
                    'name': '$database/documents/${entry.key}',
                    'fields': encodeFirestoreFields(entry.value),
                  },
                  'currentDocument': {'exists': false},
                },
            ],
          }),
        );
        expect(r.statusCode, 200);
      });
      tearDown(() {
        service.auth.close();
        other.auth.close();
        store.close();
        client.close();
      });
      test(
        'pledged receipt is atomic, idempotent and does not invent delivered state',
        () async {
          final response = await client.patch(
            Uri.parse(
              'http://127.0.0.1:9099/v1/$database/documents/supply_pledges/$prefix?updateMask.fieldPaths=status',
            ),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'fields': {
                'status': {'stringValue': 'pledged'},
              },
            }),
          );
          expect(response.statusCode, 200);
          final result = await service.execute(f.bearer, command('pledged'));
          expect(result['stockQty'], 5);
          expect(result['receivedQty'], 3);
          expect(
            (await store.get('supply_pledges', prefix))!.data['status'],
            'pledged',
          );
          expect(
            (await service.execute(f.bearer, command('pledged')))['replayed'],
            true,
          );
          expect(
            (await store.get('supply_items', prefix))!.data['inventoryQty'],
            5,
          );
        },
      );
      test(
        'two administrators race: receipt, stock and history commit exactly once',
        () async {
          Future<String> run(
            FirestoreSupplyService s,
            String bearer,
            String suffix,
          ) async {
            try {
              await s.execute(bearer, command(suffix));
              return 'ok';
            } on SupplyException catch (e) {
              return e.code;
            }
          }

          final results = await Future.wait([
            run(service, f.bearer, 'one'),
            run(other, g.bearer, 'two'),
          ]);
          expect(results.where((e) => e == 'ok').length, 1);
          expect(results, contains('PLEDGE_RECEIPT_CONFLICT'));
          expect(
            (await store.get('supply_items', prefix))!.data['inventoryQty'],
            5,
          );
          final receipt = (await store.get(
            'supply_pledge_receipts',
            prefix,
          ))!.data;
          expect(receipt['receivedQty'], 3);
          expect(receipt['pledgedQty'], 5);
          expect(receipt['receivedAt'], isA<DateTime>());
          expect([
            FirebaseAdminFixture.uid,
            'second-synthetic-admin',
          ], contains(receipt['receivedByAdminUid']));
          final won = receipt['operationId'] as String;
          expect(
            (await store.get('supply_operations', won))!.data['pledgeId'],
            prefix,
          );
          final original = (await store.get('supply_pledges', prefix))!.data;
          expect(original['qty'], 5);
          expect(original['status'], 'delivered');
        },
      );
      test(
        'injected transport commit failure rolls back real Emulator transaction; retry is safe',
        () async {
          writer.fail = true;
          await expectLater(
            service.execute(f.bearer, command('rollback')),
            throwsA(
              isA<SupplyException>().having(
                (e) => e.code,
                'code',
                'SUPPLY_COMMIT_UNCONFIRMED',
              ),
            ),
          );
          expect(writer.rollbacks, 1);
          expect(
            (await store.get('supply_items', prefix))!.data['inventoryQty'],
            2,
          );
          expect(await store.get('supply_pledge_receipts', prefix), null);
          expect(
            await store.get('supply_operations', '$prefix-rollback'),
            null,
          );
          writer.fail = false;
          await service.execute(f.bearer, command('rollback'));
          final replay = await service.execute(f.bearer, command('rollback'));
          expect(replay['replayed'], true);
          expect(
            (await store.get('supply_items', prefix))!.data['inventoryQty'],
            5,
          );
        },
      );
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] == null
        ? 'local Emulator opt-in required'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
