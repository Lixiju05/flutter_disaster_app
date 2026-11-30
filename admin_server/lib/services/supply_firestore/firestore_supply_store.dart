import '../firebase/local_demo_scope.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import '../notifications/notification_store.dart'
    show encodeFirestoreFields, decodeFirestoreFields;
import 'supply_store.dart';

class _Conflict implements Exception {
  final bool aborted;
  _Conflict({this.aborted = false});
}

/// Fixed single-community collections. Never discovers ADC or opens SQLite.
class FirestoreSupplyStore implements SupplyStore {
  final String project, databaseId;
  final http.Client reader;
  final http.Client? writer;
  final Uri? emulator;
  final Duration timeout;
  FirestoreSupplyStore({
    required this.project,
    required this.reader,
    this.writer,
    this.databaseId = '(default)',
    this.emulator,
    this.timeout = const Duration(seconds: 10),
  }) {
    if (!RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(project) ||
        (databaseId != '(default)' &&
            !RegExp(r'^[a-z][a-z0-9-]{2,61}[a-z0-9]$').hasMatch(databaseId)) ||
        (emulator != null &&
            (!project.startsWith('demo-') ||
                !localDemoDatabase(project, databaseId) ||
                emulator.toString() != 'http://127.0.0.1:9099'))) {
      throw const SupplyException(503, 'SUPPLY_STORE_CONFIGURATION');
    }
  }
  String get database => 'projects/$project/databases/$databaseId';
  String name(String collection, String id) {
    if (!supplyFields.containsKey(collection) || !supplyId(id)) {
      throw const SupplyException(400, 'SUPPLY_INVALID_ID');
    }
    return '$database/documents/$collection/$id';
  }

  SupplyDocument document(Map raw, String collection, {String? expectedId}) {
    final prefix = '$database/documents/$collection/';
    final path = raw['name'];
    final fields = raw['fields'] ?? <String, Object?>{};
    if (path is! String ||
        !path.startsWith(prefix) ||
        fields is! Map ||
        (raw['updateTime'] != null && raw['updateTime'] is! String)) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final id = path.substring(prefix.length);
    if (!supplyId(id) || (expectedId != null && expectedId != id)) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final decoded = decodeFirestoreFields(fields);
    // Only internal transaction evidence; never expose raw packets through a DTO.
    if (collection == 'mesh_reports') {
      for (final field in ['rawPacket', 'announcement']) {
        final value = fields[field];
        if (value is Map && value['bytesValue'] is String) {
          try {
            decoded[field] = base64Decode(value['bytesValue'] as String);
          } catch (_) {
            throw const SupplyException(503, 'MESH_RESPONSE_INVALID');
          }
        }
      }
    }
    return SupplyDocument(
      id,
      decoded,
      updateTime: raw['updateTime'] as String?,
    );
  }

  /// Only side-effect-free reads are retried once. Never retry transaction RPCs
  /// or a commit whose outcome may be unknown.
  Future<Object?> request(
    String method,
    String path, {
    Map<String, Object>? query,
    Map<String, Object?>? body,
    bool transaction = false,
    bool missing = false,
    bool commit = false,
  }) async {
    final retryableRead =
        !transaction &&
        !commit &&
        (method == 'GET' ||
            (method == 'POST' &&
                (path.endsWith(':runQuery') ||
                    path.endsWith(':runAggregationQuery'))));
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return await _requestOnce(
          method,
          path,
          query: query,
          body: body,
          transaction: transaction,
          missing: missing,
          commit: commit,
        );
      } on SupplyException catch (e) {
        if (!retryableRead ||
            attempt == 1 ||
            !{'SUPPLY_STORE_UNAVAILABLE', 'SUPPLY_TIMEOUT'}.contains(e.code) ||
            !{429, 503, 504}.contains(e.statusCode))
          rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    throw StateError('unreachable');
  }

