import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_admin_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/sos_emulator_fixture.dart';
import 'support/memory_sos_store.dart' show syntheticSos;

// Every request, including test account administration, is pinned to loopback.
class _AuthTransport extends http.BaseClient {
  final inner = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    if (r.url.scheme != 'http' ||
        r.url.host != '127.0.0.1' ||
        r.url.port != 9098 ||
        !r.url.path.startsWith('/identitytoolkit.googleapis.com/v1/')) {
      throw StateError('Auth emulator only');
    }
    r.followRedirects = false;
    return inner.send(r);
  }

  @override
  void close() => inner.close();
}

class _Fixture {
  final owned = <String>[];
  final transport = _AuthTransport(), firestore = SosEmulatorClient();
  final suffix =
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
  String get email => 'step7-$suffix@example.invalid';
  late final password = List.generate(
    24,
    (_) => Random.secure().nextInt(36).toRadixString(36),
  ).join();
  late String uid, token;
  late final auth = createAuth();
  FirebaseAdminAuth createAuth({DateTime Function()? clock}) =>
      FirebaseAdminAuth(
        project: 'demo-hucares-sos',
        database: '(default)',
        apiKey: 'fake-local-key',
        client: _AuthTransport(),
        roles: FirestoreReadonlyReader(
          SosEmulatorClient(),
          emulator: Uri.parse('http://127.0.0.1:9099'),
        ),
        emulator: Uri.parse('http://127.0.0.1:9098'),
        clock: clock,
      );
  Future<Map<String, dynamic>> account(
    String method,
    Map<String, Object?> data, {
    bool owner = false,
  }) async {
    final result = await transport.post(
      Uri.parse(
        'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:$method?key=fake-local-key',
      ),
      headers: {
        'Content-Type': 'application/json',
        if (owner) 'Authorization': 'Bearer owner',
      },
      body: jsonEncode(data),
    );
    if (result.statusCode != 200) {
      throw StateError('Local Auth operation failed: ${result.statusCode}');
    }
    return jsonDecode(result.body) as Map<String, dynamic>;
  }

  Future<void> init() async {
    final created = await account('signUp', {
      'email': email,
      'password': password,
      'returnSecureToken': true,
    });
    uid = created['localId'] as String;
    token = created['idToken'] as String;
  }

  Future<void> role({bool enabled = true, Set<String>? permissions}) async {
    final r = await firestore.post(
      Uri.parse(
        'http://127.0.0.1:9099/v1/${SosEmulatorFixture.db}/documents:commit',
      ),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name': '${SosEmulatorFixture.db}/documents/admin_roles/$uid',
              'fields': encodeFirestoreFields({
                'schemaVersion': 1,
                'role': 'admin',
                'enabled': enabled,
                'permissions': (permissions ?? FirebaseAdminAuth.permissions)
                    .toList(),
              }),
            },
          },
        ],
      }),
    );
    expect(r.statusCode, 200);
  }

  Future<void> close() async {
    try {
      for (final path in owned) {
        await firestore.delete(
          Uri.parse(
            'http://127.0.0.1:9099/v1/${SosEmulatorFixture.db}/documents/$path',
          ),
        );
      }
      await firestore.delete(
        Uri.parse(
          'http://127.0.0.1:9099/v1/${SosEmulatorFixture.db}/documents/admin_roles/$uid',
        ),
      );
      await account('delete', {'localId': uid}, owner: true);
    } finally {
      auth.close();
      transport.close();
      firestore.close();
    }
  }
}

