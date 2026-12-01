import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';
import 'step104_mesh_supply_test.dart' show packet, online;

class BeginHookClient extends http.BaseClient {
  final SosEmulatorClient inner;
  Future<void> Function()? beforeBegin;
  BeginHookClient(String project) : inner = SosEmulatorClient(project: project);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith(':beginTransaction') && beforeBegin != null) {
      final hook = beforeBegin!;
      beforeBegin = null;
      await hook();
    }
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}

class Fixture {
  final project = 'demo-s104-${DateTime.now().microsecondsSinceEpoch}';
  late final client = SosEmulatorClient(project: project),
      writer = BeginHookClient(project);
  final f = FirebaseAdminFixture();
  late final store = FirestoreSupplyStore(
    project: project,
    reader: SosEmulatorClient(project: project),
    writer: writer,
    emulator: Uri.parse('http://127.0.0.1:9099'),
  );
  late final service = FirestoreSupplyService(
    store,
    f.auth(),
    readsEnabled: true,
    writesEnabled: true,
    requestIssueTracking: true,
  );
  static const pledge = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  late Map<String, Object?> request = {
    'userId': 'resident',
    'userName': '合成居民',
    'itemId': 'water',
    'itemName': '合成水',
    'unit': '瓶',
    'quantity': 3,
    'status': 'pending',
    'createdAt': DateTime.utc(2026, 11, 25),
  };
  late Map<String, Object?> donation = {
    'userId': 'donor',
    'userName': '合成捐贈者',
    'itemId': 'water',
    'itemName': '合成水',
    'unit': '瓶',
    'qty': 5,
    'status': 'delivered',
    'pledgedAt': DateTime.utc(2026, 11, 25),
  };
  Future<void> source(
    String path,
    Map<String, Object?> data, {
    bool fresh = true,
  }) async {
    final fields = encodeFirestoreFields(data);
    if (path.startsWith('mesh_supply_packets/')) {
      fields['rawPacket'] = {'bytesValue': 'AQID'};
    }
    final r = await client.post(
      Uri.parse(
        'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents:commit',
      ),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name': 'projects/$project/databases/(default)/documents/$path',
              'fields': fields,
            },
            'currentDocument': {'exists': !fresh},
          },
        ],
      }),
    );
    expect(r.statusCode, 200);
  }

  Future<void> seed() async {
    await source('supply_items/water', {
      'name': '合成水',
      'category': '飲水',
      'unit': '瓶',
      'inventoryQty': 2,
      'totalRequestedQty': 3,
      'totalPledgedQty': 5,
    });
    await source('supply_requests/$online', request);
    await source('supply_pledges/$pledge', donation);
  }

  Future<Map<String, Object?>> call(String type, Map<String, dynamic> input) =>
      service.execute(f.bearer, {'type': type, ...input});
  Future<int> stock() async =>
      (await store.get('supply_items', 'water'))!.data['inventoryQty'] as int;
  void close() {
    store.close();
    client.close();
    service.auth.close();
  }
}

