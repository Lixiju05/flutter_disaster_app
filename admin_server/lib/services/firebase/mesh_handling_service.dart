import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../supply_firestore/supply_service.dart' show supplyTime;
import '../supply_firestore/supply_store.dart';
import 'firebase_admin_auth.dart';
import 'mesh_report_reader.dart';
import '../sos/rescue_confirmation.dart';

const meshHandlingTypes = {
  'getMeshReportHandling',
  'getMeshReportActions',
  'startMeshReportProcessing',
  'completeMeshReportProcessing',
};

/// Local administrative assessment of ONE signed snapshot, NOT a resident SOS
/// lifecycle. A newer snapshot never inherits completion, even for the same UID.
/// Original Gateway evidence is never written. No production activation path.
class MeshHandlingService {
  final SupplyStore store;
  final MeshReportReader reader;
  final FirebaseAdminAuth auth;
  final bool localWritesApproved;
  MeshHandlingService(
    this.store,
    this.reader,
    this.auth, {
    this.localWritesApproved = false,
  });

  static Object? _bytes(Object? v) =>
      v is List && v.every((x) => x is int) ? base64Encode(v.cast<int>()) : v;
  static String evidence(SupplyDocument d) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            d.id,
            _bytes(d.data['rawPacket']),
            _bytes(d.data['announcement']),
            d.data['status'],
            d.data['sos'],
            d.data['lat'],
            d.data['lng'],
            supplyTime(d.data['reportTime']),
          ]),
        ),
      )
      .toString();

  Future<Map<String, Object?>> execute(
    String? bearer,
    Map<String, dynamic> input,
  ) async {
    final type = input['type'];
    final writing =
        type == 'startMeshReportProcessing' ||
        type == 'completeMeshReportProcessing';
    final admin = await auth.authenticate(
      bearer,
      permission: writing ? 'health.write' : 'health.read',
    );
    if (!meshHandlingTypes.contains(type) ||
        !meshHandle(input['reporterHandle']) ||
        input.keys.any(
          (k) => !{
            'type',
            'reporterHandle',
            'snapshotKey',
            'expectedVersion',
            'clientRequestId',
            'note',
            'confirmationMethod',
            'limit',
            'pageToken',
          }.contains(k),
        )) {
      throw const SupplyException(400, 'MESH_HANDLING_ARGUMENT_INVALID');
    }
    final handle = input['reporterHandle'] as String;
    final original = await reader.source.get(handle);
    if (original == null)
      throw const SupplyException(404, 'MESH_REPORT_NOT_FOUND');
    final projected = await reader.project(original);
    final key = projected['handlingSnapshotKey'];
    if (key is! String) {
      if (!writing && type == 'getMeshReportHandling')
        return {
          'snapshotKey': null,
          'handling': {'status': 'unknown', 'version': 0},
          'scope': 'unverified_snapshot',
          'eligible': false,
          'sourceLifecycleVerified': false,
        };
      throw const SupplyException(409, 'MESH_VERIFIED_ASSISTANCE_REQUIRED');
    }
    if (!writing) {
      if (type == 'getMeshReportActions') {
        final limit = input['limit'] ?? 25, token = input['pageToken'];
        if (limit is! int ||
            limit < 1 ||
            limit > 100 ||
            token != null && (token is! String || token.length > 8192)) {
          throw const SupplyException(400, 'MESH_HANDLING_ARGUMENT_INVALID');
        }
        final page = await store.list(
          'mesh_report_operations',
          limit: limit,
          pageToken: token as String?,
        );
        await auth.authenticate(bearer, permission: 'health.read');
        return {
          'actions': [
            for (final d in page.documents)
              if (d.data['snapshotKey'] == key)
                {
                  'operationId': d.id,
                  'action': d.data['action'],
                  'actorFirebaseUid': d.data['actorFirebaseUid'],
                  'createdAt': supplyTime(d.data['createdAt']),
                  'note': d.data['note'],
                  'confirmationMethod': d.data['confirmationMethod'],
                },
          ],
          'nextPageToken': page.nextPageToken,
          'pagination': 'source_page',
          'snapshotKey': key,
        };
      }
      final h = await store.get('mesh_report_handling', key);
      await auth.authenticate(bearer, permission: 'health.read');
      return {
        'snapshotKey': key,
        'handling': h == null
            ? {'status': 'pending', 'version': 0}
            : {
                ...h.data,
                'startedAt': supplyTime(h.data['startedAt']),
                'completedAt': supplyTime(h.data['completedAt']),
              },
        'scope': 'signed_snapshot_only',
        'sourceLifecycleVerified': false,
        'eligible':
            projected['signatureStatus'] == 'signature_verified' &&
            projected['requiresAssistance'] == true,
      };
    }
    if (!localWritesApproved)
      throw const SupplyException(403, 'MESH_LIFECYCLE_WRITES_NOT_APPROVED');
    if (projected['signatureStatus'] != 'signature_verified' ||
        projected['requiresAssistance'] != true ||
        projected['semanticValid'] != true)
      throw const SupplyException(409, 'MESH_VERIFIED_ASSISTANCE_REQUIRED');
    final op = input['clientRequestId'],
        version = input['expectedVersion'],
        note = input['note'] ?? '';
    final complete = type == 'completeMeshReportProcessing';
    if (op is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(op) ||
        version is! int ||
        version < 0 ||
        note is! String ||
        note.length > 500 ||
        input['snapshotKey'] != key ||
        (complete &&
            (!rescueConfirmationMethods.contains(input['confirmationMethod']) ||
                note.trim().isEmpty)) ||
        (!complete && input.containsKey('confirmationMethod'))) {
      throw const SupplyException(400, 'MESH_HANDLING_ARGUMENT_INVALID');
    }
    final fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              for (final k in input.keys.toList()..sort()) k: input[k],
            }),
          ),
        )
        .toString();
    return store.transaction((tx) async {
      final current = await tx.get('mesh_reports', handle);
      final previous = await tx.get('mesh_report_handling', key);
      final receipt = await tx.get('mesh_report_operations', op);
      final actor = await auth.authenticate(bearer, permission: 'health.write');
      if (actor.uid != admin.uid)
        throw const SupplyException(401, 'ADMIN_IDENTITY_CHANGED');
      if (receipt != null) {
        if (receipt.data['fingerprint'] != fingerprint ||
            receipt.data['actorFirebaseUid'] != actor.uid)
          throw const SupplyException(409, 'MESH_IDEMPOTENCY_CONFLICT');
        return {
          ...Map<String, Object?>.from(receipt.data['result'] as Map),
          'replayed': true,
        };
      }
      if (current == null || evidence(current) != evidence(original))
        throw const SupplyException(409, 'MESH_SNAPSHOT_CHANGED');
      final from = previous?.data['status'] ?? 'pending';
      if ((previous?.data['version'] ?? 0) != version ||
          (complete ? from != 'processing' : from != 'pending'))
        throw const SupplyException(409, 'MESH_HANDLING_CONFLICT');
      final result = <String, Object?>{
        'snapshotKey': key,
        'reporterHandle': handle,
        'status': complete ? 'completed' : 'processing',
        'version': version + 1,
      };
      final data = <String, Object?>{
        ...result,
        'scope': 'signed_snapshot_only',
        'sourceSnapshot': {
          'reporterHandle': handle,
          'healthStatus': projected['status'],
          'reportedSos': projected['sos'],
          'reportTime': projected['reportTime'],
          'latitude': projected['latitude'],
          'longitude': projected['longitude'],
          'senderPeerId': projected['senderPeerId'],
          'evidenceHash': evidence(original),
        },
        'actorFirebaseUid': actor.uid,
        'note': note,
        if (complete) 'confirmationMethod': input['confirmationMethod'],
      };
      if (previous == null)
        tx.create(
          'mesh_report_handling',
          key,
          data,
          serverTimes: {'startedAt'},
        );
      else
        tx.update(
          'mesh_report_handling',
          previous,
          data,
          serverTimes: {'completedAt'},
        );
      tx.create(
        'mesh_report_operations',
        op,
        {
          'snapshotKey': key,
          'reporterHandle': handle,
          'action': type,
          'actorFirebaseUid': actor.uid,
          'fingerprint': fingerprint,
          'result': result,
          'note': note,
          if (complete) 'confirmationMethod': input['confirmationMethod'],
        },
        serverTimes: {'createdAt'},
      );
      return {...result, 'replayed': false};
    });
  }
}
