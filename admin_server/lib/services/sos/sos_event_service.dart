import '../admin_session_store.dart';
import 'sos_event.dart';
import 'sos_event_store.dart';
import 'sos_read_dto.dart';
import 'rescue_confirmation.dart';
import '../firebase/firebase_admin_auth.dart';

class SosAdminGuard {
  final AdminSessionStore sessions;
  final Future<bool> Function(int) adminExists;
  final Set<int> allowedAdminIds;
  final FirebaseAdminAuth? firebase;
  SosAdminGuard(this.sessions, this.adminExists, Set<int> allowed)
    : allowedAdminIds = Set.unmodifiable(allowed),
      firebase = null;
  SosAdminGuard.firebase(this.firebase)
    : sessions = AdminSessionStore(),
      adminExists = ((_) async => false),
      allowedAdminIds = <int>{};

  Future<Object> authenticate(
    String? authorization, {
    String permission = 'sos.read',
  }) async {
    if (firebase != null) {
      return 'firebase:${(await firebase!.authenticate(authorization, permission: permission)).uid}';
    }
    final session = sessions.authenticate(authorization);
    if (session == null) {
      throw const SosException(401, 'ADMIN_SESSION_REQUIRED');
    }
    if (!await adminExists(session.adminId)) {
      throw const SosException(403, 'ADMIN_DISABLED');
    }
    if (!allowedAdminIds.contains(session.adminId)) {
      throw const SosException(403, 'SOS_ADMIN_FORBIDDEN');
    }
    return session.adminId;
  }
}

class SosEventService {
  final SosEventStore store;
  final SosAdminGuard guard;
  final bool writesEnabled;
  final bool readsEnabled;
  SosEventService(
    this.store,
    this.guard, {
    this.writesEnabled = false,
    this.readsEnabled = false,
  });

  Future<Map<String, Object?>> read(
    String? authorization,
    Map<String, dynamic> input,
  ) async {
    final admin = await guard.authenticate(authorization);
    if (!readsEnabled) throw const SosException(503, 'SOS_READS_DISABLED');
    final type = input['type'];
    final detail = type == 'getSosEventById';
    final actions = type == 'getSosEventActions';
    if (!detail && !actions && type != 'getSosEvents') {
      throw const SosException(400, 'SOS_INVALID_OPERATION');
    }
    final allowed = detail
        ? {'type', 'sosEventId'}
        : actions
        ? {'type', 'sosEventId', 'limit', 'pageToken'}
        : {'type', 'limit', 'pageToken', 'handlingStatus', 'residentState'};
    if (input.keys.any((k) => !allowed.contains(k))) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final id = input['sosEventId'];
    if ((detail || actions) && !validSosId(id)) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final limit = input.containsKey('limit') ? input['limit'] : 25;
    final token = input['pageToken'];
    final handling = input['handlingStatus'], state = input['residentState'];
    if (!detail &&
        (limit is! int ||
            limit < 1 ||
            limit > 100 ||
            (input.containsKey('pageToken') &&
                (token is! String ||
                    token.isEmpty ||
                    token.length > 8192 ||
                    RegExp(r'[\x00-\x1f\x7f]').hasMatch(token))) ||
            (input.containsKey('handlingStatus') &&
                !const [
                  'pending',
                  'processing',
                  'completed',
                ].contains(handling)) ||
            (input.containsKey('residentState') &&
                !const ['active', 'withdrawn'].contains(state)))) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    Map<String, Object?> result;
    if (detail || actions) {
      final document = await store.getEvent(id as String);
      if (document == null) throw const SosException(404, 'SOS_NOT_FOUND');
      final event = sosEventJson(
        id,
        document.data,
      ); // Verify parent contract/access scope.
      if (detail) {
        result = {'event': event};
      } else {
        final page = await store.listActions(
          id,
          limit: limit as int,
          pageToken: token as String?,
        );
        result = {
          'sosEventId': id,
          'actions': [
            for (final r in page.records)
              sosActionJson(id, r.id, r.document.data),
          ],
          'nextPageToken': page.nextPageToken,
          'readTime': page.readTime,
        };
      }
    } else {
      final page = await store.listEvents(
        limit: limit as int,
        handlingStatus: handling as String?,
        residentState: state as String?,
        pageToken: token as String?,
      );
      result = {
        'events': [
          for (final r in page.records) sosEventJson(r.id, r.document.data),
        ],
        'nextPageToken': page.nextPageToken,
        'readTime': page.readTime,
      };
    }
    if (await guard.authenticate(authorization) != admin) {
      throw const SosException(401, 'ADMIN_SESSION_CHANGED');
    }
    return result;
  }

