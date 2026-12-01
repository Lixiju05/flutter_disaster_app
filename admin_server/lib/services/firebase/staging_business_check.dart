import 'dart:convert';
import 'package:http/http.dart' as http;
import '../sos/firestore_sos_event_store.dart';
import '../sos/sos_event_service.dart';
import '../sos/sos_event.dart';
import '../supply_firestore/firestore_supply_store.dart';
import '../supply_firestore/supply_service.dart';
import '../supply_firestore/supply_store.dart';
import '../notifications/notification_store.dart'
    show encodeFirestoreFields, decodeFirestoreFields;
import 'firebase_admin_auth.dart';
import 'staging_acceptance.dart';

void stagingAssert(bool value, String code) {
  if (!value) throw StagingFailure(code);
}

/// Reuses the existing services; no production bootstrap, HTTP listener or SQL.
class StagingBusinessCheck {
  final StagingManifest manifest;
  final http.Client reader, writer;
  final FirebaseAdminAuth auth;
  final String bearer, residentUid;
  final void Function()? checkpoint;
  StagingBusinessCheck(
    this.manifest,
    this.reader,
    this.writer,
    this.auth,
    this.bearer,
    this.residentUid, {
    this.checkpoint,
  });
  Future<void> commit(List<Map<String, Object?>> writes) async {
    final response = await writer.post(
      stagingUri('/documents:commit'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'writes': writes}),
    );
    stagingAssert(response.statusCode == 200, 'STAGING_SEED_NOT_CONFIRMED');
  }

  Future<void> capture() async {
    for (final path in manifest.paths) {
      final doc = await stagingGet(reader, path);
      if (doc != null) manifest.created[path] = doc['updateTime'] as String;
    }
  }

  Future<Map<String, Object?>> run() async {
    stagingAssert(
      manifest.state == 'planned' && manifest.created.isEmpty,
      'STAGING_RUN_ALREADY_STARTED',
    );
    final principal = await auth.authenticate(bearer);
    for (final permission in [
      'sos.read',
      'sos.write',
      'supply.read',
      'supply.requests.write',
      'inventory.write',
    ]) {
      principal.require(permission);
    }
    // Do not seed a profile or invent an Auth UID. It must be a pre-approved
    // synthetic resident profile already provisioned by the operator.
    final profile = await stagingGet(
      reader,
      'users/$residentUid',
      mask: ['name'],
    );
    stagingAssert(profile != null, 'STAGING_SYNTHETIC_PROFILE_REQUIRED');
    final fields = profile!['fields'];
    final nameField = fields is Map ? fields['name'] : null;
    final profileName = nameField is Map ? nameField['stringValue'] : null;
    stagingAssert(
      profileName is String &&
          profileName.trim().isNotEmpty &&
          profileName.length <= 120 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(profileName),
      'STAGING_SYNTHETIC_PROFILE_NAME_REQUIRED',
    );
    for (final path in manifest.paths) {
      stagingAssert(
        await stagingGet(reader, path) == null,
        'STAGING_DOCUMENT_ALREADY_EXISTS',
      );
    }
    manifest.state = 'running';
    checkpoint?.call();
    final sosStore = FirestoreSosEventStore(
      StagingConfig.project,
      writer,
      readClient: reader,
    );
    final sos = SosEventService(
      sosStore,
      SosAdminGuard.firebase(auth),
      readsEnabled: true,
      writesEnabled: true,
    );
    final supplyStore = FirestoreSupplyStore(
      project: StagingConfig.project,
      reader: reader,
      writer: writer,
    );
    final supply = FirestoreSupplyService(
      supplyStore,
      auth,
      readsEnabled: true,
      writesEnabled: true,
    );
    final prefix = manifest.runId, now = DateTime.now().toUtc();
    Future<Map<String, Object?>> supplyCall(
      String type,
      String op,
      Map<String, Object?> values,
    ) => supply.execute(bearer, {
      'type': type,
      'clientRequestId': '$prefix-$op',
      ...values,
    });
    Future<void> conflict(
      Future<Object?> Function() action,
      Set<String> codes,
    ) async {
      try {
        await action();
      } on SosException catch (e) {
        stagingAssert(codes.contains(e.code), 'STAGING_UNEXPECTED_CONFLICT');
        return;
      } on SupplyException catch (e) {
        stagingAssert(codes.contains(e.code), 'STAGING_UNEXPECTED_CONFLICT');
        return;
      }
      throw const StagingFailure('STAGING_EXPECTED_CONFLICT_MISSING');
    }

    try {
      await commit([
        for (final record in [
          {
            'path': 'sos_events/${manifest.event}',
            'data': {
              'schemaVersion': 1,
              'sosEventId': manifest.event,
              'reporterUid': residentUid,
              'name': 'Synthetic staging SOS',
              'createdAt': now,
              'stagingRunId': prefix,
              'resident': {
                'state': 'active',
                'reportedAt': now,
                'location': null,
                'description': 'Synthetic acceptance only',
              },
              'handling': {'status': 'pending', 'version': 0},
            },
          },
          {
            'path': 'supply_items/${manifest.item}',
            'data': {
              'name': 'Synthetic $prefix',
              'unit': 'bottle',
              'category': 'test',
              'inventoryQty': 5,
              'totalRequestedQty': 0,
              'totalPledgedQty': 0,
              'stagingRunId': prefix,
            },
          },
        ])
          {
            'update': {
              'name': '${StagingConfig.db}/documents/${record['path']}',
              'fields': encodeFirestoreFields(
                record['data'] as Map<String, Object?>,
              ),
            },
            'currentDocument': {'exists': false},
          },
      ]);
      final start = {
        'type': 'startSosEventProcessing',
        'sosEventId': manifest.event,
        'expectedVersion': 0,
        'clientRequestId': '$prefix-sos-start',
      };
      await sos.transition(bearer, start);
      stagingAssert(
        (await sos.transition(bearer, start))['replayed'] == true,
        'STAGING_SOS_REPLAY_FAILED',
      );
      await conflict(
        () => sos.transition(bearer, {
          ...start,
          'clientRequestId': '$prefix-sos-conflict',
        }),
        {'SOS_VERSION_CONFLICT'},
      );
      await sos.transition(bearer, {
        'type': 'completeSosEventProcessing',
        'sosEventId': manifest.event,
        'expectedVersion': 1,
        'clientRequestId': '$prefix-sos-complete',
      });
      await conflict(
        () => sosStore.transaction((tx) async {
          final original = (await tx.getEvent(manifest.event))!;
          tx.updateHandling(manifest.event, original, {
            'status': 'processing',
            'version': 999,
          }, {});
          tx.createAction(manifest.event, '$prefix-sos-complete', {
            'schemaVersion': 1,
            'sosEventId': manifest.event,
            'operationId': '$prefix-sos-complete',
            'action': 'completeSosEventProcessing',
          });
          return null;
        }),
        {'SOS_RETRY_REQUIRED'},
      );
      final request = {'requestId': manifest.request};
      await supplyCall('addSupplyRequest', 'request-create', {
        ...request,
        'userId': residentUid,
        'itemId': manifest.item,
        'qty': 2,
      });
      final before = (await supplyStore.get(
        'supply_items',
        manifest.item,
      ))!.data;
      await supplyCall('startSupplyRequestProcessing', 'handling-start', {
        ...request,
        'expectedVersion': 0,
      });
      await conflict(
        () => supplyCall(
          'completeSupplyRequestProcessing',
          'handling-complete',
          {...request, 'expectedVersion': 1},
        ),
        {'SUPPLY_ISSUANCE_VERIFICATION_REQUIRED'},
      );
      await conflict(
        () => supplyCall(
          'completeSupplyRequestProcessing',
          'handling-conflict',
          {...request, 'expectedVersion': 0},
        ),
        {'SUPPLY_HANDLING_CONFLICT'},
      );
      final after = (await supplyStore.get(
        'supply_items',
        manifest.item,
      ))!.data;
      stagingAssert(
        after['inventoryQty'] == before['inventoryQty'] &&
            after['totalRequestedQty'] == before['totalRequestedQty'],
        'STAGING_HANDLING_CHANGED_STOCK',
      );
      stagingAssert(
        (await supplyStore.get(
              'supply_requests',
              manifest.request,
            ))!.data['status'] ==
            'pending',
        'STAGING_RESIDENT_STATE_CHANGED',
      );
      for (final step in [
        ('updateStock', 'intake', 3),
        ('issueInventory', 'issue', 2),
      ]) {
        final values = {'itemId': manifest.item, 'qty': step.$3};
        await supplyCall(step.$1, step.$2, values);
        stagingAssert(
          (await supplyCall(step.$1, step.$2, values))['replayed'] == true,
          'STAGING_INVENTORY_REPLAY_FAILED',
        );
      }
      stagingAssert(
        (await supplyStore.get(
              'supply_items',
              manifest.item,
            ))!.data['inventoryQty'] ==
            6,
        'STAGING_STOCK_MISMATCH',
      );
      // Existing immutable receipt makes the SECOND write fail on the server;
      // check that the first inventory write was not partially committed.
      await conflict(
        () => supplyStore.transaction((tx) async {
          final item = (await tx.get('supply_items', manifest.item))!;
          tx.update('supply_items', item, {'inventoryQty': 999});
          tx.create('supply_operations', '$prefix-issue', {
            'type': 'issueInventory',
          });
          return null;
        }),
        {'SUPPLY_RETRY_REQUIRED'},
      );
      stagingAssert(
        (await supplyStore.get(
              'supply_items',
              manifest.item,
            ))!.data['inventoryQty'] ==
            6,
        'STAGING_ROLLBACK_FAILED',
      );
      final event = (await sosStore.getEvent(manifest.event))!;
      stagingAssert(
        (event.data['handling'] as Map)['status'] == 'completed' &&
            (event.data['handling'] as Map)['version'] == 2,
        'STAGING_SOS_STATE_MISMATCH',
      );
      for (final suffix in ['sos-start', 'sos-complete']) {
        final action = await stagingGet(
          reader,
          'sos_events/${manifest.event}/actions/$prefix-$suffix',
        );
        stagingAssert(action != null, 'STAGING_HISTORY_MISSING');
      }
      final handling = await supply.execute(bearer, {
        'type': 'getSupplyRequestById',
        ...request,
      });
      stagingAssert(
        ((handling['data'] as Map)['handling'] as Map)['status'] ==
            'processing',
        'STAGING_HANDLING_STATE_MISMATCH',
      );
      manifest.state = 'passed';
      return {
        'status': 'passed',
        'project': StagingConfig.project,
        'sos': 'completed',
        'handling': 'processing',
        'handlingCompletion': 'not_verified_requires_issuance_manifest',
        'stockQty': 6,
        'idempotency': true,
        'versionConflict': true,
        'rollback': true,
        'deliveryVerified': false,
      };
    } catch (_) {
      manifest.state = 'failed';
      rethrow;
    } finally {
      await capture();
      checkpoint?.call();
    }
  }
}

