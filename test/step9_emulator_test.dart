// LOCAL ONLY opt-in end-to-end HTTP test. No ADC, SQLite or cloud fallback.
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/core/repositories/cloud_admin_repository.dart';

void main() {
  const enabled = bool.fromEnvironment('STEP9_LOCAL_EMULATOR_TEST');
  test(
      'real local Auth + HTTP + Firestore: RBAC, paging, SOS, A mode, independent issue',
      () async {
    SharedPreferences.setMockInitialValues({});
    final client = http.Client();
    addTearDown(client.close);
    final dart = Platform.environment['STEP9_DART_EXECUTABLE'];
    if (dart == null || !File(dart).existsSync())
      throw StateError('Explicit test Dart executable required');
    final process = await Process.start(
        dart,
        [
          '--suppress-analytics',
          'run',
          'test/support/step107_ui_http_fixture.dart'
        ],
        workingDirectory: 'admin_server');
    final ready = Completer<int>();
    final stdoutSubscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      final match = RegExp(r'^TEST_READY_PORT=(\d+)$').firstMatch(line);
      if (match != null && !ready.isCompleted)
        ready.complete(int.parse(match[1]!));
    });
    final stderrSubscription = process.stderr.listen((_) {});
    addTearDown(() async {
      process.kill();
      await process.exitCode.timeout(const Duration(seconds: 10));
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
    });
    process.exitCode.then((_) {
      if (!ready.isCompleted)
        ready.completeError(
            StateError('Local HTTP fixture exited before ready'));
    });
    final apiPort = await ready.future.timeout(const Duration(seconds: 45));
    final apiBase = 'http://127.0.0.1:$apiPort';
    final prefix = 'ui9test-${const Uuid().v4()}';
    Future<Map<String, dynamic>> post(
        String url, Map<String, dynamic> body) async {
      final uri = Uri.parse(url);
      expect(uri.host, '127.0.0.1');
      expect([apiPort, 9098, 9099], contains(uri.port));
      final r = await client.post(uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer owner'
          },
          body: jsonEncode(body));
      expect(r.statusCode, 200,
          reason: 'local fixture or API request failed (${r.statusCode})');
      return jsonDecode(r.body) as Map<String, dynamic>;
    }

    final password = const Uuid().v4();
    final email = '$prefix@example.invalid';
    final signup = await post(
        'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:signUp?key=synthetic-local-only',
        {'email': email, 'password': password, 'returnSecureToken': true});
    final uid = signup['localId'] as String;
    Map<String, dynamic> encode(dynamic v) {
      if (v == null) return {'nullValue': null};
      if (v is String)
        return v.startsWith('2026-11-23T')
            ? {'timestampValue': v}
            : {'stringValue': v};
      if (v is bool) return {'booleanValue': v};
      if (v is int) return {'integerValue': '$v'};
      if (v is List)
        return {
          'arrayValue': {'values': v.map(encode).toList()}
        };
      if (v is Map)
        return {
          'mapValue': {'fields': v.map((k, x) => MapEntry('$k', encode(x)))}
        };
      throw StateError('unsupported synthetic type');
    }

    Map<String, dynamic> write(String path, Map<String, dynamic> fields) => {
          'update': {
            'name':
                'projects/demo-hucares-sos/databases/(default)/documents/$path',
            'fields': fields.map((k, v) => MapEntry(k, encode(v)))
          },
          'currentDocument': {'exists': false}
        };
    final writes = [
      write('admin_roles/$uid', {
        'schemaVersion': 1,
        'role': 'admin',
        'enabled': true,
        'permissions': [
          'users.read',
          'health.read',
          'sos.read',
          'sos.write',
          'dashboard.read',
          'supply.read',
          'supply.requests.write',
          'inventory.write'
        ]
      }),
      write('users/$prefix', {'name': prefix, 'area': 'LOCAL-ONLY'}),
      write('users/$prefix-2', {'name': prefix, 'area': 'LOCAL-ONLY'}),
      write('sos_events/$prefix', {
        'schemaVersion': 1,
        'sosEventId': prefix,
        'reporterUid': prefix,
        'name': 'Synthetic',
        'createdAt': '2026-11-23T00:00:00Z',
        'resident': {
          'state': 'active',
          'healthStatus': '未宣告',
          'description': 'local synthetic only',
          'reportedAt': '2026-11-23T00:00:00Z',
          'location': {
            'latitude': null,
            'longitude': null,
            'source': 'synthetic_test'
          }
        },
        'handling': {
          'status': 'pending',
          'version': 0,
          'startedAt': null,
          'completedAt': null,
          'updatedAt': null
        }
      }),
      write('supply_items/$prefix', {
        'name': 'Synthetic water',
        'unit': 'bottle',
        'category': 'local',
        'inventoryQty': 5,
        'totalRequestedQty': 2,
        'totalPledgedQty': 0
      }),
      write('supply_pledges/$prefix', {
        'userId': prefix,
        'itemId': prefix,
        'itemName': 'Synthetic water',
        'unit': 'bottle',
        'qty': 5,
        'status': 'delivered',
        'pledgedAt': '2026-11-23T00:00:00Z'
      }),
      write('supply_requests/$prefix', {
        'userId': prefix,
        'userName': 'Synthetic',
        'itemId': prefix,
        'itemName': 'Synthetic water',
        'unit': 'bottle',
        'quantity': 2,
        'status': 'pending',
        'createdAt': '2026-11-23T00:00:00Z'
      }),
    ];
    await post(
        'http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/(default)/documents:commit',
        {'writes': writes});
    final session = AdminSession(client: client);
    final api =
        AdminApiClient(client: client, session: session, baseUrl: apiBase);
    await session.login(email, password, api: api);
    expect(session.signedIn, true);
    final repo = CloudAdminRepository(api: api);
    final firstList = await repo.users(limit: 1);
    expect(firstList.next, isNotNull);
    final secondList = await repo.users(limit: 1, pageToken: firstList.next);
    expect(firstList.rows.single.uid, isNot(secondList.rows.single.uid));
    final page = await repo.users(keyword: prefix, limit: 1);
    expect(page.rows.length, 1);
    expect(page.next, isNotNull);
    final page2 =
        await repo.users(keyword: prefix, limit: 1, pageToken: page.next);
    expect(page2.rows.length, 1);
    expect(page.rows.single.uid, isNot(page2.rows.single.uid));
    final sos = await repo.sos(prefix);
    expect(sos.hasCoordinates, false);
    expect(sos.status, 'pending');
    final start = {
      'type': 'startSosEventProcessing',
      'sosEventId': prefix,
      'expectedVersion': 0,
      'clientRequestId': const Uuid().v4()
    };
    await api.post(start);
    await api.post(start);
    expect((await repo.sos(prefix)).version, 1);
    await expectLater(
        api.post({...start, 'clientRequestId': const Uuid().v4()}),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 409)));
    await api.post({
      'type': 'completeSosEventProcessing',
      'sosEventId': prefix,
      'expectedVersion': 1,
      'clientRequestId': const Uuid().v4()
    });
    expect((await repo.sos(prefix)).status, 'completed');
    final actions =
        await api.post({'type': 'getSosEventActions', 'sosEventId': prefix});
    expect(actions['data']['actions'].length, 2);
    Future<Map> item() async =>
        (await api.post({'type': 'getInventoryById', 'itemId': prefix}))['data']
            as Map;
    await api.post({
      'type': 'startSupplyRequestProcessing',
      'requestId': prefix,
      'expectedVersion': 0,
      'clientRequestId': const Uuid().v4()
    });
    expect((await item())['stockQty'], 5);
    await expectLater(
        api.post({
          'type': 'completeSupplyRequestProcessing',
          'requestId': prefix,
          'expectedVersion': 1,
          'clientRequestId': const Uuid().v4()
        }),
        throwsA(isA<AdminApiError>()
            .having((e) => e.code, 'code', 'SUPPLY_REQUEST_NOT_FULLY_ISSUED')));
    await api.post({
      'type': 'issueInventory',
      'requestId': prefix,
      'itemId': prefix,
      'unit': 'bottle',
      'qty': 2,
      'expectedIssueVersion': 0,
      'clientRequestId': const Uuid().v4()
    });
    expect((await item())['stockQty'], 3);
    await api.post({
      'type': 'completeSupplyRequestProcessing',
      'requestId': prefix,
      'expectedVersion': 1,
      'clientRequestId': const Uuid().v4()
    });
    expect((await item())['stockQty'], 3);
    final req =
        await api.post({'type': 'getSupplyRequestById', 'requestId': prefix});
    expect(req['data']['status'], 'pending');
    expect(req['data']['handling']['status'], 'completed');
    final issue = {
      'type': 'issueInventory',
      'itemId': prefix,
      'qty': 2,
      'clientRequestId': const Uuid().v4()
    };
    await api.post(issue);
    await api.post(issue);
    expect((await item())['stockQty'], 1);
    await expectLater(
        api.post({...issue, 'qty': 99, 'clientRequestId': const Uuid().v4()}),
        throwsA(isA<AdminApiError>()));
    expect((await item())['stockQty'], 1);

    final pledge = (await api
        .post({'type': 'getSupplyPledgeById', 'pledgeId': prefix}))['data'];
    expect(pledge['receipt']['status'], 'pending');
    expect((await item())['stockQty'], 1);
    final receive = {
      'type': 'confirmSupplyPledgeReceipt',
      'pledgeId': prefix,
      'receivedQty': 4,
      'expectedVersion': 0,
      'clientRequestId': const Uuid().v4()
    };
    await api.post(receive);
    await api.post(receive);
    expect((await item())['stockQty'], 5);
    await expectLater(
        api.post({...receive, 'clientRequestId': const Uuid().v4()}),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 409)));
    final receiptDetail = (await api
        .post({'type': 'getSupplyPledgeById', 'pledgeId': prefix}))['data'];
    expect(receiptDetail['qty'], 5);
    expect(receiptDetail['status'], 'delivered');
    expect(receiptDetail['receipt']['receivedQty'], 4);
    final db = await api.post({'type': 'getFirestoreDashboard'});
    expect(db['data']['countsScope'], 'collection');
    await expectLater(api.post({'type': 'allocate'}),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 409)));
    await session.logout();
    await expectLater(
        api.post({'type': 'getSosEvents'}), throwsA(isA<AdminApiError>()));
  }, skip: !enabled, timeout: const Timeout(Duration(minutes: 2)));
}