void main() {
  group(
    'REAL local Auth + Firestore, no Mock authentication or ADC',
    () {
      late _Fixture f;
      setUp(() async {
        if (Platform.environment['FIREBASE_AUTH_EMULATOR_HOST'] !=
                '127.0.0.1:9098' ||
            Platform.environment['SOS_TEST_EMULATOR_HOST'] !=
                '127.0.0.1:9099') {
          throw StateError('Explicit local emulator flags required');
        }
        f = _Fixture();
        await f.init();
      });
      tearDown(() async => f.close());
      test(
        'concurrent SOS and supply transactions are isolated with real Auth and replay once',
        () async {
          await f.role();
          final local = Uri.parse('http://127.0.0.1:9099');
          final sosStore = FirestoreSosEventStore(
            'demo-hucares-sos',
            SosEmulatorClient(),
            emulator: local,
          );
          final sos = SosEventService(
            sosStore,
            SosAdminGuard.firebase(f.auth),
            readsEnabled: true,
            writesEnabled: true,
          );
          final supplyStore = FirestoreSupplyStore(
            project: 'demo-hucares-sos',
            reader: SosEmulatorClient(),
            writer: SosEmulatorClient(),
            emulator: local,
          );
          final supply = FirestoreSupplyService(
            supplyStore,
            f.auth,
            readsEnabled: true,
            writesEnabled: true,
          );
          try {
            for (var round = 0; round < 3; round++) {
              final id = '${f.uid}-race-$round',
                  item = '$id-water',
                  inOp = '$id-in',
                  outOp = '$id-out';
              f.owned.addAll([
                'sos_events/$id/actions/start',
                'sos_events/$id',
                'supply_items/$item',
                'supply_operations/$inOp',
                'supply_operations/$outOp',
              ]);
              final response = await f.firestore.post(
                Uri.parse(
                  'http://127.0.0.1:9099/v1/${SosEmulatorFixture.db}/documents:commit',
                ),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({
                  'writes': [
                    for (final record in [
                      {
                        'path': 'sos_events/$id',
                        'data': syntheticSos()..['sosEventId'] = id,
                      },
                      {
                        'path': 'supply_items/$item',
                        'data': {
                          'name': 'Synthetic stress water',
                          'unit': 'bottle',
                          'category': 'test',
                          'inventoryQty': 2,
                          'totalRequestedQty': 0,
                          'totalPledgedQty': 0,
                        },
                      },
                    ])
                      {
                        'update': {
                          'name':
                              '${SosEmulatorFixture.db}/documents/${record['path']}',
                          'fields': encodeFirestoreFields(
                            record['data'] as Map<String, Object?>,
                          ),
                        },
                        'currentDocument': {'exists': false},
                      },
                  ],
                }),
              );
              expect(response.statusCode, 200);
              final results = await Future.wait([
                for (var i = 0; i < 2; i++)
                  sos.transition('Bearer ${f.token}', {
                    'type': 'startSosEventProcessing',
                    'sosEventId': id,
                    'expectedVersion': 0,
                    'clientRequestId': 'start',
                  }),
                for (var i = 0; i < 2; i++)
                  supply.execute('Bearer ${f.token}', {
                    'type': 'updateStock',
                    'itemId': item,
                    'qty': 3,
                    'clientRequestId': inOp,
                  }),
                for (var i = 0; i < 2; i++)
                  supply.execute('Bearer ${f.token}', {
                    'type': 'issueInventory',
                    'itemId': item,
                    'qty': 1,
                    'clientRequestId': outOp,
                  }),
              ]);
              expect(results.where((r) => r['replayed'] == true), hasLength(3));
              expect(
                (await supplyStore.get(
                  'supply_items',
                  item,
                ))!.data['inventoryQty'],
                4,
              );
              expect(
                (await sos.read('Bearer ${f.token}', {
                  'type': 'getSosEventActions',
                  'sosEventId': id,
                }))['actions'],
                hasLength(1),
              );
            }
          } finally {
            sosStore.close();
            supply.close();
          }
        },
      );
      test(
        'email/password login, real ID Token lookup and role verification',
        () async {
          await f.role();
          final login = await f.auth.login({
            'type': 'login',
            'username': f.email,
            'password': f.password,
          });
          expect(login['success'], true);
          expect(login['authSource'], 'firebase');
          expect(
            (await f.auth.authenticate(
              'Bearer ${login['token']}',
              permission: 'sos.read',
            )).uid,
            f.uid,
          );
          await expectLater(
            f.auth.login({
              'username': f.email,
              'password': 'synthetic-wrong-password',
            }),
            throwsA(isA<FirebaseAdminException>()),
          );
        },
      );
      test(
        'resident account and role removal/disable do not grant admin',
        () async {
          await expectLater(
            f.auth.authenticate('Bearer ${f.token}'),
            throwsA(isA<FirebaseAdminException>()),
          );
          await f.role();
          await f.auth.authenticate('Bearer ${f.token}');
          await f.role(enabled: false);
          await expectLater(
            f.auth.authenticate('Bearer ${f.token}'),
            throwsA(isA<FirebaseAdminException>()),
          );
        },
      );
      test(
        'disabled real emulator account invalidates existing token immediately',
        () async {
          await f.role();
          await f.auth.authenticate('Bearer ${f.token}');
          await f.account('update', {
            'localId': f.uid,
            'disableUser': true,
          }, owner: true);
          await expectLater(
            f.auth.authenticate('Bearer ${f.token}'),
            throwsA(isA<FirebaseAdminException>()),
          );
        },
      );
      test(
        'actual emulator token expires under advanced verifier clock; live rejects unsigned tokens',
        () async {
          await f.role();
          final expired = f.createAuth(
            clock: () => DateTime.now().toUtc().add(const Duration(hours: 2)),
          );
          var network = 0;
          final live = FirebaseAdminAuth(
            project: 'demo-hucares-sos',
            database: '(default)',
            apiKey: 'unused',
            client: MockClient((_) async {
              network++;
              throw StateError('no network');
            }),
            roles: FirestoreReadonlyReader(
              MockClient((_) async => http.Response('{}', 404)),
            ),
          );
          try {
            await expectLater(
              expired.authenticate('Bearer ${f.token}'),
              throwsA(isA<FirebaseAdminException>()),
            );
            await expectLater(
              live.authenticate('Bearer ${f.token}'),
              throwsA(isA<FirebaseAdminException>()),
            );
            expect(network, 0); // No production JWK or account lookup.
          } finally {
            expired.close();
            live.close();
          }
          expect(
            await createFirebaseAdminAuth({'ADMIN_AUTH_MODE': 'sqlite'}),
            null,
          );
        },
      );
      test(
        'single-center admin has all business rights; disabled role revokes every HTTP capability',
        () async {
          await f.role(permissions: {});
          final config = FirebaseConfig.fromEnvironment({
            'FIREBASE_ENABLED': 'true',
            'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
          });
          final users = FirebaseUsersService(
            config,
            FirebaseUsersPolicy({}),
            FirestoreReadonlyReader(
              SosEmulatorClient(),
              emulator: Uri.parse('http://127.0.0.1:9099'),
            ),
          );
          final health = FirestoreHealthReportReader(
            config,
            {},
            FirestoreReadonlyReader(
              SosEmulatorClient(),
              emulator: Uri.parse('http://127.0.0.1:9099'),
            ),
          );
          final store = FirestoreSosEventStore(
            'demo-hucares-sos',
            SosEmulatorClient(),
            emulator: Uri.parse('http://127.0.0.1:9099'),
          );
          final sos = SosEventService(
            store,
            SosAdminGuard.firebase(f.auth),
            readsEnabled: true,
          );
          final supply = FirestoreSupplyService(
            FirestoreSupplyStore(
              project: 'demo-hucares-sos',
              reader: SosEmulatorClient(),
              emulator: Uri.parse('http://127.0.0.1:9099'),
            ),
            f.auth,
            readsEnabled: true,
          );
          try {
            final principal = await f.auth.authenticate('Bearer ${f.token}');
            expect(principal.fullBusinessAccess, true);
            expect(
              principal.permissions,
              containsAll(FirebaseAdminAuth.permissions),
            );
            users.policy.authorize(principal);
            health.authorize(principal);
            await f.role(enabled: false, permissions: {});
            await expectLater(
              sos.read('Bearer ${f.token}', {'type': 'getSosEvents'}),
              throwsA(isA<FirebaseAdminException>()),
            );
            await expectLater(
              supply.execute('Bearer ${f.token}', {'type': 'getInventory'}),
              throwsA(isA<FirebaseAdminException>()),
            );
            await expectLater(
              f.auth.authenticate('Bearer ${f.token}'),
              throwsA(isA<FirebaseAdminException>()),
            );
            await f.role();
            expect(
              (await f.auth.authenticate(
                'Bearer ${f.token}',
                permission: 'supply.read',
              )).uid,
              f.uid,
            );
          } finally {
            users.close();
            health.close();
            store.close();
            supply.close();
          }
        },
      );
    },
    skip: Platform.environment['FIREBASE_AUTH_EMULATOR_HOST'] == null
        ? 'Requires explicit local Auth and Firestore Emulators'
        : false,
  );
}
