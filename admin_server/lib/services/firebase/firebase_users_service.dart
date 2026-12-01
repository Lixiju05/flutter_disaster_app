import 'community_overview.dart';
import '../notifications/notification_store.dart' show decodeFirestoreFields;
import '../sos/sos_page_token.dart';
import '../sos/sos_event.dart';
import 'package:admin_server/core/models/firebase_user.dart';
import 'firebase_config.dart';
import 'firebase_admin_auth.dart';
import 'firebase_connection.dart';
import 'firestore_readonly_reader.dart';

class FirebaseUsersException implements Exception {
  final int statusCode;
  final String code;
  final String message;
  const FirebaseUsersException(this.statusCode, this.code, this.message);
  @override
  String toString() => code; // Never include input or upstream details.
}

class FirebaseUsersPolicy {
  final Set<int> adminIds;
  FirebaseUsersPolicy(Set<int> adminIds)
    : adminIds = Set.unmodifiable(adminIds);
  void authorize(Object adminId) {
    if (adminId is FirebaseAdminPrincipal) {
      adminId.require('users.read');
      return;
    }
    if (!adminIds.contains(adminId)) {
      throw const FirebaseUsersException(
        403,
        'FIREBASE_USERS_FORBIDDEN',
        'Administrator has no approved project user-read permission',
      );
    }
  }
}

class FirebaseUsersService {
  final _searchTokens = SosPageToken();
  static const fields = ['name', 'area', 'registeredAt'];
  final FirebaseConfig config;
  final FirebaseUsersPolicy policy;
  final FirestoreReadonlyReader reader;
  FirebaseUsersService(this.config, this.policy, this.reader) {
    if (!config.enabled || !config.readOnly || config.notificationsEnabled) {
      throw const FirebaseUsersException(
        503,
        'FIREBASE_USERS_CONFIGURATION',
        'User queries require enabled, read-only Firebase and disabled notifications',
      );
    }
  }
  static const contactFields = ['email', 'phone'];
  static const businessFields = [
    'email',
    'phone',
    'emergencyContactName',
    'emergencyContactPhone',
    'emergencyContactRelation',
    'bloodType',
    'medicalInfo',
  ];
  bool full(Object actor) =>
      actor is FirebaseAdminPrincipal && actor.fullBusinessAccess;
  String? businessText(Object? value) {
    if (value == null || value is Map && value.containsKey('nullValue'))
      return null;
    if (value is! Map || value['stringValue'] is! String)
      throw const FirebaseConnectionException('INVALID_CONTACT_FIELD', 'users');
    return value['stringValue'] as String;
  }

  Map<String, Object?> projection(
    Map raw,
    Object actor, {
    bool detail = false,
  }) => {
    ..._user(raw).toJson(),
    if (full(actor)) ...{
      for (final field in (detail ? businessFields : contactFields))
        field: businessText(raw['fields'] is Map ? raw['fields'][field] : null),
      'contactSource': 'users',
    },
  };
  String get _database =>
      'projects/${config.projectId}/databases/${config.databaseId}';

  void _keys(Map<String, dynamic> input, Set<String> allowed) {
    if (input.keys.any((key) => !allowed.contains(key))) {
      throw const FirebaseUsersException(
        400,
        'INVALID_ARGUMENT',
        'Unsupported query field; project, database and collection are server-controlled',
      );
    }
  }

