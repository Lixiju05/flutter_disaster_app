import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/staging_v2_scope.dart';
import 'package:admin_server/services/firebase/staging_readiness.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/mesh_supply_reader.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show decodeFirestoreFields, encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/sos_event.dart';

void check(bool value, String code) {
  if (!value) throw StagingFailure(code);
}

String? lastScopeFailure;

class Hook extends http.BaseClient {
  final http.Client inner;
  Future<void> Function(http.Request)? before;
  Hook(this.inner);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (before != null && r is http.Request) await before!(r);
    try {
      return await inner.send(r);
    } on StagingV2Failure catch (e) {
      lastScopeFailure = e.code;
      rethrow;
    }
  }

  @override
  void close() => inner.close();
}

Future<void> main(List<String> args) async {
  final file = File('docs/step112b_approved_manifest.json');
  final m = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  final cfg = StagingConfig.load(Platform.environment);
  final reader = await cfg.factory().createReader();
  StagingV2Transport? scoped;
  FirebaseAdminAuth? auth;
  final outcomes = <String, Object?>{};
  Future<Map<String, dynamic>?> raw(String path) async {
    final r = await reader.get(stagingUri('/documents/$path'));
    if (r.statusCode == 404) return null;
    check(r.statusCode == 200, 'STAGING_GET_FAILED');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  final seed = m['seedDocuments'] as Map<String, dynamic>,
      run = m['runId'] as String;
  final c = m['cases'] as Map, identity = m['identities'] as Map;
  final uid = identity['residentUid'] as String,
      admin = identity['adminUid'] as String;
  try {
    check(
      args.length == 1 &&
          {'seed', 'read', 'audit', 'run'}.contains(args.single),
      'STAGING_COMMAND_REQUIRED',
    );
    if (args.single == 'audit') {
      final operations = <String, bool>{};
      for (final label in [
        'receipt',
        'start',
        'issue-one',
        'issue-two',
        'complete',
        'cancel-start',
        'cancel-issue',
        'receipt-cancel',
      ]) {
        operations[label] = await raw('supply_operations/$run-$label') != null;
      }
      final item = await raw('supply_items/${c['itemId']}');
      final handling = await raw('supply_request_handling/${c['requestId']}');
      final issue = await raw('supply_request_issues/${c['requestId']}');
      print(
        jsonEncode({
          'status': 'read_only_reconciliation',
          'stock': item?['fields']['inventoryQty'],
          'handlingFields': handling?['fields'],
          'issueFields': issue?['fields'],
          'operations': operations,
          'dataWrites': 0,
        }),
      );
      return;
    }
    if (args.single == 'seed') {
      check(!m.containsKey('seededAt'), 'STAGING_SEED_ALREADY_COMPLETED');
      for (final e in seed.entries) {
        check(await raw(e.key) == null, 'STAGING_SEED_TARGET_ALREADY_EXISTS');
        if (e.key.startsWith('mesh_reports/')) {
          final d = decodeFirestoreFields(e.value as Map);
          for (final k in ['rawPacket', 'announcement']) {
            d[k] = base64Decode(e.value[k]['bytesValue']);
          }
          check(
            (await verifyMeshProof(d)).status == 'signature_verified',
            'STAGING_MESH_PREFLIGHT_SIGNATURE',
          );
        }
      }
      final writer = await cfg
          .factory()
          .createStagingWriterFromImpersonatedAdc();
      check(
        writer.projectId == StagingConfig.project &&
            writer.databaseId == StagingConfig.database &&
            writer.serviceAccount == StagingConfig.writer,
        'STAGING_WRITER_IDENTITY_REQUIRED',
      );
      scoped = StagingV2Transport(writer, m);
      final r = await scoped.post(
        stagingUri('/documents:commit'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'writes': [
            for (final e in seed.entries)
              {
                'update': {
                  'name': '${StagingConfig.db}/documents/${e.key}',
                  'fields': e.value,
                },
                'currentDocument': {'exists': false},
              },
          ],
        }),
      );
      check(r.statusCode == 200, 'STAGING_SEED_COMMIT_NOT_CONFIRMED');
      check(
        (jsonDecode(r.body)['writeResults'] as List).length == seed.length,
        'STAGING_SEED_ACK_INVALID',
      );
      for (final path in seed.keys) {
        check(await raw(path) != null, 'STAGING_SEED_READBACK_FAILED');
      }
      m['seededAt'] = jsonDecode(r.body)['commitTime'];
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(m),
        flush: true,
      );
      print(
        jsonEncode({
          'status': 'seeded',
          'project': 'hucares-staging',
          'documentsCreated': seed.length,
          'allTargetsAbsentBeforeCreate': true,
          'meshProofsVerifiedBeforeWrite': 2,
          'cleanupExecuted': false,
        }),
      );
      return;
    }
    check(m['seededAt'] is String, 'STAGING_SEED_REQUIRED');
    if (args.single == 'read') {
      final store = FirestoreSupplyStore(
        project: StagingConfig.project,
        reader: reader,
      );
      final mesh = await MeshReportReader(
        FirestoreMeshSource(store),
      ).read({'type': 'getMeshReports', 'limit': 100});
      final ownHandles = [
        for (final d in m['devices']) d['handle'],
      ].take(2).toSet();
      final rows = (mesh['data'] as List)
          .where((r) => ownHandles.contains(r['reporterHandle']))
          .toList();
      check(
        rows.length == 2 &&
            rows.every(
              (r) =>
                  r['signatureStatus'] == 'signature_verified' &&
                  r['uidVerified'] == true &&
                  r['latitude'] == null &&
                  r['longitude'] == null &&
                  r['gatewayUid'] != r['uid'],
            ),
        'MESH_CLOUD_PROOF_OR_IDENTITY_FAILED',
      );
      final packets = await MeshSupplyReader(
        store,
      ).read({'type': 'getMeshSupplyPackets', 'limit': 100});
      final reports = (packets['data'] as List)
          .where((p) => p['exchangeId'] == c['exchangeId'])
          .toList();
      check(
        reports.length == 2 &&
            reports.where((p) => p['duplicateOnPage'] == true).length == 1 &&
            reports.every((p) => p['onlineMatch'] == 'matched'),
        'MESH_EXCHANGE_LINK_OR_DEDUP_FAILED',
      );
      m['readerResult'] = {
        'status': 'passed',
        'cloudMeshRows': 2,
        'rawAndCompressedVerified': true,
        'uniqueRegistryMatches': 2,
        'noGpsRows': 2,
        'gatewayNotReporter': true,
        'exchangePackets': 2,
        'duplicateFlags': 1,
        'onlineExchangeMatches': 2,
        'dataWrites': 0,
      };
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(m),
        flush: true,
      );
      print(jsonEncode(m['readerResult']));
      return;
    }
    if (m['businessResult'] is Map &&
        m['businessResult']['status'] == 'passed') {
      print(jsonEncode({'status': 'previously_verified', 'newCloudWrites': 0}));
      return;
    }
    cfg.preflight(cfg.require('STAGING_PREFLIGHT_FILE'));
    final token = stagingReadTokenFile(
      Platform.environment['STAGING_ADMIN_TOKEN_FILE'],
      admin,
    );
    final residentToken = stagingReadTokenFile(
      Platform.environment['STAGING_RESIDENT_TOKEN_FILE'],
      uid,
    );
    auth = FirebaseAdminAuth(
      project: StagingConfig.project,
      database: StagingConfig.database,
      apiKey: cfg.require('STAGING_AUTH_API_KEY'),
      client: http.Client(),
      roles: FirestoreReadonlyReader(reader),
    );
    final principal = await auth.authenticate('Bearer $token');
    check(principal.uid == admin, 'STAGING_ADMIN_UID_REQUIRED');
    try {
      await auth.authenticate('Bearer $residentToken');
      throw const StagingFailure('STAGING_RESIDENT_ESCALATED');
    } on FirebaseAdminException catch (e) {
      check(e.statusCode == 403, 'STAGING_RESIDENT_ROLE_DENIAL_REQUIRED');
    }
    outcomes['auth'] = {
      'adminVerified': true,
      'residentRejected': true,
      'identity': 'firebase_id_token',
      'noSqliteFallback': true,
    };
    scoped = StagingV2Transport(
      await cfg.factory().createStagingWriterFromImpersonatedAdc(),
      m,
    );
    final hook = Hook(scoped);
    final store = FirestoreSupplyStore(
      project: StagingConfig.project,
      reader: reader,
      writer: hook,
      timeout: const Duration(seconds: 30),
    );
    final supply = FirestoreSupplyService(
      store,
      auth,
      readsEnabled: true,
      writesEnabled: true,
      meshReadsEnabled: true,
      requestIssueTracking: true,
    );
    final bearer = 'Bearer $token';
    Future<Map<String, Object?>> call(String type, Map<String, dynamic> b) =>
        supply.execute(bearer, {'type': type, ...b});
    Future<int> stock() async =>
        (await store.get('supply_items', c['itemId']))!.data['inventoryQty']
            as int;
    Future<void> reject(Future<Object?> Function() op, String label) async {
      try {
        await op();
        throw StagingFailure('EXPECTED_REJECTION_$label');
      } on SupplyException catch (e) {
        check(
          e.statusCode == 409 || e.statusCode == 400,
          'WRONG_REJECTION_$label',
        );
        outcomes[label] = {'rejected': true, 'code': e.code};
      } on SosException catch (e) {
        check(e.statusCode == 409, 'WRONG_REJECTION_$label');
        outcomes[label] = {'rejected': true, 'code': e.code};
      }
    }

    final completedSupply = await store.get(
      'supply_operations',
      '$run-complete',
    );
    if (completedSupply != null) {
      final source = await store.get('supply_requests', c['requestId']);
      final handling = await store.get(
        'supply_request_handling',
        c['requestId'],
      );
      final issuance = await store.get('supply_request_issues', c['requestId']);
      final item = await store.get('supply_items', c['itemId']);
      check(
        await stock() == 2 &&
            handling?.data['status'] == 'completed' &&
            handling?.data['version'] == 2 &&
            issuance?.data['issuedQty'] == 3 &&
            source?.data['status'] == 'pending' &&
            item?.data['totalRequestedQty'] == 9,
        'STAGING_COMPLETED_SUPPLY_RECONCILIATION_FAILED',
      );
      for (final id in [
        'receipt',
        'start',
        'issue-one',
        'issue-two',
        'complete',
      ]) {
        final op = await store.get('supply_operations', '$run-$id');
        check(
          op?.data['actorFirebaseUid'] == admin,
          'STAGING_PRIOR_OPERATION_ACTOR_INVALID',
        );
      }
      outcomes['supply'] = {
        'initialStock': 0,
        'received': 5,
        'issued': 3,
        'finalStock': 2,
        'AStatus': 'completed',
        'residentStatus': 'pending',
        'totalRequestedQtyUnchanged': true,
        'priorCommittedOperationsReconciled': true,
        'priorObservedRejections': [
          'receiptVersion',
          'partialCompletion',
          'overIssue',
          'issueVersion',
        ],
        'notReexecutedAfterCompletion': true,
      };
    } else {
      final receiptAlready = await store.get(
        'supply_operations',
        '$run-receipt',
      );
      final oneAlready = await store.get('supply_operations', '$run-issue-one');
      check(
        await store.get('supply_operations', '$run-issue-two') == null &&
            await stock() ==
                (receiptAlready == null
                    ? 0
                    : oneAlready == null
                    ? 5
                    : 4),
        'STAGING_PARTIAL_STATE_REQUIRES_RECONCILIATION',
      );
      final receiptPhaseStock = oneAlready == null ? 5 : 4;
      final receive = {
        'pledgeId': c['pledgeId'],
        'receivedQty': 5,
        'expectedVersion': 0,
        'clientRequestId': '$run-receipt',
      };
      await call('confirmSupplyPledgeReceipt', receive);
      check(await stock() == receiptPhaseStock, 'RECEIPT_STOCK');
      check(
        (await call('confirmSupplyPledgeReceipt', receive))['replayed'] == true,
        'RECEIPT_IDEMPOTENCY',
      );
      check(await stock() == receiptPhaseStock, 'RECEIPT_DUPLICATE_STOCK');
      await reject(
        () => call('confirmSupplyPledgeReceipt', {
          ...receive,
          'clientRequestId': '$run-receipt-conflict',
        }),
        'receiptVersion',
      );
      await call('startSupplyRequestProcessing', {
        'requestId': c['requestId'],
        'expectedVersion': 0,
        'clientRequestId': '$run-start',
      });
      check(await stock() == receiptPhaseStock, 'START_MUST_NOT_ISSUE');
      final one = {
        'requestId': c['requestId'],
        'itemId': c['itemId'],
        'unit': '瓶',
        'qty': 1,
        'expectedIssueVersion': 0,
        'clientRequestId': '$run-issue-one',
      };
      await call('issueInventory', one);
      check(await stock() == 4, 'PARTIAL_ISSUE');
      check(
        (await call('issueInventory', one))['replayed'] == true &&
            await stock() == 4,
        'ISSUE_IDEMPOTENCY',
      );
      await reject(
        () => call('completeSupplyRequestProcessing', {
          'requestId': c['requestId'],
          'expectedVersion': 1,
          'clientRequestId': '$run-early',
        }),
        'partialCompletion',
      );
      await reject(
        () => call('issueInventory', {
          'itemId': c['itemId'],
          'unit': '瓶',
          'qty': 999,
          'clientRequestId': '$run-issue-over',
        }),
        'overIssue',
      );
      await reject(
        () => call('issueInventory', {
          ...one,
          'clientRequestId': '$run-issue-version',
        }),
        'issueVersion',
      );
      await call('issueInventory', {
        ...one,
        'qty': 2,
        'expectedIssueVersion': 1,
        'clientRequestId': '$run-issue-two',
      });
      check(await stock() == 2, 'FINAL_ISSUE');
      await call('completeSupplyRequestProcessing', {
        'requestId': c['requestId'],
        'expectedVersion': 1,
        'clientRequestId': '$run-complete',
      });
      check(await stock() == 2, 'COMPLETE_MUST_NOT_ISSUE');
      final request = await store.get('supply_requests', c['requestId']);
      check(request!.data['status'] == 'pending', 'RESIDENT_STATUS_CHANGED');
      check(
        (await store.get(
              'supply_items',
              c['itemId'],
            ))!.data['totalRequestedQty'] ==
            9,
        'RESIDENT_COUNTER_CHANGED',
      );
      outcomes['supply'] = {
        'initialStock': 0,
        'received': 5,
        'issued': 3,
        'finalStock': 2,
        'AStatus': 'completed',
        'residentStatus': 'pending',
        'totalRequestedQtyUnchanged': true,
        'idempotency': true,
      };
    }
    Future<void> cancelSource(String collection, String id) async {
      final doc = await raw('$collection/$id');
      check(doc != null, 'CANCEL_SOURCE_MISSING');
      if (doc!['fields']['status']['stringValue'] == 'cancelled') return;
      final r = await scoped!.post(
        stagingUri('/documents:commit'),
        body: jsonEncode({
          'writes': [
            {
              'update': {
                'name': '${StagingConfig.db}/documents/$collection/$id',
                'fields': encodeFirestoreFields({
                  'status': 'cancelled',
                  'updatedAt': DateTime.now().toUtc(),
                }),
              },
              'updateMask': {
                'fieldPaths': ['status', 'updatedAt'],
              },
              'currentDocument': {'updateTime': doc['updateTime']},
            },
          ],
        }),
      );
      check(r.statusCode == 200, 'CANCEL_NOT_COMMITTED');
    }

    await call('startSupplyRequestProcessing', {
      'requestId': c['cancelRequestId'],
      'expectedVersion': 0,
      'clientRequestId': '$run-cancel-start',
    });
    var raced = false;
    hook.before = (r) async {
      if (!r.url.path.endsWith(':beginTransaction') || raced) return;
      raced = true;
      await cancelSource('supply_requests', c['cancelRequestId']);
    };
    await reject(
      () => call('issueInventory', {
        'requestId': c['cancelRequestId'],
        'itemId': c['itemId'],
        'unit': '瓶',
        'qty': 1,
        'expectedIssueVersion': 0,
        'clientRequestId': '$run-cancel-issue',
      }),
      'cancelBeforeIssueTransaction',
    );
    hook.before = null;
    check(raced && await stock() == 2, 'CANCEL_RACE_STOCK_CHANGED');
    var pledgeRaced = false;
    hook.before = (r) async {
      if (!r.url.path.endsWith(':beginTransaction') || pledgeRaced) return;
      pledgeRaced = true;
      await cancelSource('supply_pledges', c['cancelPledgeId']);
    };
    await reject(
      () => call('confirmSupplyPledgeReceipt', {
        'pledgeId': c['cancelPledgeId'],
        'receivedQty': 5,
        'expectedVersion': 0,
        'clientRequestId': '$run-receipt-cancel',
      }),
      'cancelBeforeReceiptTransaction',
    );
    hook.before = null;
    check(pledgeRaced && await stock() == 2, 'CANCEL_RECEIPT_STOCK_CHANGED');
    outcomes['cancellationCoverage'] = {
      'cancelBeforeTransactionCloudVerified': true,
      'simultaneousPessimisticLockRaceCloudVerified': false,
      'reason':
          'Awaiting an external cancel while holding a transaction read lock deadlocks; use deterministic cancel-first ordering, preserve concurrent Emulator evidence separately.',
    };
    final fail = await scoped.post(
      stagingUri('/documents:commit'),
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name':
                  '${StagingConfig.db}/documents/supply_items/${c['itemId']}',
              'fields': encodeFirestoreFields({'inventoryQty': 999}),
            },
            'updateMask': {
              'fieldPaths': ['inventoryQty'],
            },
            'currentDocument': {'updateTime': '1970-01-01T00:00:00Z'},
          },
          {
            'update': {
              'name':
                  '${StagingConfig.db}/documents/supply_operations/$run-rollback',
              'fields': encodeFirestoreFields({
                'type': 'atomic_rollback_probe',
                'actorFirebaseUid': admin,
              }),
            },
            'currentDocument': {'exists': false},
          },
        ],
      }),
    );
    check(
      fail.statusCode >= 400 &&
          await stock() == 2 &&
          await raw('supply_operations/$run-rollback') == null,
      'ATOMIC_ROLLBACK_FAILED',
    );
    outcomes['atomicRollback'] = {
      'http': fail.statusCode,
      'stockUnchanged': true,
      'operationAbsent': true,
    };
    final sos = SosEventService(
      FirestoreSosEventStore(StagingConfig.project, scoped, readClient: reader),
      SosAdminGuard.firebase(auth),
      readsEnabled: true,
      writesEnabled: true,
    );
    final priorSos = await raw('sos_events/${c['sosId']}');
    if (priorSos?['fields']['handling']['mapValue']['fields']['status']['stringValue'] !=
        'completed') {
      final started = <Map<String, dynamic>>[];
      for (final op in ['sos-start', 'sos-concurrent-b']) {
        started.add({
          'type': 'startSosEventProcessing',
          'sosEventId': c['sosId'],
          'expectedVersion': 0,
          'clientRequestId': '$run-$op',
        });
      }
      final wins = await Future.wait([
        for (final input in started)
          (() async {
            try {
              await sos.transition(bearer, input);
              return input;
            } on SosException catch (e) {
              check(e.statusCode == 409, 'SOS_CONCURRENT_ERROR');
              return null;
            }
          })(),
      ]);
      check(wins.whereType<Map>().length == 1, 'SOS_CONCURRENT_WINNER_COUNT');
      check(
        (await sos.transition(
              bearer,
              wins.whereType<Map<String, dynamic>>().single,
            ))['replayed'] ==
            true,
        'SOS_REPLAY_FAILED',
      );
      await reject(
        () => sos.transition(bearer, {
          'type': 'startSosEventProcessing',
          'sosEventId': c['withdrawnSosId'],
          'expectedVersion': 0,
          'clientRequestId': '$run-sos-withdrawn',
        }),
        'withdrawnSos',
      );
      await sos.transition(bearer, {
        'type': 'completeSosEventProcessing',
        'sosEventId': c['sosId'],
        'expectedVersion': 1,
        'clientRequestId': '$run-sos-complete',
        'confirmationMethod': 'hospital',
        'note': 'Staging synthetic confirmation',
      });
    }
    final history = await sos.read(bearer, {
      'type': 'getSosEventActions',
      'sosEventId': c['sosId'],
      'limit': 25,
    });
    final sosActions = history['actions'] as List;
    check(
      sosActions.length == 2 &&
          sosActions.every(
            (a) => a['actorFirebaseUid'] == admin && a['actedAt'] is String,
          ),
      'SOS_HISTORY_ACTOR_OR_TIMESTAMP_FAILED',
    );
    outcomes['sos'] = {
      'status': 'completed',
      'version': 2,
      'concurrentWinners': 1,
      'historyReturned': sosActions.length == 2,
      'residentStateUnchanged':
          (await raw(
            'sos_events/${c['sosId']}',
          ))!['fields']['resident']['mapValue']['fields']['state']['stringValue'] ==
          'active',
    };
    final health = HealthHandlingService(store, auth, writesEnabled: true);
    final before = await health.execute(bearer, {
      'type': 'getHealthReportHandling',
      'uid': uid,
    });
    final rev = (before['handling'] as Map)['reportRevision'];
    if ((before['handling'] as Map)['status'] != 'completed') {
      final hstart = {
        'type': 'startHealthReportProcessing',
        'uid': uid,
        'reportRevision': rev,
        'expectedVersion': 0,
        'clientRequestId': '$run-health-start',
      };
      await health.execute(bearer, hstart);
      check(
        (await health.execute(bearer, hstart))['replayed'] == true,
        'HEALTH_REPLAY',
      );
      await reject(
        () => health.execute(bearer, {
          ...hstart,
          'clientRequestId': '$run-health-conflict',
        }),
        'healthVersion',
      );
      await health.execute(bearer, {
        'type': 'completeHealthReportProcessing',
        'uid': uid,
        'reportRevision': rev,
        'expectedVersion': 1,
        'clientRequestId': '$run-health-complete',
        'confirmationMethod': 'hospital',
        'note': 'Staging synthetic',
      });
    }
    final healthDoc = await store.get('health_reports', uid);
    check(
      healthDoc!.data['status'] == '重傷' &&
          healthDoc.data['taskStatus'] == 'accepted' &&
          healthDoc.data['sos'] == false,
      'HEALTH_STATE_OVERWRITTEN',
    );
    final healthHistory = await health.execute(bearer, {
      'type': 'getHealthReportActions',
      'uid': uid,
      'limit': 25,
    });
    final healthActions = healthHistory['actions'] as List;
    check(
      healthActions.length == 2 &&
          healthActions.every(
            (a) => a['actorFirebaseUid'] == admin && a['createdAt'] is String,
          ),
      'HEALTH_HISTORY_ACTOR_OR_TIMESTAMP_FAILED',
    );
    outcomes['health'] = {
      'historyActions': healthActions.length,
      'handling': 'completed',
      'healthUnchanged': '重傷',
      'mutualAidUnchanged': 'accepted',
      'sosUnchanged': false,
    };
    final mesh = await call('getMeshReports', {'limit': 100});
    outcomes['mesh'] = {
      'queryExecuted': true,
      'responseKeys': mesh.keys.toList(),
      'noStockMutation': await stock() == 2,
    };
    final packets = await call('getMeshSupplyPackets', {'limit': 100});
    outcomes['meshSupply'] = {
      'queryExecuted': true,
      'responseKeys': packets.keys.toList(),
      'stockUnchanged': await stock() == 2,
    };
    m['businessResult'] = {
      'status': 'passed',
      'testedAtUtc': DateTime.now().toUtc().toIso8601String(),
      'results': outcomes,
    };
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(m),
      flush: true,
    );
    print(
      jsonEncode({
        'status': 'passed',
        'project': 'hucares-staging',
        'cloudBusinessTests': outcomes,
        'cleanupExecuted': false,
      }),
    );
  } catch (e) {
    final code = e is StagingV2Failure
        ? e.code
        : e is StagingFailure
        ? e.code
        : e is SupplyException
        ? e.code
        : e is SosException
        ? e.code
        : e is FirebaseAdminException
        ? e.code
        : e is FirebaseConnectionException
        ? e.code
        : e.runtimeType.toString();
    print(
      jsonEncode({
        'status': 'stopped',
        'code': code,
        'project': 'hucares-staging',
        'completedChecks': outcomes.keys.toList(),
        if (lastScopeFailure != null) 'scopeFailure': lastScopeFailure,
        'noAutomaticRetry': true,
      }),
    );
    exitCode = 1;
  } finally {
    scoped?.close();
    auth?.close();
    reader.close();
  }
}
