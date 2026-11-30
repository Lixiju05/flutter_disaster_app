import 'dart:convert';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/supply_firestore/mesh_supply_reader.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';

const exchange = 'aaaaaaaaaaaa4aaa8aaaaaaaaaaaaaaa';
const online = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
Map<String, Object?> packet(String id) => {
  'schemaVersion': 1,
  'packetId': id,
  'exchangeId': exchange,
  'action': 'request',
  'originPeerId': '0123456789abcdef',
  'itemId': 'water',
  'itemName': '合成水',
  'quantity': 3,
  'unit': '瓶',
  'createdAt': DateTime.utc(2026, 11, 25),
  'uploadedAt': DateTime.utc(2026, 11, 25),
  'gatewayUid': 'gateway-not-owner',
  'rawPacket': 'DO_NOT_EXPOSE_RAW',
};
void main() {
  late MemorySupplyStore store;
  late FirebaseAdminFixture f;
  late FirestoreSupplyService service;
  setUp(() {
    store = MemorySupplyStore();
    f = FirebaseAdminFixture();
    service = FirestoreSupplyService(
      store,
      f.auth(),
      readsEnabled: true,
      writesEnabled: true,
    );
  });
  tearDown(() => service.auth.close());
  Future<Map<String, Object?>> read([Map<String, dynamic> extra = const {}]) =>
      service.execute(f.bearer, {'type': 'getMeshSupplyPackets', ...extra});
  test(
    'Android UUID canonical, compact and uppercase normalize without guessing',
    () {
      expect(normalizeExchangeId(online.toUpperCase()), exchange);
      expect(canonicalExchangeId(exchange), online);
      for (final raw in ['bad-id', '../users', '', 7]) {
        expect(normalizeExchangeId(raw), null);
      }
    },
  );
  test(
    'canonical online UUID resolves declared owner, cancellation wins over stale transport; no writes',
    () async {
      final id = '1'.padLeft(32, '0');
      store.documents['mesh_supply_packets/$id'] = packet(id);
      store.documents['supply_requests/$online'] = {
        'userId': 'real-declared-owner',
        'userName': '合成登記人',
        'itemId': 'water',
        'unit': '瓶',
        'quantity': 3,
        'status': 'cancelled',
      };
      final row = ((await read())['data'] as List).single;
      expect(row['onlineMatch'], 'matched');
      expect(row['onlineRecord']['status'], 'cancelled');
      expect(row['onlineRecord']['userId'], 'real-declared-owner');
      expect(row['senderUidVerified'], false);
      expect(row['gatewayUid'], isNot(row['onlineRecord']['userId']));
      expect(store.commits, 0);
      expect(jsonEncode(row), isNot(contains('DO_NOT_EXPOSE_RAW')));
    },
  );
  test(
    'repeated packet/exchange keys across source pages do not become orders or inventory',
    () async {
      for (final value in ['1', '2']) {
        final id = value.padLeft(32, '0');
        store.documents['mesh_supply_packets/$id'] = packet(id);
      }
      final first = await read({'limit': 1});
      final second = await read({
        'limit': 1,
        'pageToken': first['nextPageToken'],
      });
      final a = (first['data'] as List).single,
          b = (second['data'] as List).single;
      expect(a['packetId'], isNot(b['packetId']));
      expect(a['dedupKey'], b['dedupKey']);
      expect(a['onlineRecord'], null);
      expect(
        store.documents.keys.where((k) => k.startsWith('supply_requests/')),
        isEmpty,
      );
      expect(store.commits, 0);
    },
  );
  test(
    'two normalized online IDs are ambiguous, never guessed from name or gateway',
    () async {
      final id = '1'.padLeft(32, '0');
      store.documents['mesh_supply_packets/$id'] = packet(id);
      for (final path in [online, exchange]) {
        store.documents['supply_requests/$path'] = {
          'userId': 'some-owner',
          'itemId': 'water',
          'quantity': 3,
          'unit': '瓶',
        };
      }
      final row = ((await read())['data'] as List).single;
      expect(row['onlineMatch'], 'ambiguous');
      expect(row['onlineRecord'], null);
      expect(row['ownerResolution'], 'unknown');
    },
  );
  test(
    'quantity change in online record flagged, offer uses qty, invalid fields remain null',
    () async {
      final id = '1'.padLeft(32, '0');
      store.documents['mesh_supply_packets/$id'] = packet(id)
        ..['action'] = 'offer';
      store.documents['supply_pledges/$online'] = {
        'userId': 'owner',
        'itemId': 'water',
        'unit': '瓶',
        'qty': 2,
        'status': 'delivered',
      };
      final row = ((await read())['data'] as List).single;
      expect(row['onlineMatch'], 'online_changed');
      expect(row['onlineRecord']['quantity'], 2);
      expect(row['quantity'], 3);
      store.documents['mesh_supply_packets/$id']!['quantity'] = 1.5;
      expect(((await read())['data'] as List).single['quantity'], null);
      expect(store.commits, 0);
    },
  );
  test('unknown scope arguments and resident role rejected', () async {
    await expectLater(
      read({'projectId': 'other'}),
      throwsA(isA<SupplyException>()),
    );
    f.role = 'resident';
    await expectLater(
      read(),
      throwsA(
        isA<FirebaseAdminException>().having(
          (e) => e.statusCode,
          'status',
          403,
        ),
      ),
    );
  });
}
