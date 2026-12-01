import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../supply_firestore/supply_store.dart';
import '../supply_firestore/supply_service.dart' show supplyTime;
import 'firebase_admin_auth.dart';
import '../sos/rescue_confirmation.dart';

const healthHandlingTypes = {
  'getHealthReportHandling',
  'getHealthReportActions',
  'startHealthReportProcessing',
  'completeHealthReportProcessing',
  'getRescueUsers',
};

/// Administrative assistance is separate from the reporter's health and helper task.
/// Uses the existing transaction transport; never mutates a resident document.
class HealthHandlingService {
  final SupplyStore store;
  final FirebaseAdminAuth auth;
  final bool writesEnabled;
  HealthHandlingService(this.store, this.auth, {this.writesEnabled = false});
  static String revision(SupplyDocument doc) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            doc.id,
            doc.data['id'],
            supplyTime(doc.data['reportTime']),
            doc.data['status'],
            doc.data['sos'],
          ]),
        ),
      )
      .toString();
  static String key(String uid, String rev) =>
      sha256.convert(utf8.encode('$uid/$rev')).toString();
  // Stable only for an exact source report UUID, never for UID alone.
  static String eventKey(SupplyDocument d) =>
      key(d.id, 'event:${d.data['id']}');
  Future<SupplyDocument?> handling(
    SupplyDocument d, [
    SupplyTransaction? tx,
  ]) async {
    Future<SupplyDocument?> get(String id) => tx == null
        ? store.get('health_report_handling', id)
        : tx.get('health_report_handling', id);
    final current = await get(eventKey(d));
    final h = current ?? await get(key(d.id, revision(d)));
    if (h != null &&
        (h.data['uid'] != d.id || h.data['reportId'] != d.data['id']))
      throw const SupplyException(409, 'HEALTH_IDENTITY_MISMATCH');
    return h;
  }

  Future<SupplyDocument> report(String uid, [SupplyTransaction? tx]) async {
    final d = await (tx == null
        ? store.get('health_reports', uid)
        : tx.get('health_reports', uid));
    if (d == null) throw const SupplyException(404, 'HEALTH_REPORT_NOT_FOUND');
    if (d.data['reporterId'] != uid)
      throw const SupplyException(409, 'HEALTH_IDENTITY_MISMATCH');
    return d;
  }

  Future<Map<String, Object?>?> link(
    SupplyDocument d, [
    SupplyTransaction? tx,
  ]) async {
    final id = d.data['id'];
    if (!supplyId(id)) return null;
    final event = await (tx == null
        ? store.get('sos_events', id as String)
        : tx.get('sos_events', id as String));
    return linkedState(d, event);
  }

  static Map<String, Object?>? linkedState(
    SupplyDocument d,
    SupplyDocument? event,
  ) {
    final id = d.data['id'];
    if (event == null ||
        event.data['reporterUid'] != d.id ||
        event.data['sosEventId'] != id)
      return null;
    final handling = event.data['handling'], resident = event.data['resident'];
    if (event.data['schemaVersion'] != 1 ||
        handling is! Map ||
        resident is! Map ||
        !{'pending', 'processing', 'completed'}.contains(handling['status']) ||
        handling['version'] is! int ||
        !{'active', 'withdrawn'}.contains(resident['state']))
      throw const SupplyException(409, 'HEALTH_LINK_SCHEMA_INVALID');
    return {
      'sosEventId': id,
      'handling': {
        'status': handling['status'],
        'version': handling['version'],
        'startedAt': supplyTime(handling['startedAt']),
        'completedAt': supplyTime(handling['completedAt']),
        'startedByAdminUid': handling['startedByAdminUid'],
        'completedByAdminUid': handling['completedByAdminUid'],
        'note': handling['note'],
        'confirmationMethod': handling['confirmationMethod'],
      },
      'resident': {
        'state': resident['state'],
        'reportedAt': supplyTime(resident['reportedAt']),
      },
    };
  }

  Map<String, Object?> state(SupplyDocument d, SupplyDocument? h) => {
    'uid': d.id,
    'reportId': d.data['id'],
    'reportRevision': revision(d),
    'status': h?.data['status'] ?? 'pending',
    'version': h?.data['version'] ?? 0,
    'startedAt': supplyTime(h?.data['startedAt']),
    'completedAt': supplyTime(h?.data['completedAt']),
    'actorFirebaseUid': h?.data['actorFirebaseUid'],
    'note': h?.data['note'],
    'confirmationMethod': h?.data['confirmationMethod'],
  };
  Map<String, Object?> effective(
    SupplyDocument d,
    SupplyDocument? h,
    Map<String, Object?>? linked,
  ) {
    final independent =
        h != null &&
        {'processing', 'completed'}.contains(h.data['status']) &&
        (linked == null || (linked['resident'] as Map)['state'] == 'withdrawn');
    final source = independent
        ? 'health'
        : linked != null
        ? 'sos'
        : 'health';
    final status = independent
        ? h.data['status']
        : linked != null
        ? ((linked['resident'] as Map)['state'] == 'withdrawn'
              ? 'withdrawn'
              : (linked['handling'] as Map)['status'])
        : d.data['status'] == '安全' && d.data['sos'] != true
        ? 'not_required'
        : ({'輕傷', '重傷'}.contains(d.data['status']) || d.data['sos'] == true)
        ? 'pending'
        : 'unknown';
    final changedCompletion =
        h?.data['status'] == 'completed' &&
        h?.data['reportRevision'] != revision(d) &&
        d.data['sos'] == true &&
        source == 'health';
    return {
      'effectiveStatus': changedCompletion ? 'unknown' : status,
      'effectiveSource': source,
      'sourceChangedSinceHandling':
          h != null && h.data['reportRevision'] != revision(d),
      'lifecycleReviewRequired': changedCompletion,
      'lifecycleScope': 'health_report_uuid_not_sos_event',
    };
  }

  Future<Map<String, Object?>> execute(
    String? bearer,
    Map<String, dynamic> input,
  ) async {
    final type = input['type'];
    final writing =
        type == 'startHealthReportProcessing' ||
        type == 'completeHealthReportProcessing';
    final admin = await auth.authenticate(
      bearer,
      permission: writing ? 'health.write' : 'health.read',
    );
    if (!healthHandlingTypes.contains(type))
      throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
    final allowed = {
      'type',
      'uid',
      'limit',
      'pageToken',
      if (writing) ...[
        'reportRevision',
        'expectedVersion',
        'clientRequestId',
        'note',
        'confirmationMethod',
        'requireActiveSos',
      ],
    };
    if (input.keys.any((k) => !allowed.contains(k)))
      throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
    if (type == 'getRescueUsers') {
      final limit = input['limit'] ?? 25;
      final token = input['pageToken'];
      if (limit is! int ||
          limit < 1 ||
          limit > 100 ||
          token != null && (token is! String || token.length > 8192))
        throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
      var source = 0;
      String? upstream;
      if (token != null) {
        try {
          final c =
              jsonDecode(
                    utf8.decode(
                      base64Url.decode(base64Url.normalize(token as String)),
                    ),
                  )
                  as Map;
          source = c['source'] as int;
          upstream = c['cursor'] as String?;
          if (source < 0 || source > 2) throw StateError('cursor');
        } catch (_) {
          throw const SupplyException(400, 'RESCUE_CURSOR_INVALID');
        }
      }
      final collection = [
        'health_reports',
        'sos_events',
        'supply_requests',
      ][source];
      final page = await store.list(
        collection,
        limit: limit,
        pageToken: upstream,
      );
      final data = <Map<String, Object?>>[], seen = <String>{};
      for (final d in page.documents) {
        final uid = source == 0
            ? d.id
            : source == 1
            ? d.data['reporterUid']
            : d.data['userId'];
        if (!supplyId(uid) ||
            !seen.add(uid as String) ||
            (source == 0 && d.data['reporterId'] != uid))
          continue;
        final profile = await store.get('users', uid);
        data.add({
          'uid': uid,
          'name': profile?.data['name'] ?? d.data['name'] ?? d.data['userName'],
          'status': source == 0 ? d.data['status'] : null,
          'sos': source == 0 ? d.data['sos'] : null,
          'reportTime': supplyTime(d.data['reportTime'] ?? d.data['createdAt']),
          'sourceCollection': collection,
          if (source == 1)
            'sosEvent': {
              'sosEventId': d.id,
              'residentState': (d.data['resident'] as Map?)?['state'],
              'effectiveStatus':
                  (d.data['resident'] as Map?)?['state'] == 'withdrawn'
                  ? 'withdrawn'
                  : (d.data['handling'] as Map?)?['status'],
            },
          if (source == 2)
            'supplyRequest': {
              'requestId': d.id,
              'itemName': d.data['itemName'],
              'quantity': d.data['quantity'],
              'unit': d.data['unit'],
              'residentStatus': d.data['status'],
            },
          'mutualAid': source == 0 ? await aid(d) : null,
          if (source == 0) ...effective(d, await handling(d), await link(d)),
        });
      }
      final nextSource = page.nextPageToken != null ? source : source + 1;
      final next = nextSource > 2
          ? null
          : base64Url
                .encode(
                  utf8.encode(
                    jsonEncode({
                      'source': nextSource,
                      'cursor': page.nextPageToken,
                    }),
                  ),
                )
                .replaceAll('=', '');
      await auth.authenticate(bearer, permission: 'health.read');
      return {
        'users': data,
        'nextPageToken': next,
        'scope': 'users_with_reports_or_requests',
        'pagination': 'source_page_deduplicate_uid',
      };
    }
    final uid = input['uid'];
    if (!supplyId(uid)) throw const SupplyException(400, 'INVALID_UID');
    final d = await report(uid as String);
    final rev = revision(d);
    if (!writing) {
      if (type == 'getHealthReportActions') {
        final limit = input['limit'] ?? 25;
        final token = input['pageToken'];
        if (limit is! int ||
            limit < 1 ||
            limit > 100 ||
            token != null && (token is! String || token.length > 8192))
          throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
        final page = await store.list(
          'health_report_operations',
          limit: limit,
          pageToken: token as String?,
        );
        final data = [
          for (final op in page.documents)
            if (op.data['uid'] == uid &&
                (op.data['reportId'] == d.data['id'] ||
                    (op.data['reportId'] == null &&
                        op.data['reportRevision'] == rev)))
              {
                'operationId': op.id,
                'reportId': op.data['reportId'],
                'reportRevision': op.data['reportRevision'],
                'action': op.data['type'],
                'actorFirebaseUid': op.data['actorFirebaseUid'],
                'createdAt': supplyTime(op.data['createdAt']),
                'note': op.data['note'],
                'confirmationMethod': op.data['confirmationMethod'],
              },
        ];
        await auth.authenticate(bearer, permission: 'health.read');
        return {
          'actions': data,
          'nextPageToken': page.nextPageToken,
          'pagination': 'source_page',
        };
      }
      final h = await handling(d);
      final linked = await link(d);
      final mutual = await aid(d);
      await auth.authenticate(bearer, permission: 'health.read');
      return {
        'handling': state(d, h),
        ...effective(d, h, linked),
        'linkedSos': linked,
        'mutualAid': mutual,
        'healthStatus': d.data['status'],
        'sos': d.data['sos'],
      };
    }
    if (input.containsKey('requireActiveSos') &&
        input['requireActiveSos'] is! bool)
      throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
    if (!writesEnabled)
      throw const SupplyException(503, 'HEALTH_WRITES_DISABLED');
    final op = input['clientRequestId'],
        version = input['expectedVersion'],
        note = input['note'] ?? '';
    if (op is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(op) ||
        version is! int ||
        version < 0 ||
        note is! String ||
        note.length > 500 ||
        input['reportRevision'] is! String)
      throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
    final confirmation = input['confirmationMethod'];
    if (confirmation != null &&
        (!rescueConfirmationMethods.contains(confirmation) ||
            type != 'completeHealthReportProcessing' ||
            note.trim().isEmpty))
      throw const SupplyException(400, 'HEALTH_ARGUMENT_INVALID');
    final fp = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              for (final k in input.keys.toList()..sort()) k: input[k],
            }),
          ),
        )
        .toString();
    return store.transaction((tx) async {
      final current = await report(uid, tx);
      final old = await tx.get('health_report_operations', op);
      final h = await handling(current, tx);
      final linked = await link(current, tx);
      final actor = await auth.authenticate(bearer, permission: 'health.write');
      if (actor.uid != admin.uid)
        throw const SupplyException(401, 'ADMIN_IDENTITY_CHANGED');
      if (old != null) {
        if (old.data['fingerprint'] != fp ||
            old.data['actorFirebaseUid'] != actor.uid)
          throw const SupplyException(409, 'HEALTH_IDEMPOTENCY_CONFLICT');
        return {
          ...Map<String, Object?>.from(old.data['result'] as Map),
          'replayed': true,
        };
      }
      if (input['requireActiveSos'] == true && current.data['sos'] != true)
        throw const SupplyException(409, 'SOS_REPORT_NOT_ACTIVE');
      if (revision(current) != input['reportRevision'])
        throw const SupplyException(409, 'HEALTH_REPORT_CHANGED');
      if (linked != null &&
          !(h != null && (linked['resident'] as Map)['state'] == 'withdrawn'))
        throw const SupplyException(409, 'HEALTH_USE_LINKED_SOS');
      if (!{'輕傷', '重傷'}.contains(current.data['status']) &&
          current.data['sos'] != true &&
          !(type == 'completeHealthReportProcessing' &&
              h?.data['status'] == 'processing'))
        throw const SupplyException(409, 'HEALTH_ASSISTANCE_NOT_REQUIRED');
      if (!supplyId(current.data['id']) ||
          supplyTime(current.data['reportTime']) == null)
        throw const SupplyException(409, 'HEALTH_REPORT_IDENTITY_REQUIRED');
      final from = h?.data['status'] ?? 'pending';
      final next = type == 'startHealthReportProcessing'
          ? 'processing'
          : 'completed';
      if ((h?.data['version'] ?? 0) != version ||
          (next == 'processing' ? from != 'pending' : from != 'processing'))
        throw const SupplyException(409, 'HEALTH_HANDLING_CONFLICT');
      final data = <String, Object?>{
        'uid': uid,
        'reportId': current.data['id'],
        'reportRevision': input['reportRevision'],
        'status': next,
        'version': version + 1,
        'actorFirebaseUid': actor.uid,
        'note': note,
        if (confirmation != null) 'confirmationMethod': confirmation,
      };
      if (h == null)
        tx.create(
          'health_report_handling',
          eventKey(current),
          data,
          serverTimes: {'startedAt', 'updatedAt'},
        );
      else
        tx.update(
          'health_report_handling',
          h,
          data,
          serverTimes: {'completedAt', 'updatedAt'},
        );
      final result = {
        'uid': uid,
        'reportRevision': input['reportRevision'],
        'status': next,
        'version': version + 1,
      };
      tx.create(
        'health_report_operations',
        op,
        {
          'uid': uid,
          'reportId': current.data['id'],
          'reportRevision': input['reportRevision'],
          'type': type,
          'actorFirebaseUid': actor.uid,
          'fingerprint': fp,
          'result': result,
          'note': note,
          if (confirmation != null) 'confirmationMethod': confirmation,
        },
        serverTimes: {'createdAt'},
      );
      return {...result, 'replayed': false};
    });
  }

  Future<Map<String, Object?>> aid(SupplyDocument d) async {
    final helper = d.data['helperId'];
    final profile = supplyId(helper)
        ? await store.get('users', helper as String)
        : null;
    return {
      'applicable':
          d.data['status'] == '安全' &&
              d.data['sos'] != true &&
              helper == null &&
              (d.data['taskStatus'] == null ||
                  d.data['taskStatus'] == 'waiting')
          ? false
          : {'輕傷', '重傷'}.contains(d.data['status']) ||
                d.data['sos'] == true ||
                helper != null
          ? true
          : null,
      // Keep unexpected legacy identifiers/statuses visible without treating them
      // as a verified UID or inventing an Android task transition.
      'helperId': helper is String || helper is num || helper is bool
          ? helper
          : null,
      'reportedTaskStatus': d.data['taskStatus'] is String
          ? d.data['taskStatus']
          : null,
      // Android taskStatusFromRaw and Rules default legacy missing state to
      // waiting. Mark that derivation; explicit unknown values stay unknown.
      'taskStatusDefaulted': d.data['taskStatus'] == null,
      'taskStatus': d.data['taskStatus'] == null
          ? 'waiting'
          : {'waiting', 'accepted', 'done'}.contains(d.data['taskStatus'])
          ? d.data['taskStatus']
          : null,
      'helperUid': supplyId(helper) ? helper : null,
      'helperIdentifierType': supplyId(helper)
          ? 'firebase_uid'
          : (helper == null ? null : 'unknown'),
      'helperProfileAvailable': supplyId(helper) && profile != null,
      'helperName': profile?.data['name'],
      'source': 'health_reports',
      'timeAvailable': false,
      'linkedBy': 'document_uid',
      'reportId': d.data['id'],
    };
  }
}
