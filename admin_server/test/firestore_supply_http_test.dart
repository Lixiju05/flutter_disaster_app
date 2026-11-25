import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import '../bin/admin_server.dart' as backend;
import 'package:admin_server/database/database_service.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';
import 'support/memory_sos_store.dart';

void main() {
  late FirebaseAdminFixture fixture;
  late MemorySupplyStore store;
  late HttpServer listener;
  late Future<void> loop;
  late http.Client client;
  Completer<void>? hold;
  Future<http.Response> post(
    Map<String, Object?> body, {
    bool authenticated = true,
  }) => client.post(
    Uri.parse('http://127.0.0.1:${listener.port}'),
    headers: {
      'Content-Type': 'application/json',
      if (authenticated) 'Authorization': fixture.bearer,
    },
    body: jsonEncode(body),
  );
  setUp(() async {
    fixture = FirebaseAdminFixture();
    store = MemorySupplyStore();
    client = http.Client();
    hold = null;
    store.documents['supply_items/water'] = syntheticSupplyItem();
    store.documents['users/synthetic-resident'] = {
      'name': 'Synthetic resident',
    };
    backend.configuredAdminAuthMode = 'firebase';
    backend.firebaseAdminAuth = fixture.auth();
    backend.firestoreSupplyService = FirestoreSupplyService(
      store,
      backend.firebaseAdminAuth!,
      readsEnabled: true,
      writesEnabled: true,
      requestIssueTracking: true,
    );
    backend.firestoreSupplyRequests = IsolatedRequestPool(maxConcurrent: 4);
    backend.firebaseUsersRequests = IsolatedRequestPool();
    backend.firebaseReportsRequests = IsolatedRequestPool();
    backend.sosRequests = IsolatedRequestPool();
    backend.sosEventService = SosEventService(
      MemorySosStore()..documents['sos_events/event-1'] = syntheticSos(),
      SosAdminGuard.firebase(backend.firebaseAdminAuth!),
      readsEnabled: true,
    );
    listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    loop = backend.serveRequests(
      listener,
      allowedTypes: {
        ...supplyApiTypes,
        'getServiceStatus',
        'getSosEvents',
        'createStationTransfer',
      },
    );
  });
  tearDown(() async {
    if (hold != null && !hold!.isCompleted) hold!.complete();
    await listener.close(force: true);
    await loop;
    backend.firestoreSupplyService?.close();
    backend.firestoreSupplyService = null;
    backend.sosEventService?.close();
    backend.sosEventService = null;
    backend.firebaseAdminAuth?.close();
    backend.firebaseAdminAuth = null;
    backend.configuredAdminAuthMode = 'sqlite';
    client.close();
  });
  test(
    'receipt HTTP route is authenticated and atomically increases local test store',
    () async {
      store.documents['supply_pledges/pledge-http'] = {
        'itemId': 'water',
        'unit': '瓶',
        'qty': 5,
        'status': 'delivered',
      };
      final command = {
        'type': 'confirmSupplyPledgeReceipt',
        'pledgeId': 'pledge-http',
        'receivedQty': 3,
        'expectedVersion': 0,
        'clientRequestId': 'http-receive',
      };
      expect((await post(command, authenticated: false)).statusCode, 401);
      final r = await post(command);
      expect(r.statusCode, 200);
      expect(jsonDecode(r.body)['data']['receivedQty'], 3);
      expect((await post(command)).statusCode, 200);
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
      expect(store.documents['supply_pledges/pledge-http']!['qty'], 5);
    },
  );
  test(
    'Firebase inventory, intake, request and pledge routes work without SQLite initialization',
    () async {
      final list = await post({'type': 'getInventory'});
      expect(list.statusCode, 200);
      expect(jsonDecode(list.body)['source'], 'firestore');
      expect(jsonDecode(list.body)['data'][0]['stockQty'], 2);
      final body = {
        'type': 'updateStock',
        'itemId': 'water',
        'qty': 3,
        'clientRequestId': 'http-in',
      };
      expect((await post(body)).statusCode, 200);
      expect(jsonDecode((await post(body)).body)['data']['replayed'], true);
      expect(store.documents['supply_items/water']!['inventoryQty'], 5);
      final request = await post({
        'type': 'addSupplyRequest',
        'requestId': 'http-request',
        'userId': 'synthetic-resident',
        'itemId': 'water',
        'qty': 2,
        'clientRequestId': 'http-req',
      });
      expect(request.statusCode, 200);
      expect(
        (await post({
          'type': 'getSupplyRequestById',
          'requestId': 'http-request',
        })).statusCode,
        200,
      );
      expect((await post({'type': 'getSupplyPledges'})).statusCode, 200);
    },
  );
  test(
    'missing token, residents, invalid quantity and unapproved workflows are never successful',
    () async {
      expect(
        (await post({'type': 'getInventory'}, authenticated: false)).statusCode,
        401,
      );
      fixture.role = 'resident';
      expect((await post({'type': 'getInventory'})).statusCode, 403);
      fixture.role = 'admin';
      expect(
        (await post({
          'type': 'updateStock',
          'itemId': 'water',
          'qty': 0,
          'clientRequestId': 'bad',
        })).statusCode,
        400,
      );
      for (final type in ['updateNeeded', 'batchDispatchSupplyRequests']) {
        final response = await post({'type': type});
        expect(response.statusCode, 409);
        final decoded = jsonDecode(response.body);
        expect(decoded['success'], false);
        expect(decoded['message'], isA<String>());
      }
      expect((await post({'type': 'createStationTransfer'})).statusCode, 409);
      expect(store.commits, 0);
    },
  );
  test(
    'SQLite mode keeps original inventory route and never calls the Firestore supply store',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'supply_phase6_sqlite_',
      );
      try {
        await DatabaseService.init(
          databasePath: '${dir.path}/synthetic.sqlite',
          seedDemo: false,
          createDefaultAdmin: false,
        );
        backend.configuredAdminAuthMode = 'sqlite';
        final response = await post({'type': 'getInventory'});
        expect(response.statusCode, 200);
        expect(jsonDecode(response.body)['source'], isNot('firestore'));
        expect(store.calls, 0);
      } finally {
        DatabaseService.instance.close();
        await dir.delete(recursive: true);
        backend.configuredAdminAuthMode = 'firebase';
      }
    },
  );
  test(
    'two status-only endpoints preserve resident state and inventory through actual HTTP',
    () async {
      expect(
        (await post({
          'type': 'addSupplyRequest',
          'requestId': 'handling-http',
          'userId': 'synthetic-resident',
          'itemId': 'water',
          'qty': 1,
          'clientRequestId': 'handling-create',
        })).statusCode,
        200,
      );
      store.documents['supply_request_issues/handling-http'] = {
        'requestId': 'handling-http',
        'itemId': 'water',
        'unit': '瓶',
        'issuedQty': 1,
        'version': 1,
      };
      for (final entry in [
        {
          'type': 'startSupplyRequestProcessing',
          'expectedVersion': 0,
          'clientRequestId': 'handling-start',
        },

        {
          'type': 'completeSupplyRequestProcessing',
          'expectedVersion': 1,
          'clientRequestId': 'handling-done',
        },
      ]) {
        final response = await post({...entry, 'requestId': 'handling-http'});
        expect(response.statusCode, 200);
      }
      final response = await post({
        'type': 'getSupplyRequestById',
        'requestId': 'handling-http',
      });
      final row = jsonDecode(response.body)['data'];
      expect(row['status'], 'pending');
      expect(row['handling']['status'], 'completed');
      expect(store.documents['supply_items/water']!['inventoryQty'], 2);
    },
  );
  test('HTTP A-mode history and inventory permissions stay separate', () async {
    expect(
      (await post({
        'type': 'addSupplyRequest',
        'requestId': 'final-http',
        'userId': 'synthetic-resident',
        'itemId': 'water',
        'qty': 1,
        'clientRequestId': 'final-create',
      })).statusCode,
      200,
    );
    final before = Map<String, Object?>.from(
      store.documents['supply_items/water']!,
    );
    store.documents['supply_request_issues/final-http'] = {
      'requestId': 'final-http',
      'itemId': 'water',
      'unit': '瓶',
      'issuedQty': 1,
      'version': 1,
    };
    for (final step in [
      {
        'type': 'startSupplyRequestProcessing',
        'expectedVersion': 0,
        'clientRequestId': 'final-start',
      },
      {
        'type': 'completeSupplyRequestProcessing',
        'expectedVersion': 1,
        'clientRequestId': 'final-complete',
      },
    ]) {
      final body = {...step, 'requestId': 'final-http'};
      expect((await post(body)).statusCode, 200);
      expect(jsonDecode((await post(body)).body)['data']['replayed'], true);
    }
    expect(store.documents['supply_items/water'], before);
    final history = await post({
      'type': 'getSupplyRequestActions',
      'requestId': 'final-http',
    });
    expect(history.statusCode, 200);
    expect(jsonDecode(history.body)['data'], hasLength(2));
    fixture.grants.remove('inventory.write');
    final issue = {
      'type': 'issueInventory',
      'itemId': 'water',
      'qty': 1,
      'clientRequestId': 'final-issue',
    };
    expect((await post(issue)).statusCode, 403);
    expect(store.documents['supply_items/water'], before);
    fixture.grants.add('inventory.write');
    expect((await post(issue)).statusCode, 200);
    expect(jsonDecode((await post(issue)).body)['data']['replayed'], true);
    expect(store.documents['supply_items/water']!['inventoryQty'], 1);
    final request = jsonDecode(
      (await post({
        'type': 'getSupplyRequestById',
        'requestId': 'final-http',
      })).body,
    )['data'];
    expect(request['status'], 'pending');
    expect(request['handling']['status'], 'completed');
    expect(
      store.documents['supply_items/water']!['totalRequestedQty'],
      before['totalRequestedQty'],
    );
    for (final type in [
      'allocate',
      'dispatch',
      'adminDispatchSupplyRequest',
      'adminCompleteSupplyRequest',
    ]) {
      expect((await post({'type': type})).statusCode, 409);
    }
  });
  test(
    'slow supply query does not block SOS or service status; pool drains before closing',
    () async {
      hold = Completer<void>();
      final started = Completer<void>();
      store.listGate = hold!.future;
      store.onList = () => started.complete();
      final waiting = post({'type': 'getInventory'});
      await started.future.timeout(const Duration(seconds: 4));
      expect(
        (await post({
          'type': 'getSosEvents',
        }).timeout(const Duration(seconds: 3))).statusCode,
        200,
      );
      expect(
        (await post({
          'type': 'getServiceStatus',
        }).timeout(const Duration(seconds: 3))).statusCode,
        200,
      );
      hold!.complete();
      expect((await waiting).statusCode, 200);
    },
  );
}
