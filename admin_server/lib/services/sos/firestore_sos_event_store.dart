import 'rescue_confirmation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import '../notifications/notification_store.dart'
    show encodeFirestoreFields, decodeFirestoreFields;
import 'sos_event.dart';
import 'sos_event_store.dart';
import 'sos_page_token.dart';

class _Conflict implements Exception {
  final bool aborted;
  _Conflict({this.aborted = false});
}

/// Explicitly injected server-authenticated client; never discovers reader ADC.
/// Production uses HTTPS. Emulator transport is only permitted for demo projects
/// on loopback and is never selected through global Firebase configuration.
class FirestoreSosEventStore
    implements SosEventStore, SosStatisticsStore, SosActionReceiptReader {
  final String projectId;
  final String databaseId;
  final http.Client client;
  final http.Client? readClient;
  final bool allowWrites;
  final SosPageToken _tokens = SosPageToken();
  final Duration timeout;
  final Future<void> Function(Duration) _waitForRetry;
  final Uri? emulator;
  FirestoreSosEventStore(
    this.projectId,
    this.client, {
    this.databaseId = '(default)',
    this.timeout = const Duration(seconds: 10),
    this.emulator,
    this.readClient,
    this.allowWrites = true,
    Future<void> Function(Duration)? waitForRetry,
  }) : _waitForRetry = waitForRetry ?? Future<void>.delayed {
    if (!RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(projectId) ||
        (databaseId != '(default)' &&
            !RegExp(r'^[a-z][a-z0-9-]{2,61}[a-z0-9]$').hasMatch(databaseId))) {
      throw const SosException(503, 'SOS_CONFIGURATION_INVALID');
    }
    if (emulator != null &&
        (!projectId.startsWith('demo-') ||
            emulator!.scheme != 'http' ||
            !const ['127.0.0.1', 'localhost', '::1'].contains(emulator!.host) ||
            emulator!.userInfo.isNotEmpty ||
            emulator!.hasQuery ||
            emulator!.hasFragment ||
            !const ['', '/'].contains(emulator!.path))) {
      throw const SosException(503, 'SOS_EMULATOR_UNSAFE');
    }
  }
  String get database => 'projects/$projectId/databases/$databaseId';
  String name(String path) => '$database/documents/$path';

  Future<Map<String, dynamic>?> _request(
    String method,
    String path, {
    Map<String, Object>? query,
    Map<String, Object?>? body,
    bool missingAllowed = false,
    bool committing = false,
  }) async {
    final transactionBound =
        body?.containsKey('transaction') == true ||
        query?.containsKey('transaction') == true;
    final read =
        !transactionBound &&
        (method == 'GET' ||
            path.endsWith(':runQuery') ||
            path.endsWith(':batchGet') ||
            path.endsWith(':runAggregationQuery'));
    if (!allowWrites && !read) {
      throw const SosException(503, 'SOS_WRITES_DISABLED');
    }
    final abort = Completer<void>();
    try {
      final uri = emulator == null
          ? Uri.https('firestore.googleapis.com', '/v1/$path', query)
          : emulator!.replace(path: '/v1/$path', queryParameters: query);
      final response = await (read ? readClient ?? client : client)
          .send(
            http.AbortableRequest(method, uri, abortTrigger: abort.future)
              ..followRedirects = false
              ..headers['Content-Type'] = 'application/json'
              ..body = body == null ? '' : jsonEncode(body),
          )
          .then(http.Response.fromStream)
          .timeout(timeout);
      if (missingAllowed && response.statusCode == 404) return null;
      Object? raw;
      try {
        raw = jsonDecode(response.body);
      } catch (_) {
        /* Keep upstream bodies private, including malformed errors. */
      }
      Map? envelope = raw is Map ? raw : null;
      if (raw is List) {
        for (final row in raw) {
          if (row is Map && row['error'] is Map) envelope = row;
        }
      }
      final error = envelope?['error'];
      final status = error is Map && error['status'] is String
          ? error['status'] as String
          : null;
      if (response.statusCode == 409 || status == 'ABORTED') {
        throw _Conflict(aborted: status == 'ABORTED');
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw const SosException(503, 'SOS_FIRESTORE_AUTHORIZATION_FAILED');
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          status != null) {
        if (path.endsWith(':runQuery') ||
            path.endsWith(':runAggregationQuery')) {
          if (status == 'FAILED_PRECONDITION') {
            throw const SosException(503, 'SOS_QUERY_INDEX_REQUIRED');
          }
          if (status == 'INVALID_ARGUMENT' &&
              body?.containsKey('readTime') == true) {
            throw const SosException(400, 'SOS_PAGE_TOKEN_EXPIRED');
          }
        }
        throw SosException(
          503,
          committing ? 'SOS_COMMIT_UNCONFIRMED' : 'SOS_STORE_UNAVAILABLE',
        );
      }
      if ((path.endsWith(':runQuery') ||
              path.endsWith(':batchGet') ||
              path.endsWith(':runAggregationQuery')) &&
          raw is List) {
        return {'results': raw};
      }
      if (raw is! Map<String, dynamic>) throw const FormatException();
      return raw;
    } on SosException {
      rethrow;
    } on _Conflict {
      rethrow;
    } catch (_) {
      throw SosException(
        503,
        committing ? 'SOS_COMMIT_UNCONFIRMED' : 'SOS_STORE_UNAVAILABLE',
      );
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SosTransaction tx) action) async {
    if (!allowWrites) throw const SosException(503, 'SOS_WRITES_DISABLED');
    String? retryToken;
    // Bounded conflict retries, not retries of an unconfirmed commit or a
    // business/version rejection. Each attempt reruns authorization and reads.
    const maxAttempts = 5;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      String? token;
      try {
        final start = await _request(
          'POST',
          '$database/documents:beginTransaction',
          body: {
            'options': {
              'readWrite': {'retryTransaction': ?retryToken},
            },
          },
        );
        final value = start?['transaction'];
        if (value is! String || value.isEmpty) {
          throw const SosException(503, 'SOS_STORE_UNAVAILABLE');
        }
        token = value;
        final tx = _RestTransaction(this, token);
        final result = await action(tx);
        if (tx.writes.isEmpty) {
          await _rollback(token);
        } else {
          final ack = await _request(
            'POST',
            '$database/documents:commit',
            body: {'transaction': token, 'writes': tx.writes},
            committing: true,
          );
          final time = ack?['commitTime'];
          if (time is! String ||
              DateTime.tryParse(time) == null ||
              ack?['writeResults'] is! List ||
              (ack!['writeResults'] as List).length != tx.writes.length) {
            throw const SosException(503, 'SOS_COMMIT_UNCONFIRMED');
          }
        }
        return result;
      } on _Conflict catch (conflict) {
        // beginTransaction itself can abort before issuing a new token. Do not
        // discard the last aborted transaction's retry priority in that case.
        retryToken = conflict.aborted ? token ?? retryToken : null;
        if (!conflict.aborted && token != null) await _rollback(token);
        if (attempt == maxAttempts - 1) {
          throw const SosException(409, 'SOS_RETRY_REQUIRED');
        }
        await _waitForRetry(
          Duration(milliseconds: 100 * (1 << attempt) + Random().nextInt(80)),
        );
      } catch (_) {
        if (token != null) await _rollback(token);
        rethrow;
      }
    }
    throw StateError('Unreachable');
  }

  Future<void> _rollback(String token) async {
    try {
      await _request(
        'POST',
        '$database/documents:rollback',
        body: {'transaction': token},
      );
    } catch (_) {
      /* Never disclose upstream data or mask the original error. */
    }
  }

  @override
  void close() {
    if (readClient != null && !identical(readClient, client)) {
      readClient!.close();
    }
    client.close();
  }

  static const eventFields = [
    'schemaVersion',
    'sosEventId',
    'reporterUid',
    'name',
    'createdAt',
    'resident.state',
    'resident.healthStatus',
    'resident.description',
    'resident.reportedAt',
    'resident.withdrawnAt',
    'resident.location.latitude',
    'resident.location.longitude',
    'resident.location.capturedAt',
    'resident.location.accuracyMeters',
    'resident.location.source',
    'handling.status',
    'handling.version',
    'handling.startedAt',
    'handling.completedAt',
    'handling.updatedAt',
    'handling.note',
    'handling.confirmationMethod',
  ];
  static const actionFields = [
    'schemaVersion',
    'sosEventId',
    'operationId',
    'action',
    'actorAdminId',
    'actorSource',
    'actorFirebaseUid',
    'fromStatus',
    'toStatus',
    'fromVersion',
    'toVersion',
    'actedAt',
    'note',
    'confirmationMethod',
  ];

  SosDocument _readDocument(Map raw, String expectedPath) {
    if (raw['name'] != name(expectedPath) || raw['fields'] is! Map) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    try {
      return SosDocument(decodeFirestoreFields(raw['fields'] as Map));
    } catch (_) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
  }

  @override
  Future<Map<String, int>> countEvents(String readTime) async {
    if (DateTime.tryParse(readTime) == null) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    Future<int> count({String? status, bool active = false}) async {
      final filters = <Object>[
        if (status != null)
          {
            'fieldFilter': {
              'field': {'fieldPath': 'handling.status'},
              'op': 'EQUAL',
              'value': {'stringValue': status},
            },
          },
        if (active)
          {
            'fieldFilter': {
              'field': {'fieldPath': 'resident.state'},
              'op': 'EQUAL',
              'value': {'stringValue': 'active'},
            },
          },
      ];
      final response = await _request(
        'POST',
        '$database/documents:runAggregationQuery',
        body: {
          'readTime': readTime,
          'structuredAggregationQuery': {
            'structuredQuery': {
              'from': [
                {'collectionId': 'sos_events'},
              ],
              if (filters.isNotEmpty)
                'where': filters.length == 1
                    ? filters.single
                    : {
                        'compositeFilter': {'op': 'AND', 'filters': filters},
                      },
            },
            'aggregations': [
              {'alias': 'count', 'count': {}},
            ],
          },
        },
      );
      final rows = response?['results'];
      if (rows is! List || rows.length != 1 || rows.single is! Map) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      final row = rows.single as Map;
      final raw = row['result'] is Map
          ? (row['result'] as Map)['aggregateFields']
          : null;
      final value = raw is Map && raw['count'] is Map
          ? (raw['count'] as Map)['integerValue']
          : null;
      final total = value is String ? int.tryParse(value) : null;
      if (total == null ||
          total < 0 ||
          total > 9007199254740991 ||
          DateTime.tryParse('${row['readTime']}') == null) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      return total;
    }

    final values = await Future.wait([
      count(),
      count(status: 'pending'),
      count(status: 'processing'),
      count(status: 'completed'),
      count(status: 'pending', active: true),
      count(status: 'processing', active: true),
    ]);
    if (values[1] + values[2] + values[3] > values[0] ||
        values[4] > values[1] ||
        values[5] > values[2]) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    return {
      'total': values[0],
      'pending': values[1],
      'processing': values[2],
      'completed': values[3],
      'active': values[4] + values[5],
      'activePending': values[4],
      'activeProcessing': values[5],
      'unclassified': values[0] - values[1] - values[2] - values[3],
    };
  }

  @override
  Future<SosDocument?> getEvent(String eventId) async {
    if (!validSosId(eventId)) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final path = 'sos_events/$eventId';
    final raw = await _request(
      'GET',
      name(path),
      query: {'mask.fieldPaths': eventFields},
      missingAllowed: true,
    );
    return raw == null ? null : _readDocument(raw, path);
  }

  @override
  Future<SosDocument?> getActionReceipt(
    String eventId,
    String requestId,
  ) async {
    if (!validSosId(eventId) || !validSosId(requestId)) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final path = 'sos_events/$eventId/actions/$requestId';
    final raw = await _request(
      'GET',
      name(path),
      query: {'mask.fieldPaths': actionFields},
      missingAllowed: true,
    );
    return raw == null ? null : _readDocument(raw, path);
  }

  @override
  Future<SosPage> listEvents({
    required int limit,
    String? handlingStatus,
    String? residentState,
    String? pageToken,
  }) => _page(
    'sos_events',
    limit: limit,
    handlingStatus: handlingStatus,
    residentState: residentState,
    pageToken: pageToken,
  );
  @override
  Future<SosPage> listActions(
    String eventId, {
    required int limit,
    String? pageToken,
  }) {
    if (!validSosId(eventId)) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    return _page(
      'sos_events/$eventId/actions',
      limit: limit,
      pageToken: pageToken,
    );
  }

  Future<SosPage> _page(
    String collection, {
    required int limit,
    String? handlingStatus,
    String? residentState,
    String? pageToken,
  }) async {
    if (limit < 1 ||
        limit > 100 ||
        (handlingStatus != null &&
            !const [
              'pending',
              'processing',
              'completed',
            ].contains(handlingStatus)) ||
        (residentState != null &&
            !const ['active', 'withdrawn'].contains(residentState))) {
      throw const SosException(400, 'SOS_INVALID_ARGUMENT');
    }
    final events = collection == 'sos_events';
    final sortField = events ? 'resident.reportedAt' : 'actedAt';
    final binding = <String, Object?>{
      'project': projectId,
      'database': databaseId,
      'collection': collection,
      'limit': limit,
      'handlingStatus': handlingStatus,
      'residentState': residentState,
    };
    final cursor = pageToken == null
        ? null
        : _tokens.decode(pageToken, binding);
    final filters = <Object>[
      if (handlingStatus != null)
        {
          'fieldFilter': {
            'field': {'fieldPath': 'handling.status'},
            'op': 'EQUAL',
            'value': {'stringValue': handlingStatus},
          },
        },
      if (residentState != null)
        {
          'fieldFilter': {
            'field': {'fieldPath': 'resident.state'},
            'op': 'EQUAL',
            'value': {'stringValue': residentState},
          },
        },
    ];
    final structured = <String, Object?>{
      'from': [
        {'collectionId': events ? 'sos_events' : 'actions'},
      ],
      'select': {
        'fields': [
          for (final f in events ? eventFields : actionFields) {'fieldPath': f},
        ],
      },
      'orderBy': [
        {
          'field': {'fieldPath': sortField},
          'direction': 'DESCENDING',
        },
        {
          'field': {'fieldPath': '__name__'},
          'direction': 'DESCENDING',
        },
      ],
      if (filters.isNotEmpty)
        'where': filters.length == 1
            ? filters.first
            : {
                'compositeFilter': {'op': 'AND', 'filters': filters},
              },
      'limit': limit + 1,
      if (cursor != null)
        'startAt': {
          'before': false,
          'values': [
            cursor['lastTime'],
            {'referenceValue': name('$collection/${cursor['lastId']}')},
          ],
        },
    };
    final parent = events
        ? '$database/documents'
        : '$database/documents/${collection.substring(0, collection.lastIndexOf('/'))}';
    // Pin even the first page to one server snapshot. No transaction or writes.
    String readTime;
    if (cursor != null) {
      readTime = cursor['readTime'] as String;
    } else {
      final probe = await _request(
        'POST',
        '$parent:runQuery',
        body: {
          'structuredQuery': {
            ...structured,
            'limit': 1,
            'select': {
              'fields': [
                {'fieldPath': '__name__'},
              ],
            },
          },
        },
      );
      final rows = probe?['results'];
      if (rows is! List ||
          rows.isEmpty ||
          rows.first is! Map ||
          (rows.first as Map)['readTime'] is! String ||
          DateTime.tryParse((rows.first as Map)['readTime'] as String) ==
              null) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      readTime = (rows.first as Map)['readTime'] as String;
    }
    final result = await _request(
      'POST',
      '$parent:runQuery',
      body: {'structuredQuery': structured, 'readTime': readTime},
    );
    final rows = result?['results'];
    if (rows is! List) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    final records = <SosRecord>[];
    final times = <Map>[];
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map ||
          row['readTime'] is! String ||
          DateTime.tryParse(row['readTime'] as String) !=
              DateTime.tryParse(readTime)) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      if (!row.containsKey('document')) continue;
      final doc = row['document'];
      final prefix = '${name(collection)}/';
      if (doc is! Map ||
          doc['name'] is! String ||
          !(doc['name'] as String).startsWith(prefix)) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      final id = (doc['name'] as String).substring(prefix.length);
      if (!validSosId(id) || !seen.add(id) || records.length >= limit + 1) {
        throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
      }
      Map? fields = doc['fields'] as Map?;
      Object? value;
      final segments = sortField.split('.');
      for (var i = 0; i < segments.length; i++) {
        value = fields?[segments[i]];
        if (i < segments.length - 1) {
          final mapValue = value is Map ? value['mapValue'] : null;
          fields = mapValue is Map ? mapValue['fields'] as Map? : null;
        }
      }
      if (value is! Map ||
          !(value.containsKey('nullValue') ||
              (value['timestampValue'] is String &&
                  DateTime.tryParse(value['timestampValue'] as String) !=
                      null))) {
        throw const SosException(409, 'SOS_SORT_FIELD_INVALID');
      }
      times.add(Map.from(value));
      records.add(SosRecord(id, _readDocument(doc, '$collection/$id')));
    }
    final hasNext = records.length > limit;
    final visible = records.take(limit).toList(growable: false);
    return SosPage(
      visible,
      hasNext
          ? _tokens.encode({
              ...binding,
              'readTime': readTime,
              'lastId': visible.last.id,
              'lastTime': times[limit - 1],
            })
          : null,
      readTime: readTime,
    );
  }
}