void main() {
  late Fixture f;
  final enabled =
      Platform.environment['SOS_TEST_EMULATOR_HOST'] == '127.0.0.1:9099';
  setUp(() async {
    f = Fixture();
    if (enabled) await f.seed();
  });
  tearDown(() => f.close());
  test(
    'Android documents plus full receipt, partial issue, A handling, idempotency and audit remain independent',
    () async {
      expect(await f.stock(), 2);
      final receipt = {
        'pledgeId': Fixture.pledge,
        'receivedQty': 3,
        'expectedVersion': 0,
        'clientRequestId': 'receive',
      };
      await f.call('confirmSupplyPledgeReceipt', receipt);
      await f.call('confirmSupplyPledgeReceipt', receipt);
      expect(await f.stock(), 5);
      await f.call('startSupplyRequestProcessing', {
        'requestId': online,
        'expectedVersion': 0,
        'clientRequestId': 'start',
      });
      expect(await f.stock(), 5);
      await f.call('issueInventory', {
        'requestId': online,
        'itemId': 'water',
        'unit': '瓶',
        'qty': 2,
        'expectedIssueVersion': 0,
        'clientRequestId': 'issue-two',
      });
      await expectLater(
        f.call('completeSupplyRequestProcessing', {
          'requestId': online,
          'expectedVersion': 1,
          'clientRequestId': 'early',
        }),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SUPPLY_REQUEST_NOT_FULLY_ISSUED',
          ),
        ),
      );
      final last = {
        'requestId': online,
        'itemId': 'water',
        'unit': '瓶',
        'qty': 1,
        'expectedIssueVersion': 1,
        'clientRequestId': 'issue-last',
      };
      await f.call('issueInventory', last);
      await f.call('issueInventory', last);
      expect(await f.stock(), 2);
      await f.call('completeSupplyRequestProcessing', {
        'requestId': online,
        'expectedVersion': 1,
        'clientRequestId': 'complete',
      });
      expect(await f.stock(), 2);
      expect((await f.store.get('supply_requests', online))!.data, f.request);
      expect(
        (await f.store.get('supply_pledges', Fixture.pledge))!.data,
        f.donation,
      );
      final r = (await f.store.get(
        'supply_pledge_receipts',
        Fixture.pledge,
      ))!.data;
      expect(r['pledgedQty'], 5);
      expect(r['receivedQty'], 3);
      expect(r['receivedByAdminUid'], FirebaseAdminFixture.uid);
      expect(r['receivedAt'], isNotNull);
      final op = (await f.store.get('supply_operations', 'issue-last'))!.data;
      expect(op['actorFirebaseUid'], FirebaseAdminFixture.uid);
      expect(op['createdAt'], isNotNull);
      expect(op['beforeQty'], 3);
      expect(op['afterQty'], 2);
    },
    skip: !enabled ? 'Explicit local Emulator required' : false,
  );
  test(
    'resident cancel wins after admin preflight, transaction rechecks parent without reserving/issuing',
    () async {
      f.writer.beforeBegin = () async {
        f.request['status'] = 'cancelled';
        await f.source('supply_requests/$online', f.request, fresh: false);
      };
      await expectLater(
        f.call('startSupplyRequestProcessing', {
          'requestId': online,
          'expectedVersion': 0,
          'clientRequestId': 'cancel-race',
        }),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SUPPLY_RESIDENT_STATE_CONFLICT',
          ),
        ),
      );
      expect(await f.stock(), 2);
      expect(await f.store.get('supply_request_handling', online), null);
      expect(await f.store.get('supply_operations', 'cancel-race'), null);
    },
    skip: !enabled ? 'Explicit local Emulator required' : false,
  );
  test(
    'donor cancel before transaction denies receipt, stock and ledger remain atomic',
    () async {
      f.writer.beforeBegin = () async {
        f.donation['status'] = 'cancelled';
        await f.source(
          'supply_pledges/${Fixture.pledge}',
          f.donation,
          fresh: false,
        );
      };
      await expectLater(
        f.call('confirmSupplyPledgeReceipt', {
          'pledgeId': Fixture.pledge,
          'receivedQty': 3,
          'expectedVersion': 0,
          'clientRequestId': 'cancel-receipt',
        }),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'PLEDGE_RESIDENT_STATE_CONFLICT',
          ),
        ),
      );
      expect(await f.stock(), 2);
      expect(await f.store.get('supply_pledge_receipts', Fixture.pledge), null);
      expect(await f.store.get('supply_operations', 'cancel-receipt'), null);
    },
    skip: !enabled ? 'Explicit local Emulator required' : false,
  );
  test(
    'real REST mesh masks raw bytes, links UUID, repeated transport creates no orders or stock; mesh writer denied',
    () async {
      for (final value in ['1', '2']) {
        final id = value.padLeft(32, '0');
        await f.source('mesh_supply_packets/$id', packet(id));
      }
      final r = await f.call('getMeshSupplyPackets', {'limit': 1});
      final next = await f.call('getMeshSupplyPackets', {
        'limit': 1,
        'pageToken': r['nextPageToken'],
      });
      final a = (r['data'] as List).single, b = (next['data'] as List).single;
      expect(a['dedupKey'], b['dedupKey']);
      expect(a['onlineRecord']['id'], online);
      expect(a['onlineRecord']['userId'], 'resident');
      expect(jsonEncode(r), isNot(contains('AQID')));
      expect(jsonEncode(r), isNot(contains('rawPacket')));
      expect(await f.stock(), 2);
      await expectLater(
        f.store.transaction((tx) async {
          tx.create(
            'mesh_supply_packets',
            '3'.padLeft(32, '0'),
            packet('3'.padLeft(32, '0')),
          );
          return true;
        }),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SUPPLY_DOCUMENT_READ_ONLY',
          ),
        ),
      );
    },
    skip: !enabled ? 'Explicit local Emulator required' : false,
  );
}