  FirebaseUser _user(Object? raw, {String? expectedUid}) {
    final prefix = '$_database/documents/users/';
    if (raw is! Map ||
        raw['name'] is! String ||
        !(raw['name'] as String).startsWith(prefix)) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users',
        200,
      );
    }
    final uid = (raw['name'] as String).substring(prefix.length);
    if (!FirebaseUser.validUid(uid) ||
        (expectedUid != null && uid != expectedUid)) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users',
        200,
      );
    }
    final values = raw['fields'] ?? <String, Object?>{};
    if (values is! Map) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users',
        200,
      );
    }
    return FirebaseUser.fromFields(uid, values);
  }

  Future<Map<String, Object?>> list(
    Object adminId,
    Map<String, dynamic> input,
  ) async {
    policy.authorize(adminId);
    _keys(input, {'type', 'limit', 'pageToken'});
    final limit = input.containsKey('limit') ? input['limit'] : 25;
    final token = input['pageToken'];
    if (limit is! int ||
        limit < 1 ||
        limit > 100 ||
        (input.containsKey('pageToken') &&
            (token is! String ||
                token.isEmpty ||
                token.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(token)))) {
      throw const FirebaseUsersException(
        400,
        'INVALID_ARGUMENT',
        'Invalid limit or page token',
      );
    }
    final query = <String, Object>{
      'pageSize': '$limit',
      // Emulator listDocuments returns UNKNOWN/500 on page 2 with explicit
      // __name__ ordering. Its default is the same document-name ASC order.
      // Keep the explicit production query unchanged.
      if (reader.emulator == null) 'orderBy': '__name__ asc',
      'mask.fieldPaths': [...fields, if (full(adminId)) ...contactFields],
    };
    if (token != null) query['pageToken'] = token;
    final Map<String, dynamic> data;
    try {
      data = (await reader.get(
        '$_database/documents/users',
        'users_list',
        query: query,
      ))!;
    } on FirebaseConnectionException catch (error) {
      if (error.httpStatus == 400 && token != null) {
        throw const FirebaseUsersException(
          400,
          'INVALID_PAGE_TOKEN',
          'Page token is invalid or expired',
        );
      }
      rethrow;
    }
    final documents = data['documents'] ?? <Object>[];
    final next = data['nextPageToken'];
    if (documents is! List ||
        documents.length > limit ||
        (next != null &&
            (next is! String ||
                next.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(next)))) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users_list',
        200,
      );
    }
    final users = documents.map(_user).toList();
    if (users.map((user) => user.uid).toSet().length != users.length) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users_list',
        200,
      );
    }
    return {
      'users': [
        for (final raw in documents) projection(Map.from(raw as Map), adminId),
      ],
      'nextPageToken': next is String && next.isNotEmpty ? next : null,
    };
  }

  Future<Map<String, Object?>> get(
    Object adminId,
    Map<String, dynamic> input,
  ) async {
    policy.authorize(adminId);
    _keys(input, {'type', 'uid', 'includeCases'});
    if (input.containsKey('includeCases') &&
        (input['includeCases'] is! bool || !full(adminId)))
      throw const FirebaseUsersException(
        403,
        'FIREBASE_USERS_FORBIDDEN',
        'Administrator required',
      );
    final uid = input['uid'];
    if (!FirebaseUser.validUid(uid)) {
      throw const FirebaseUsersException(
        400,
        'INVALID_UID',
        'A valid Firebase document UID is required',
      );
    }
    final contacts =
        adminId is FirebaseAdminPrincipal &&
        adminId.permissions.contains('users.contact.read');
    final document = await reader.get(
      '$_database/documents/users/$uid',
      'user_detail',
      query: {
        'mask.fieldPaths': [
          ...fields,
          if (contacts) ...['email', 'phone'],
          if (full(adminId)) ...businessFields,
        ],
      },
      missingAllowed: true,
    );
    if (document == null) {
      // A missing database must not masquerade as a missing user. Metadata is
      // read only on a 404, with the same ADC and a GET, never a transaction.
      final database = await reader.get(_database, 'database_metadata');
      if (database?['name'] != _database) {
        throw const FirebaseConnectionException(
          'DATABASE_TARGET_MISMATCH',
          'database_metadata',
          200,
        );
      }
      throw const FirebaseUsersException(
        404,
        'FIREBASE_USER_NOT_FOUND',
        'Firebase user document not found',
      );
    }
    final result = _user(document, expectedUid: uid as String).toJson();
    if (contacts) {
      final values = document['fields'] as Map;
      for (final field in ['email', 'phone']) {
        final value = values[field];
        result[field] = value is Map && value['stringValue'] is String
            ? value['stringValue']
            : null;
      }
    }
    if (full(adminId)) {
      result.addAll(projection(document, adminId, detail: true));
      final health = await reader.get(
        '$_database/documents/health_report_sensitive/$uid',
        'user_rescue_health',
        query: {
          'mask.fieldPaths': [
            'reporterId',
            ...businessFields.where((f) => f != 'email'),
          ],
        },
        missingAllowed: true,
      );
      if (health != null &&
          health['name'] != '$_database/documents/health_report_sensitive/$uid')
        throw const FirebaseConnectionException(
          'INVALID_FIRESTORE_RESPONSE',
          'user_rescue_health',
        );
      result['rescueHealth'] = health == null
          ? null
          : {
              for (final field in businessFields.where((f) => f != 'email'))
                field: health['fields'] is Map && health['fields'][field] is Map
                    ? health['fields'][field]['stringValue'] as String?
                    : null,
            };
      result['rescueHealthSource'] = 'health_report_sensitive';
      if (input['includeCases'] == true) {
        final sos = await reader.residentCases(_database, uid, supply: false);
        final rows = sos['results'];
        if (rows is! List || rows.isEmpty)
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'resident_cases',
          );
        final time = (rows.first as Map)['readTime'];
        if (time is! String || DateTime.tryParse(time) == null)
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'resident_cases',
          );
        final requestRows = await reader.residentCases(
          _database,
          uid,
          supply: true,
          readTime: time,
        );
        final overview = CommunityOverview(reader, _database);
        final events = overview.documents(sos, 'sos_events');
        final requests = overview.documents(requestRows, 'supply_requests');
        if (events.any((e) => e['reporterUid'] != uid) ||
            requests.any((r) => r['userId'] != uid))
          throw const FirebaseConnectionException(
            'RESIDENT_IDENTITY_MISMATCH',
            'resident_cases',
          );
        final handling = await overview.joined(
          'supply_request_handling',
          requests.take(25).toList(),
          time,
        );
        final healthName = '$_database/documents/health_reports/$uid';
        final healthSnapshot = await reader.overviewRead(
          _database,
          'batchGet',
          {
            'readTime': time,
            'documents': [healthName],
            'mask': {
              'fieldPaths': ['status', 'sos', 'reportTime'],
            },
          },
        );
        final healthRows = healthSnapshot['results'] as List;
        if (healthRows.length != 1)
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'resident_latest_health',
          );
        final entry = healthRows.single as Map;
        if (entry['found'] is Map && entry['found']['name'] != healthName ||
            entry['found'] == null && entry['missing'] != healthName)
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'resident_latest_health',
          );
        final h = entry['found'] is Map
            ? decodeFirestoreFields(entry['found']['fields'] as Map? ?? {})
            : null;
        result['residentSummary'] = {
          'uid': uid,
          'readTime': time,
          'source': 'firestore',
          'identityJoin': 'exact_document_uid',
          'health': h == null
              ? null
              : {
                  'status': h['status'],
                  'sos': h['sos'],
                  'reportTime': h['reportTime'] is DateTime
                      ? (h['reportTime'] as DateTime).toUtc().toIso8601String()
                      : h['reportTime'],
                },
          'sosEvents': [
            for (final e in events.take(25))
              {
                'sosEventId': e['documentId'],
                'residentState': (e['resident'] as Map?)?['state'],
                'handlingStatus': (e['handling'] as Map?)?['status'],
              },
          ],
          'supplyRequests': [
            for (final r in requests.take(25))
              {
                'requestId': r['documentId'],
                'itemName': r['itemName'],
                'quantity': r['quantity'],
                'unit': r['unit'],
                'residentStatus': r['status'],
                'handlingStatus':
                    handling[r['documentId']]?['status'] ?? 'pending',
              },
          ],
          'sosHasMore': events.length > 25,
          'supplyHasMore': requests.length > 25,
        };
      }
    }
    return result;
  }

  /// Index-backed, case-sensitive exact search across the users collection.
  Future<Map<String, Object?>> search(
    Object adminId,
    Map<String, dynamic> input,
  ) async {
    policy.authorize(adminId);
    _keys(input, {'type', 'keyword', 'searchField', 'limit', 'pageToken'});
    final keyword = input['keyword'],
        field = input['searchField'] ?? 'name',
        limit = input['limit'] ?? 25;
    if (keyword is! String ||
        keyword.trim().isEmpty ||
        keyword.length > 100 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(keyword) ||
        !{'name', 'area'}.contains(field) ||
        limit is! int ||
        limit < 1 ||
        limit > 100) {
      throw const FirebaseUsersException(
        400,
        'INVALID_ARGUMENT',
        'Use an exact name or area and a limit of 1-100',
      );
    }
    final binding = <String, Object?>{
      'project': config.projectId,
      'database': config.databaseId,
      'collection': 'users',
      'field': field,
      'keyword': keyword.trim(),
      'limit': limit,
    };
    Map<String, dynamic>? cursor;
    if (input.containsKey('pageToken')) {
      if (input['pageToken'] is! String) {
        throw const FirebaseUsersException(
          400,
          'INVALID_PAGE_TOKEN',
          'Invalid search cursor',
        );
      }
      try {
        cursor = _searchTokens.decode(input['pageToken'] as String, binding);
      } on SosException {
        throw const FirebaseUsersException(
          400,
          'INVALID_PAGE_TOKEN',
          'Invalid or expired search cursor',
        );
      }
    }
    final rows = (await reader.queryUsers(
      _database,
      field: field as String,
      value: keyword.trim(),
      limit: limit + 1,
      selectedFields: full(adminId) ? [...fields, ...contactFields] : fields,
      lastId: cursor?['lastId'] as String?,
      readTime: cursor?['readTime'] as String?,
    ))['results'];
    if (rows is! List || rows.isEmpty) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users_search',
      );
    }
    final documents = <FirebaseUser>[];
    final projectedByUid = <String, Map<String, Object?>>{};
    String? readTime;
    for (final row in rows) {
      if (row is! Map ||
          row.containsKey('error') ||
          row['readTime'] is! String ||
          DateTime.tryParse(row['readTime'] as String) == null) {
        throw const FirebaseConnectionException(
          'INVALID_FIRESTORE_RESPONSE',
          'users_search',
        );
      }
      readTime = row['readTime'] as String;
      if (row.containsKey('document')) {
        final user = _user(row['document']);
        projectedByUid[user.uid] = projection(
          Map.from(row['document'] as Map),
          adminId,
        );
        final projected = user.toJson();
        if (projected[field] != keyword.trim()) {
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'users_search',
          );
        }
        if (documents.any((previous) => previous.uid == user.uid)) {
          throw const FirebaseConnectionException(
            'INVALID_FIRESTORE_RESPONSE',
            'users_search',
          );
        }
        documents.add(user);
      }
    }
    if (documents.length > limit + 1) {
      throw const FirebaseConnectionException(
        'INVALID_FIRESTORE_RESPONSE',
        'users_search',
      );
    }
    final visible = documents.take(limit).toList();
    return {
      'users': visible.map((u) => projectedByUid[u.uid]!).toList(),
      'nextPageToken': documents.length > limit
          ? _searchTokens.encode({
              ...binding,
              'lastId': visible.last.uid,
              'lastTime': <String, Object?>{},
              'readTime': cursor?['readTime'] ?? readTime,
            })
          : null,
      'searchScope': 'collection',
      'searchMode': 'exact',
      'searchField': field,
      'caseSensitive': true,
      'readTime': cursor?['readTime'] ?? readTime,
    };
  }

  void close() => reader.client.close();
}