class _RestTransaction implements SosTransaction {
  final FirestoreSosEventStore store;
  final String token;
  final List<Map<String, Object?>> writes = [];
  _RestTransaction(this.store, this.token);
  void _validate(String id) {
    if (!validSosId(id)) throw const SosException(400, 'SOS_INVALID_ARGUMENT');
  }

  Future<SosDocument?> _get(String path) async {
    if (writes.isNotEmpty) throw StateError('Reads must precede writes');
    final result = await store._request(
      'POST',
      '${store.database}/documents:batchGet',
      body: {
        'documents': [store.name(path)],
        'transaction': token,
      },
    );
    final rows = result?['results'];
    if (rows is! List || rows.length != 1 || rows.single is! Map) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    final row = rows.single as Map;
    if (row['missing'] == store.name(path) && !row.containsKey('found')) {
      return null;
    }
    final raw = row['found'];
    if (raw is! Map) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    if (raw['name'] != store.name(path) ||
        raw['updateTime'] is! String ||
        DateTime.tryParse(raw['updateTime'] as String) == null ||
        raw['fields'] is! Map) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
    try {
      return SosDocument(
        decodeFirestoreFields(raw['fields'] as Map),
        updateTime: raw['updateTime'] as String,
      );
    } catch (_) {
      throw const SosException(503, 'SOS_STORE_RESPONSE_INVALID');
    }
  }

