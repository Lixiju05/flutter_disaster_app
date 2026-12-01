import 'package:flutter_disaster_app/admin_APP/screens/supply_page.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/cloud_supply_panels.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewModel.dart';
import 'package:flutter_disaster_app/core/repositories/cloud_admin_repository.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';

http.Response response(Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        headers: {'content-type': 'application/json; charset=utf-8'});
Map<String, dynamic> body(http.Request r) =>
    jsonDecode(r.body) as Map<String, dynamic>;
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AdminApiSession.token = null;
  });
  tearDown(() {
    AdminApiSession.token = null;
  });
  test(
      'Auth sign-in exchanges ID token; bearer supplied; logout removes legacy saved token',
      () async {
    final auth = MockClient((r) async {
      expect(r.url.host, '127.0.0.1');
      expect(r.url.port, 9098);
      expect(body(r)['returnSecureToken'], true);
      return response({
        'idToken': 'test-id',
        'localId': 'test-admin',
        'refreshToken': 'test-refresh',
        'expiresIn': '3600'
      });
    });
    final session = AdminSession(client: auth);
    final api = AdminApiClient(
        session: session,
        client: MockClient((r) async {
          if (body(r)['type'] == 'login') {
            expect(body(r)['idToken'], 'test-id');
            return response({
              'success': true,
              'authSource': 'firebase',
              'adminUid': 'test-admin',
              'token': 'test-id',
              'permissions': ['sos.read']
            });
          }
          expect(r.headers['Authorization'], 'Bearer test-id');
          return response({'success': true});
        }));
    await session.login('local@example.invalid', 'synthetic-only', api: api);
    expect(session.permits('sos.read'), true);
    await api.post({'type': 'getSosEvents'});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('adminToken', 'legacy');
    await session.logout();
    expect(prefs.getString('adminToken'), null);
    expect(session.signedIn, false);
  });
  test('resident denied: no SQLite login or fake fallback', () async {
    var requests = 0;
    final session = AdminSession(
        client: MockClient((r) async => response({
              'idToken': 'id',
              'localId': 'resident',
              'refreshToken': 'refresh',
              'expiresIn': '3600'
            })));
    final api = AdminApiClient(
        session: session,
        client: MockClient((r) async {
          requests++;
          return response(
              {'success': false, 'code': 'ADMIN_ROLE_REQUIRED'}, 403);
        }));
    await expectLater(
        session.login('resident@example.invalid', 'local-only', api: api),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 403)));
    expect(requests, 1);
    expect(session.signedIn, false);
  });
  test('refresh coalesces concurrent requests', () async {
    var now = DateTime.utc(2026);
    var refreshes = 0;
    final session = AdminSession(
        clock: () => now,
        client: MockClient((r) async {
          if (r.url.path.contains('securetoken')) {
            refreshes++;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            return response({
              'id_token': 'new-id',
              'user_id': 'admin',
              'refresh_token': 'new-refresh',
              'expires_in': '3600'
            });
          }
          return response({
            'idToken': 'old-id',
            'localId': 'admin',
            'refreshToken': 'refresh',
            'expiresIn': '3600'
          });
        }));
    final api = AdminApiClient(
        session: session,
        client: MockClient((r) async => response({
              'success': true,
              'authSource': 'firebase',
              'adminUid': 'admin',
              'token': 'old-id',
              'permissions': ['users.read']
            })));
    await session.login('admin@example.invalid', 'local-only', api: api);
    now = now.add(const Duration(minutes: 59));
    expect(await Future.wait([session.token(), session.token()]),
        ['new-id', 'new-id']);
    expect(refreshes, 1);
  });
  test('401 logs out; 409 is explicit and never auto-retried', () async {
    final session = AdminSession();
    AdminApiSession.token = 'test-id';
    var calls = 0;
    var status = 409;
    final api = AdminApiClient(
        session: session,
        client: MockClient((r) async {
          calls++;
          return response(
              {'success': false, 'code': 'VERSION_CONFLICT'}, status);
        }));
    await expectLater(api.post({'type': 'startSosEventProcessing'}),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 409)));
    expect(calls, 1);
    status = 401;
    await expectLater(
        api.post({'type': 'getSosEvents'}), throwsA(isA<AdminApiError>()));
    expect(session.signedIn, false);
  });
  test('exact name/area search and upstream cursor are preserved', () async {
    AdminApiSession.token = 'test-id';
    final requests = <Map<String, dynamic>>[];
    final repo =
        CloudAdminRepository(api: AdminApiClient(client: MockClient((r) async {
      requests.add(body(r));
      return response({
        'success': true,
        'data': {
          'users': [
            {
              'uid': 'firebase-only',
              'name': null,
              'area': 'Local',
              'registeredAt': null
            }
          ],
          'nextPageToken': 'cursor'
        }
      });
    })));
    final page = await repo.users(
        keyword: 'Local', field: 'area', pageToken: 'opaque', limit: 2);
    expect(requests.single, {
      'type': 'searchFirebaseUsers',
      'limit': 2,
      'pageToken': 'opaque',
      'keyword': 'Local',
      'searchField': 'area'
    });
    expect(page.next, 'cursor');
    expect(page.rows.single.uid, 'firebase-only');
    expect(page.rows.single.data['name'], null);
  });
  test('unknown GPS/time never becomes fake position or safety', () {
    final e = SosCase({
      'sosEventId': 'cloud-event',
      'reporterUid': 'uid',
      'resident': {'state': 'active', 'location': {}, 'reportedAt': null},
      'handling': {'status': 'pending', 'version': 0}
    });
    expect(e.hasCoordinates, false);
    expect(e.sentAt, null);
    expect(CloudHealthReport({'uid': 'uid'}).status, '未提供');
  });
  test('SOS retry retains clientRequestId and version after uncertain failure',
      () async {
    AdminApiSession.token = 'test-id';
    final writes = <Map<String, dynamic>>[];
    final vm =
        EmergencyViewModel(api: AdminApiClient(client: MockClient((r) async {
      writes.add(body(r));
      return response({'success': false, 'code': 'UPSTREAM_TIMEOUT'}, 503);
    })));
    final e = SosCase({
      'sosEventId': 'cloud-event',
      'reporterUid': 'uid',
      'resident': {'state': 'active', 'location': {}},
      'handling': {'status': 'pending', 'version': 3}
    });
    expect(await vm.markProcessing(e), false);
    expect(await vm.markProcessing(e), false);
    expect(writes[0], writes[1]);
    expect(writes[0]['expectedVersion'], 3);
    expect(writes[0].containsKey('volunteerId'), false);
  });
  testWidgets(
      'A mode starts handling without issuing inventory; reloads detail',
      (tester) async {
    AdminApiSession.token = 'test-id';
    var state = 'pending', version = 0;
    final calls = <String>[];
    Map<String, dynamic> row() => {
          'requestId': 'r1',
          'userName': 'Synthetic',
          'itemName': 'Water',
          'quantity': 2,
          'unit': 'bottle',
          'status': 'pending',
          'handling': {'status': state, 'version': version}
        };
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final type = body(r)['type'] as String;
      calls.add(type);
      if (type == 'startSupplyRequestProcessing') {
        expect(body(r)['expectedVersion'], 0);
        expect(body(r)['clientRequestId'], isNotEmpty);
        state = 'processing';
        version++;
        return response({'success': true});
      }
      return response({
        'success': true,
        'data': type == 'getSupplyRequestById' ? row() : [row()],
        'nextPageToken': null
      });
    }));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: CloudSupplyPanel())));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('開始處理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始處理'));
    await tester.pumpAndSettle();
    expect(find.text('完成處理'), findsOneWidget);
    expect(calls, contains('getSupplyRequestById'));
    expect(calls, isNot(contains('issueInventory')));
  });
  testWidgets('delivered pledge is read-only and never auto received',
      (tester) async {
    AdminApiSession.token = 'test-id';
    final calls = <String>[];
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      calls.add(body(r)['type']);
      return response({
        'success': true,
        'data': body(r)['type'] == 'getMeshSupplyPackets'
            ? []
            : [
                {'pledgeId': 'p', 'qty': 3, 'status': 'delivered'}
              ]
      });
    }));
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await tester.pumpAndSettle();
    expect(find.text('原登記：用戶已送出'), findsNothing);
    expect(find.text('待收貨'), findsNWidgets(2));
    expect(find.text('開始處理'), findsNothing);
    expect(calls, ['getSupplyPledges', 'getMeshSupplyPackets']);
    expect(calls.every((type) => type.startsWith('get')), true);
  });
  testWidgets('error is not rendered as successful empty data', (tester) async {
    AdminApiSession.token = 'test-id';
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((r) async =>
            response({'success': false, 'code': 'FORBIDDEN'}, 403)));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: CloudSupplyPanel())));
    await tester.pumpAndSettle();
    expect(find.textContaining('FORBIDDEN'), findsOneWidget);
  });
  testWidgets(
      'actual receipt quantity is sent once; no separate intake duplicates stock',
      (tester) async {
    AdminApiSession.token = 'test-id';
    final calls = <Map<String, dynamic>>[];
    var received = false;
    Map<String, dynamic> row() => {
          'pledgeId': 'p1',
          'userName': 'Synthetic',
          'itemName': 'Water',
          'unit': 'bottle',
          'qty': 5,
          'status': 'delivered',
          'receipt': {
            'status': received ? 'received' : 'pending',
            'version': received ? 1 : 0,
            'receivedQty': received ? 3 : null
          }
        };
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = body(r);
      calls.add(b);
      if (b['type'] == 'confirmSupplyPledgeReceipt') {
        expect(b['receivedQty'], 3);
        expect(b['expectedVersion'], 0);
        expect(b['clientRequestId'], isNotEmpty);
        received = true;
        return response({'success': true});
      }
      return response({
        'success': true,
        'data': b['type'] == 'getMeshSupplyPackets'
            ? []
            : b['type'] == 'getSupplyPledgeById'
                ? row()
                : [row()]
      });
    }));
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: CloudSupplyPanel(pledges: true))));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('確認收貨'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('確認收貨'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '3');
    await tester.pump();
    expect(
        calls.where((e) => e['type'] == 'confirmSupplyPledgeReceipt'), isEmpty);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('確認收貨並入庫'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(calls.where((e) => e['type'] == 'confirmSupplyPledgeReceipt').length,
        1);
    expect(calls.any((e) => e['type'] == 'updateStock'), false);
    expect(find.text('實收數量：3 bottle'), findsOneWidget);
    expect(find.text('確認收貨'), findsNothing);
  });
  testWidgets(
      'independent issue closes Dialog without disposing live dependents',
      (tester) async {
    AdminApiSession.token = 'test-id';
    var stock = 2;
    final types = <String>[];
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final b = body(r);
      types.add(b['type'] as String);
      if (b['type'] == 'issueInventory') {
        expect(b['qty'], 1);
        stock--;
        return response({
          'success': true,
          'data': {'stockQty': stock}
        });
      }
      return response({
        'success': true,
        'data': [
          {
            'itemId': 'water',
            'name': 'Synthetic Water',
            'unit': 'bottle',
            'category': '食品飲水',
            'stockQty': stock,
            'availableQty': stock
          }
        ]
      });
    }));
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SupplyPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('確認出庫'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '1');
    await tester.pump();
    await tester.tap(find.text('確認出庫'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), null);
    expect(find.byType(Dialog), findsNothing);
    expect(stock, 1);
    expect(types.where((t) => t == 'issueInventory').length, 1);
    expect(types.any((t) => t == 'completeSupplyRequestProcessing'), false);
    await tester.pumpWidget(const SizedBox());
  });
  test('failed refresh clears the session without a SQLite or offline fallback',
      () async {
    var now = DateTime.utc(2026);
    var refreshes = 0;
    final session = AdminSession(
        clock: () => now,
        client: MockClient((r) async {
          if (r.url.path.contains('securetoken')) {
            refreshes++;
            return response({'error': {}}, 400);
          }
          return response({
            'idToken': 'id',
            'localId': 'admin',
            'refreshToken': 'refresh',
            'expiresIn': '3600'
          });
        }));
    final api = AdminApiClient(
        session: session,
        client: MockClient((r) async => response({
              'success': true,
              'authSource': 'firebase',
              'adminUid': 'admin',
              'token': 'id',
              'permissions': []
            })));
    await session.login('local@example.invalid', 'synthetic-only', api: api);
    now = now.add(const Duration(hours: 1));
    await expectLater(session.token(), throwsA(isA<AdminApiError>()));
    expect(session.signedIn, false);
    expect(refreshes, 1);
  });
  testWidgets('late inventory response cannot overwrite a newer refresh',
      (tester) async {
    AdminApiSession.token = 'test-id';
    final first = Completer<http.Response>();
    var calls = 0;
    final old = AdminApiClient.shared;
    addTearDown(() => AdminApiClient.shared = old);
    Map<String, dynamic> inventory(int qty) => {
          'success': true,
          'data': [
            {
              'itemId': 'water',
              'name': 'Synthetic Water',
              'unit': 'bottle',
              'category': '食品飲水',
              'stockQty': qty,
              'availableQty': qty
            }
          ]
        };
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      calls++;
      if (calls == 1) return await first.future;
      return response(inventory(5));
    }));
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SupplyPage()));
    await tester.pump();
    await tester.tap(find.byTooltip('重新整理'));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsWidgets);
    first.complete(response(inventory(2)));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsWidgets);
    expect(find.text('2'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