Future<Map<String, Object?>> stagingReaderDenial(
  http.Client client,
  StagingManifest manifest,
) async {
  final path = 'supply_operations/${manifest.runId}-reader-denial';
  stagingAssert(
    await stagingGet(client, path) == null,
    'STAGING_DOCUMENT_ALREADY_EXISTS',
  );
  final response = await client.post(
    stagingUri('/documents:commit'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({
      'writes': [
        {
          'update': {
            'name': '${StagingConfig.db}/documents/$path',
            'fields': {
              'stagingRunId': {'stringValue': manifest.runId},
            },
          },
          'currentDocument': {'exists': false},
        },
      ],
    }),
  );
  if (response.statusCode == 200) {
    final doc = await stagingGet(client, path);
    if (doc != null) manifest.created[path] = doc['updateTime'] as String;
    manifest.state = 'failed';
    throw const StagingFailure('STAGING_READER_UNEXPECTED_WRITE_ACCESS');
  }
  Object? raw;
  try {
    raw = jsonDecode(response.body);
  } catch (_) {
    /* redact */
  }
  final error = raw is Map ? raw['error'] : null;
  final details = error is Map ? error['details'] : null;
  final otherCause =
      details is List &&
      details.any(
        (d) =>
            d is Map &&
            {
              'SERVICE_DISABLED',
              'API_DISABLED',
              'ACCESS_TOKEN_SCOPE_INSUFFICIENT',
            }.contains(d['reason']),
      );
  stagingAssert(
    response.statusCode == 403 &&
        error is Map &&
        error['status'] == 'PERMISSION_DENIED' &&
        !otherCause,
    'STAGING_DENIAL_NOT_PROVEN',
  );
  return {
    'status': 'passed',
    'httpStatus': 403,
    'identity': 'reader',
    'cloudIamWriteDenied': true,
  };
}

Future<Map<String, Object?>> stagingCleanup(
  http.Client client,
  StagingManifest manifest,
  String confirmation,
) async {
  stagingAssert(
    confirmation == manifest.runId && manifest.created.isNotEmpty,
    'STAGING_CLEANUP_CONFIRMATION_REQUIRED',
  );
  final writes = <Map<String, Object?>>[];
  for (final entry in manifest.created.entries) {
    final doc = await stagingGet(client, entry.key);
    stagingAssert(
      doc != null && doc['updateTime'] == entry.value,
      'STAGING_CLEANUP_DOCUMENT_CHANGED',
    );
    final fields = decodeFirestoreFields(doc!['fields'] as Map);
    if (fields.containsKey('stagingRunId')) {
      stagingAssert(
        fields['stagingRunId'] == manifest.runId,
        'STAGING_CLEANUP_OWNER_MISMATCH',
      );
    }
    writes.add({
      'delete': '${StagingConfig.db}/documents/${entry.key}',
      'currentDocument': {'updateTime': entry.value},
    });
  }
  final result = await client.post(
    stagingUri('/documents:commit'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'writes': writes}),
  );
  stagingAssert(result.statusCode == 200, 'STAGING_CLEANUP_NOT_CONFIRMED');
  for (final path in manifest.created.keys) {
    stagingAssert(
      await stagingGet(client, path) == null,
      'STAGING_CLEANUP_VERIFY_FAILED',
    );
  }
  manifest.state = 'cleaned';
  return {'status': 'cleaned', 'documents': writes.length};
}