  @override
  Future<SosDocument?> getEvent(String eventId) {
    _validate(eventId);
    return _get('sos_events/$eventId');
  }

  @override
  Future<SosDocument?> getAction(String eventId, String requestId) {
    _validate(eventId);
    _validate(requestId);
    return _get('sos_events/$eventId/actions/$requestId');
  }

  @override
  void updateHandling(
    String eventId,
    SosDocument previous,
    Map<String, Object?> fields,
    Set<String> serverTimeFields,
  ) {
    _validate(eventId);
    if (previous.updateTime == null ||
        fields.keys.any(
          (f) => !const [
            'status',
            'version',
            'note',
            'confirmationMethod',
          ].contains(f),
        ) ||
        (fields.containsKey('note') &&
            (fields['note'] is! String ||
                (fields['note'] as String).length > 500)) ||
        (fields.containsKey('confirmationMethod') &&
            !rescueConfirmationMethods.contains(
              fields['confirmationMethod'],
            )) ||
        serverTimeFields.any(
          (f) => !const ['startedAt', 'completedAt', 'updatedAt'].contains(f),
        )) {
      throw const SosException(503, 'SOS_UNSAFE_UPDATE');
    }
    writes.add({
      'update': {
        'name': store.name('sos_events/$eventId'),
        'fields': encodeFirestoreFields({'handling': fields}),
      },
      'updateMask': {
        'fieldPaths': [for (final field in fields.keys) 'handling.$field'],
      },
      'currentDocument': {'updateTime': previous.updateTime},
      'updateTransforms': [
        for (final field in serverTimeFields)
          {'fieldPath': 'handling.$field', 'setToServerValue': 'REQUEST_TIME'},
      ],
    });
  }

  @override
  void createAction(
    String eventId,
    String requestId,
    Map<String, Object?> data,
  ) {
    _validate(eventId);
    _validate(requestId);
    writes.add({
      'update': {
        'name': store.name('sos_events/$eventId/actions/$requestId'),
        'fields': encodeFirestoreFields(data),
      },
      'currentDocument': {'exists': false},
      'updateTransforms': [
        {'fieldPath': 'actedAt', 'setToServerValue': 'REQUEST_TIME'},
      ],
    });
  }
}
