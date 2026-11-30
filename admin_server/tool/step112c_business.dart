import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_readiness.dart';
import 'package:admin_server/services/firebase/staging_v2_scope.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';

void checkC(bool b, String code) {
  if (!b) throw StagingFailure(code);
}

class ParallelCommit extends http.BaseClient {
  final http.Client inner;
  Future<void> Function()? launch;
  final intervals = <String, int>{};
  ParallelCommit(this.inner);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (r.method == 'POST' &&
        r.url.path.endsWith(':commit') &&
        launch != null) {
      final f = launch!;
      launch = null;
      intervals['adminCommitStart'] = DateTime.now().microsecondsSinceEpoch;
      await f();
    }
    final reply = await inner.send(r);
    if (r.url.path.endsWith(':commit')) {
      intervals['adminCommitEnd'] = DateTime.now().microsecondsSinceEpoch;
    }
    return reply;
  }

  @override
  void close() => inner.close();
}

Future<void> main() async {
  final file = File('docs/step112c_approved_manifest.json');
  final m = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  checkC(
    Platform.environment['STEP112C_CLOUD_APPROVED'] == 'hucares-staging' &&
        m['project'] == 'hucares-staging' &&
        m['database'] == '(default)',
    'C_EXPLICIT_STAGING_APPROVAL_REQUIRED',
  );
  checkC(m['businessResult'] == null, 'C_ALREADY_COMPLETED_NO_REPEAT');
  final cfg = StagingConfig.load(Platform.environment);
  cfg.preflight(cfg.require('STAGING_PREFLIGHT_FILE'));
  final reader = await cfg.factory().createReader();
  final scoped = StagingV2Transport(
    await cfg.factory().createStagingWriterFromImpersonatedAdc(),
    m,
  );
  final user = StagingV2Transport(http.Client(), m, userIdentity: true);
  final hook = ParallelCommit(scoped);
  final store = FirestoreSupplyStore(
    project: StagingConfig.project,
    reader: reader,
    writer: hook,
    timeout: const Duration(seconds: 45),
  );
  final identities = m['identities'] as Map,
      admin = identities['adminUid'] as String,
      resident = identities['residentUid'] as String;
  final token = stagingReadTokenFile(
        Platform.environment['STAGING_ADMIN_TOKEN_FILE'],
        admin,
      ),
      residentToken = stagingReadTokenFile(
        Platform.environment['STAGING_RESIDENT_TOKEN_FILE'],
        resident,
      );
  final auth = FirebaseAdminAuth(
    project: StagingConfig.project,
    database: StagingConfig.database,
    apiKey: cfg.require('STAGING_AUTH_API_KEY'),
    client: http.Client(),
    roles: FirestoreReadonlyReader(reader),
  );
  final supply = FirestoreSupplyService(
    store,
    auth,
    readsEnabled: true,
    writesEnabled: true,
    requestIssueTracking: true,
  );
  final plan = m['businessPlan'] as Map,
      cases = plan['cases'] as Map,
      ops = plan['operationIds'] as Map;
  final outcomes = <String, Object?>{};
  Future<Map<String, Object?>> call(String type, Map<String, dynamic> b) =>
      supply.execute('Bearer $token', {'type': type, ...b});
  Future<Map<String, dynamic>?> raw(String path) async {
    final r = await reader.get(stagingUri('/documents/$path'));
    if (r.statusCode == 404) return null;
    checkC(r.statusCode == 200, 'C_READ_FAILED');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  Future<int> stock(String item) async =>
      (await store.get('supply_items', item))!.data['inventoryQty'] as int;
  Future<Map<String, Object?>> settle(Future<Object?> f) async {
    try {
      await f;
      return {'result': 'committed'};
    } on SupplyException catch (e) {
      return {'result': 'rejected', 'code': e.code, 'http': e.statusCode};
    }
  }

  try {
    checkC(
      (await auth.authenticate('Bearer $token')).uid == admin,
      'C_ADMIN_AUTH_REQUIRED',
    );
    final seeds = Map<String, dynamic>.from(plan['seedDocuments']);
    if (m['businessSeededAt'] == null) {
      for (final path in seeds.keys) {
        checkC(await raw(path) == null, 'C_SEED_TARGET_EXISTS');
      }
      final r = await scoped.post(
        stagingUri('/documents:commit'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'writes': [
            for (final e in seeds.entries)
              {
                'update': {
                  'name': '$stagingV2Database/documents/${e.key}',
                  'fields': e.value,
                },
                'currentDocument': {'exists': false},
              },
          ],
        }),
      );
      checkC(r.statusCode == 200, 'C_SEED_COMMIT_UNCONFIRMED');
      m['businessSeededAt'] = jsonDecode(r.body)['commitTime'];
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(m));
    }
    Future<void> setup(Map ids, String fund, String start) async {
      await call('confirmSupplyPledgeReceipt', {
        'pledgeId': ids['pledge'],
        'receivedQty': 5,
        'expectedVersion': 0,
        'clientRequestId': ops[fund],
      });
      checkC(await stock(ids['item']) == 5, 'C_FUNDING_STOCK');
      await call('startSupplyRequestProcessing', {
        'requestId': ids['request'],
        'expectedVersion': 0,
        'clientRequestId': ops[start],
      });
      checkC(await stock(ids['item']) == 5, 'C_START_MUST_NOT_ISSUE');
    }

    for (final label in ['requestRace', 'receiptRace']) {
      print('STEP112C_BUSINESS_PHASE=$label');
      final ids = cases[label] as Map;
      final receipt = label == 'receiptRace';
      if (!receipt) await setup(ids, 'request-fund', 'request-start');
      final times = <String, int>{};
      Future<void>? cancellation;
      final source = await raw(
        '${receipt ? 'supply_pledges' : 'supply_requests'}/${ids[receipt ? 'pledge' : 'request']}',
      );
      // Actual cancellation and admin commit are dispatched together. Never await
      // a cancellation blocked by an admin read lock before sending admin commit.
      hook.launch = () async {
        times['residentStart'] = DateTime.now().microsecondsSinceEpoch;
        cancellation = () async {
          final r = await user.post(
            stagingUri('/documents:commit'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $residentToken',
            },
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name': source!['name'],
                    'fields': encodeFirestoreFields({
                      'status': 'cancelled',
                      'updatedAt': DateTime.now().toUtc(),
                    }),
                  },
                  'updateMask': {
                    'fieldPaths': ['status', 'updatedAt'],
                  },
                  'currentDocument': {'updateTime': source['updateTime']},
                },
              ],
            }),
          );
          times['residentEnd'] = DateTime.now().microsecondsSinceEpoch;
          times['residentHttp'] = r.statusCode;
        }();
        await Future<void>.delayed(Duration.zero);
      };
      final input = receipt
          ? {
              'pledgeId': ids['pledge'],
              'receivedQty': 5,
              'expectedVersion': 0,
              'clientRequestId': ops['receipt-confirm'],
            }
          : {
              'requestId': ids['request'],
              'itemId': ids['item'],
              'unit': '瓶',
              'qty': 4,
              'expectedIssueVersion': 0,
              'clientRequestId': ops['request-issue'],
            };
      final type = receipt ? 'confirmSupplyPledgeReceipt' : 'issueInventory';
      final result = await settle(call(type, input));
      checkC(cancellation != null, 'C_CONCURRENT_CANCEL_NOT_LAUNCHED');
      await cancellation;
      times.addAll(hook.intervals);
      final overlap =
          times['residentStart']! < times['adminCommitEnd']! &&
          times['adminCommitStart']! < times['residentEnd']!;
      checkC(overlap, 'C_REQUESTS_DID_NOT_OVERLAP');
      final qty = await stock(ids['item']);
      final op = await store.get(
        'supply_operations',
        ops[receipt ? 'receipt-confirm' : 'request-issue'],
      );
      final committed = op != null;
      checkC(
        qty == (receipt ? (committed ? 5 : 0) : (committed ? 1 : 5)),
        'C_RACE_LEDGER_STOCK_MISMATCH',
      );
      final readback = await store.get(
        receipt ? 'supply_pledges' : 'supply_requests',
        ids[receipt ? 'pledge' : 'request'],
      );
      final replay = await settle(call(type, input));
      checkC(await stock(ids['item']) == qty, 'C_REPLAY_CHANGED_STOCK');
      outcomes[label] = {
        'admin': result,
        'residentHttp': times['residentHttp'],
        'requestsOverlap': overlap,
        'overlapMicroseconds':
            (times['adminCommitEnd']! < times['residentEnd']!
                ? times['adminCommitEnd']!
                : times['residentEnd']!) -
            (times['adminCommitStart']! > times['residentStart']!
                ? times['adminCommitStart']!
                : times['residentStart']!),
        'stock': qty,
        'physicalOperationExists': committed,
        'sourceStatus': readback!.data['status'],
        'replay': replay,
        'physicalLedgerNotUndoneBySourceCancellation': true,
        'residentCanCancelAfterPhysicalCommit':
            committed && readback.data['status'] == 'cancelled',
      };
    }
    print('STEP112C_BUSINESS_PHASE=adminRace');
    final ids = cases['adminRace'] as Map;
    await setup(ids, 'admin-fund', 'admin-start');
    final input = {
      'requestId': ids['request'],
      'itemId': ids['item'],
      'unit': '瓶',
      'qty': 4,
      'expectedIssueVersion': 0,
    };
    final results = await Future.wait([
      settle(
        call('issueInventory', {...input, 'clientRequestId': ops['admin-a']}),
      ),
      settle(
        call('issueInventory', {...input, 'clientRequestId': ops['admin-b']}),
      ),
    ]);
    checkC(
      results.where((r) => r['result'] == 'committed').length == 1 &&
          await stock(ids['item']) == 1,
      'C_PARALLEL_ADMIN_OVER_ISSUE',
    );
    checkC(
      (await store.get(
            'supply_request_issues',
            ids['request'],
          ))!.data['issuedQty'] ==
          4,
      'C_PARALLEL_ISSUE_LEDGER',
    );
    for (var i = 0; i < 2; i++) {
      final exists =
          await store.get(
            'supply_operations',
            ops[i == 0 ? 'admin-a' : 'admin-b'],
          ) !=
          null;
      checkC(
        exists == (results[i]['result'] == 'committed'),
        'C_PARTIAL_OPERATION',
      );
    }
    outcomes['concurrentAdministrators'] = {
      'sameVerifiedAdminTwoIndependentRequests': true,
      'parallelResults': results,
      'stock': 1,
      'issuedQty': 4,
      'exactlyOneOperationHistory': true,
    };
    outcomes['status'] = 'passed';
    outcomes['project'] = 'hucares-staging';
    outcomes['syntheticSeedDocuments'] = 8;
    outcomes['sourceCancellationPolicyStillNeedsCrossTeamAgreement'] = true;
    m['businessResult'] = outcomes;
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(m));
    print(jsonEncode(outcomes));
  } finally {
    auth.close();
    reader.close();
    hook.close();
    user.close();
  }
}