  Future<Object?> _requestOnce(
    String method,
    String path, {
    Map<String, Object>? query,
    Map<String, Object?>? body,
    bool transaction = false,
    bool missing = false,
    bool commit = false,
  }) async {
    final abort = Completer<void>();
    try {
      if (transaction && writer == null) {
        throw const SupplyException(503, 'SUPPLY_WRITES_DISABLED');
      }
      final uri = emulator == null
          ? Uri.https('firestore.googleapis.com', '/v1/$path', query)
          : emulator!.replace(path: '/v1/$path', queryParameters: query);
      // Emulator ListDocuments needs %20 for query spaces; a literal cursor
      // plus remains %2B. Do not replace '+' in document paths.
      final endpoint = uri.hasQuery
          ? uri.replace(query: uri.query.replaceAll('+', '%20'))
          : uri;
      final req = http.AbortableRequest(
        method,
        endpoint,
        abortTrigger: abort.future,
      )..followRedirects = false;
      req.headers['Content-Type'] = 'application/json';
      if (body != null) req.body = jsonEncode(body);
      final response = await (transaction ? writer! : reader)
          .send(req)
          .then(http.Response.fromStream)
          .timeout(timeout);
      if (missing && response.statusCode == 404) return null;
      Object? data;
      try {
        data = jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        /* redacted */
      }
      String? status;
      if (data is Map && data['error'] is Map) {
        status = (data['error'] as Map)['status'] as String?;
      }
      if (data is List) {
        for (final row in data) {
          if (row is Map && row['error'] is Map) {
            if (path.endsWith(':runQuery') &&
                (row['error'] as Map)['status'] == 'FAILED_PRECONDITION') {
              throw const SupplyException(503, 'SUPPLY_INDEX_REQUIRED');
            }
            if ((row['error'] as Map)['status'] == 'ABORTED') {
              throw _Conflict(aborted: true);
            }
            throw const SupplyException(503, 'SUPPLY_STORE_UNAVAILABLE');
          }
        }
      }
      if (response.statusCode == 409 || status == 'ABORTED') {
        throw _Conflict(aborted: status == 'ABORTED');
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          status != null) {
        throw SupplyException(
          response.statusCode == 429 ? 429 : 503,
          commit
              ? 'SUPPLY_COMMIT_UNCONFIRMED'
              : status == 'FAILED_PRECONDITION' && path.endsWith(':runQuery')
              ? 'SUPPLY_INDEX_REQUIRED'
              : response.statusCode == 401 || response.statusCode == 403
              ? 'SUPPLY_FIRESTORE_PERMISSION_DENIED'
              : response.statusCode >= 400 &&
                    response.statusCode < 500 &&
                    response.statusCode != 429
              ? 'SUPPLY_FIRESTORE_REQUEST_REJECTED'
              : 'SUPPLY_STORE_UNAVAILABLE',
        );
      }
      if (data == null) {
        throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
      }
      return data;
    } on SupplyException {
      rethrow;
    } on _Conflict {
      rethrow;
    } on TimeoutException {
      throw SupplyException(
        504,
        commit ? 'SUPPLY_COMMIT_UNCONFIRMED' : 'SUPPLY_TIMEOUT',
      );
    } catch (_) {
      throw SupplyException(
        503,
        commit ? 'SUPPLY_COMMIT_UNCONFIRMED' : 'SUPPLY_STORE_UNAVAILABLE',
      );
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  @override
  Future<SupplyDocument?> get(String collection, String id) async {
    final raw = await request(
      'GET',
      name(collection, id),
      query: {'mask.fieldPaths': supplyFields[collection]!},
      missing: true,
    );
    if (raw == null) return null;
    if (raw is! Map) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    return document(raw, collection, expectedId: id);
  }

  @override
  Future<Map<String, SupplyDocument?>> getMany(
    String collection,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return {};
    if (ids.length > 100 ||
        ids.toSet().length != ids.length ||
        !supplyFields.containsKey(collection)) {
      throw const SupplyException(400, 'SUPPLY_QUERY_INVALID');
    }
    final paths = {for (final id in ids) name(collection, id): id};
    final raw = await request(
      'POST',
      '$database/documents:batchGet',
      body: {
        'documents': paths.keys.toList(),
        'mask': {'fieldPaths': supplyFields[collection]!},
      },
    );
    if (raw is! List) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final result = <String, SupplyDocument?>{};
    for (final row in raw) {
      if (row is! Map) {
        throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
      }
      final found = row['found'];
      if (found is! Map && row.containsKey('found')) {
        throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
      }
      final path = found is Map ? found['name'] : row['missing'];
      final id = paths[path];
      if (id == null || result.containsKey(id)) {
        throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
      }
      result[id] = found is Map
          ? document(found, collection, expectedId: id)
          : null;
    }
    if (result.length != ids.length) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    return result;
  }

  @override
  Future<SupplyPage> list(
    String collection, {
    required int limit,
    String? pageToken,
  }) async {
    if (!{
          'mesh_supply_packets',
          'supply_items',
          'supply_requests',
          'supply_pledges',
          'supply_operations',
          'health_reports',
          'health_report_operations',
          'mesh_report_operations',
          'sos_events',
        }.contains(collection) ||
        limit < 1 ||
        limit > 100 ||
        (pageToken != null &&
            (pageToken.isEmpty ||
                pageToken.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(pageToken)))) {
      throw const SupplyException(400, 'SUPPLY_QUERY_INVALID');
    }
    final raw = await request(
      'GET',
      '$database/documents/$collection',
      query: {
        'pageSize': '$limit',
        // ListDocuments defaults to name ASC. Explicit name ordering breaks
        // next-page cursors in the local Emulator; keep mesh's default order.
        if (collection != 'mesh_supply_packets')
          'orderBy':
              {
                'supply_operations',
                'mesh_report_operations',
              }.contains(collection)
              ? 'createdAt desc, __name__ desc'
              : '__name__ asc',
        'mask.fieldPaths': supplyFields[collection]!,
        'pageToken': ?pageToken,
      },
    );
    if (raw is! Map ||
        (raw['documents'] != null && raw['documents'] is! List) ||
        (raw['nextPageToken'] != null &&
            (raw['nextPageToken'] is! String ||
                (raw['nextPageToken'] as String).length > 8192))) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final docs = [
      for (final row in raw['documents'] as List? ?? [])
        if (row is Map)
          document(row, collection)
        else
          throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID'),
    ];
    if (docs.length > limit ||
        docs.map((d) => d.id).toSet().length != docs.length) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final next = raw['nextPageToken'];
    return SupplyPage(docs, next is String && next.isNotEmpty ? next : null);
  }

  @override
  Future<List<SupplyDocument>> findItems(String itemName, String unit) async {
    final raw = await request(
      'POST',
      '$database/documents:runQuery',
      body: {
        'structuredQuery': {
          'from': [
            {'collectionId': 'supply_items'},
          ],
          'select': {
            'fields': [
              for (final field in supplyFields['supply_items']!)
                {'fieldPath': field},
            ],
          },
          'where': {
            'compositeFilter': {
              'op': 'AND',
              'filters': [
                for (final field in {'name': itemName, 'unit': unit}.entries)
                  {
                    'fieldFilter': {
                      'field': {'fieldPath': field.key},
                      'op': 'EQUAL',
                      'value': {'stringValue': field.value},
                    },
                  },
              ],
            },
          },
          'limit': 2,
        },
      },
    );
    if (raw is! List) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    return [
      for (final row in raw)
        if (row is Map && row['document'] is Map)
          document(row['document'] as Map, 'supply_items'),
    ];
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SupplyTransaction) action) async {
    if (writer == null) {
      throw const SupplyException(503, 'SUPPLY_WRITES_DISABLED');
    }
    String? retryToken;
    for (var attempt = 0; attempt < 5; attempt++) {
      String? token;
      try {
        final start = await request(
          'POST',
          '$database/documents:beginTransaction',
          transaction: true,
          body: {
            'options': {
              'readWrite': {'retryTransaction': ?retryToken},
            },
          },
        );
        if (start is! Map ||
            start['transaction'] is! String ||
            (start['transaction'] as String).isEmpty) {
          throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
        }
        token = start['transaction'] as String;
        final tx = _Transaction(this, token);
        final result = await action(tx);
        if (tx.writes.isEmpty) {
          await rollback(token);
        } else {
          final ack = await request(
            'POST',
            '$database/documents:commit',
            transaction: true,
            commit: true,
            body: {'transaction': token, 'writes': tx.writes},
          );
          if (ack is! Map ||
              ack['commitTime'] is! String ||
              DateTime.tryParse(ack['commitTime'] as String) == null ||
              ack['writeResults'] is! List ||
              (ack['writeResults'] as List).length != tx.writes.length) {
            throw const SupplyException(503, 'SUPPLY_COMMIT_UNCONFIRMED');
          }
        }
        return result;
      } on _Conflict catch (conflict) {
        // ABORTED already releases locks. Keep its priority on retry, as the
        // server SDKs do; do not explicitly destroy that transaction identity.
        retryToken = conflict.aborted ? token ?? retryToken : null;
        if (!conflict.aborted && token != null) await rollback(token);
        if (attempt == 4) {
          throw const SupplyException(409, 'SUPPLY_RETRY_REQUIRED');
        }
        await Future<void>.delayed(
          // Duplicate idempotent operations and different writes can contend on
          // one center item. Linear ~1s total retries can exhaust before the
          // winner finishes its in-transaction Auth checks. Keep five attempts
          // and retryTransaction priority, with bounded exponential jitter.
          Duration(
            milliseconds:
                min(1600, 200 * (1 << attempt)) + Random().nextInt(160),
          ),
        );
      } catch (_) {
        if (token != null) await rollback(token);
        rethrow;
      }
    }
    throw StateError('unreachable');
  }

  Future<void> rollback(String token) async {
    try {
      await request(
        'POST',
        '$database/documents:rollback',
        transaction: true,
        body: {'transaction': token},
      );
    } catch (_) {
      /* original error preserved */
    }
  }

  @override
  void close() {
    reader.close();
    if (!identical(reader, writer)) writer?.close();
  }
}

class _Transaction implements SupplyTransaction {
  final FirestoreSupplyStore store;
  final String token;
  final writes = <Map<String, Object?>>[];
  _Transaction(this.store, this.token);
  @override
  Future<SupplyDocument?> get(String collection, String id) async {
    if (writes.isNotEmpty) throw StateError('Read before writes');
    final path = store.name(collection, id);
    final raw = await store.request(
      'POST',
      '${store.database}/documents:batchGet',
      transaction: true,
      body: {
        'transaction': token,
        'documents': [path],
        'mask': {'fieldPaths': supplyFields[collection]!},
      },
    );
    if (raw is! List || raw.length != 1 || raw.single is! Map) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    final row = raw.single as Map;
    if (row['missing'] == path && !row.containsKey('found')) return null;
    if (row['found'] is! Map) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    return store.document(row['found'] as Map, collection, expectedId: id);
  }