  Future<Map<String, Object?>> transition(
    String? authorization,
    Map<String, dynamic> input,
  ) async {
    final adminId = await guard.authenticate(
      authorization,
      permission: 'sos.write',
    );
    if (!writesEnabled) throw const SosException(503, 'SOS_WRITES_DISABLED');
    if (input.keys.any(
      (k) => !const {
        'type',
        'sosEventId',
        'expectedVersion',
        'clientRequestId',
        'note',
        'confirmationMethod',
      }.contains(k),
    )) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final type = input['type'];
    final target = switch (type) {
      'startSosEventProcessing' => 'processing',
      'completeSosEventProcessing' => 'completed',
      _ => throw const SosException(400, 'SOS_INVALID_OPERATION'),
    };
    final id = input['sosEventId'];
    final requestId = input['clientRequestId'];
    final expected = input['expectedVersion'];
    final note = input['note'] ?? '';
    final confirmation = input['confirmationMethod'];
    if (note is! String ||
        note.length > 500 ||
        confirmation != null &&
            (!rescueConfirmationMethods.contains(confirmation) ||
                target != 'completed' ||
                note.trim().isEmpty))
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    if (!validSosId(id) ||
        !validSosId(requestId) ||
        expected is! int ||
        expected < 0) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    Future<Map<String, Object?>> replay(Map<String, Object?> old) async {
      if (old['sosEventId'] != id ||
          old['operationId'] != requestId ||
          (adminId is int
              ? old['actorAdminId'] != adminId
              : old['actorSource'] != 'firebase' ||
                    old['actorFirebaseUid'] !=
                        (adminId as String).substring(9)) ||
          (old['note'] ?? '') != note ||
          old['confirmationMethod'] != confirmation ||
          old['action'] != type ||
          old['fromVersion'] != expected ||
          old['toVersion'] != expected + 1 ||
          old['toStatus'] != target) {
        throw const SosException(409, 'SOS_IDEMPOTENCY_CONFLICT');
      }
      if (await guard.authenticate(authorization, permission: 'sos.write') !=
          adminId) {
        throw const SosException(401, 'ADMIN_SESSION_CHANGED');
      }
      return _result(id, requestId, target, expected + 1, true);
    }

    try {
      return await store.transaction((tx) async {
        // Rechecked on every transaction retry, before any reads/writes.
        if (await guard.authenticate(authorization, permission: 'sos.write') !=
            adminId) {
          throw const SosException(401, 'ADMIN_SESSION_CHANGED');
        }
        final action = await tx.getAction(id as String, requestId as String);
        final document = await tx.getEvent(id);
        if (document == null) throw const SosException(404, 'SOS_NOT_FOUND');
        final event = SosEvent.fromData(id, document.data);
        if (action != null) return replay(action.data);
        if (event.version != expected) {
          throw const SosException(409, 'SOS_VERSION_CONFLICT');
        }
        final requiredStatus = target == 'processing'
            ? 'pending'
            : 'processing';
        if (event.status != requiredStatus) {
          throw const SosException(409, 'SOS_STATE_CONFLICT');
        }
        // STEP95: withdrawal blocks every NEW handling transition. Historical
        // idempotent receipts above remain readable; no implicit case closure.
        if (event.residentState != 'active') {
          throw const SosException(409, 'SOS_WITHDRAWN');
        }
        await guard.authenticate(authorization, permission: 'sos.write');
        tx.updateHandling(
          id,
          document,
          {
            'status': target,
            'version': expected + 1,
            if (note.isNotEmpty) 'note': note,
            if (confirmation != null) 'confirmationMethod': confirmation,
          },
          {target == 'processing' ? 'startedAt' : 'completedAt', 'updatedAt'},
        );
        tx.createAction(id, requestId, {
          'schemaVersion': 1,
          if (note.isNotEmpty) 'note': note,
          if (confirmation != null) 'confirmationMethod': confirmation,
          'sosEventId': id,
          'operationId': requestId,
          'actorAdminId': adminId is int ? adminId : null,
          if (adminId is String) ...{
            'actorSource': 'firebase',
            'actorFirebaseUid': adminId.substring(9),
          },
          'action': type,
          'fromStatus': event.status,
          'toStatus': target,
          'fromVersion': expected,
          'toVersion': expected + 1,
        });
        return _result(id, requestId, target, expected + 1, false);
      });
    } on SosException catch (e) {
      if (e.code != 'SOS_RETRY_REQUIRED' || store is! SosActionReceiptReader)
        rethrow;
      // Bounded contention can exhaust retries after an identical request has
      // already committed. Resolve only its immutable, matching audit receipt.
      // No new write and no retry of an unconfirmed commit is performed here.
      if (await guard.authenticate(authorization, permission: 'sos.write') !=
          adminId) {
        throw const SosException(401, 'ADMIN_SESSION_CHANGED');
      }
      final receipt = await (store as SosActionReceiptReader).getActionReceipt(
        id as String,
        requestId as String,
      );
      if (receipt == null) rethrow;
      final current = await store.getEvent(id);
      if (current == null) throw const SosException(404, 'SOS_NOT_FOUND');
      SosEvent.fromData(id, current.data);
      return replay(receipt.data);
    }
  }

  Map<String, Object?> _result(
    String id,
    String operation,
    String status,
    int version,
    bool replayed,
  ) => {
    'sosEventId': id,
    'operationId': operation,
    'handlingStatus': status,
    'version': version,
    'replayed': replayed,
    'semantics': 'operation_result',
  };
  void close() => store.close();
}