  void write(
    String collection,
    String id,
    Map<String, Object?> data,
    Map<String, Object?> precondition,
    Set<String> times, {
    bool update = false,
  }) {
    if (collection == 'users' ||
        collection == 'supply_pledges' ||
        collection == 'mesh_supply_packets' ||
        collection == 'mesh_reports') {
      throw const SupplyException(409, 'SUPPLY_DOCUMENT_READ_ONLY');
    }
    final allowed = supplyFields[collection];
    if (allowed == null ||
        data.keys.any((k) => !allowed.contains(k)) ||
        times.any((k) => !allowed.contains(k))) {
      throw const SupplyException(400, 'SUPPLY_WRITE_FIELDS_INVALID');
    }
    writes.add({
      'update': {
        'name': store.name(collection, id),
        'fields': encodeFirestoreFields(data),
      },
      'currentDocument': precondition,
      if (update) 'updateMask': {'fieldPaths': data.keys.toList()},
      if (times.isNotEmpty)
        'updateTransforms': [
          for (final field in times)
            {'fieldPath': field, 'setToServerValue': 'REQUEST_TIME'},
        ],
    });
  }

  @override
  void create(
    String collection,
    String id,
    Map<String, Object?> data, {
    Set<String> serverTimes = const {},
  }) => write(collection, id, data, {'exists': false}, serverTimes);
  @override
  void update(
    String collection,
    SupplyDocument previous,
    Map<String, Object?> fields, {
    Set<String> serverTimes = const {},
  }) {
    if (previous.updateTime == null) {
      throw const SupplyException(503, 'SUPPLY_RESPONSE_INVALID');
    }
    write(
      collection,
      previous.id,
      fields,
      {'updateTime': previous.updateTime},
      serverTimes,
      update: true,
    );
  }
}
