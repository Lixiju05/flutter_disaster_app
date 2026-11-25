import '../../core/models/firebase_user.dart';
import 'local_demo_scope.dart';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'firebase_connection.dart';

/// Bounded read-only transport. Lists/details use GET; the fixed users search
/// uses POST runQuery (read-only), never a write or transaction.
class FirestoreReadonlyReader {
  final http.Client client;
  final Duration timeout;
  final Uri? emulator;
  FirestoreReadonlyReader(
    this.client, {
    this.timeout = const Duration(seconds: 20),
    this.emulator,
  }) {
    if (emulator != null && emulator.toString() != 'http://127.0.0.1:9099') {
      throw ArgumentError(
        'Only the isolated local Firestore Emulator is allowed',
      );
    }
  }

  Future<Map<String, dynamic>?> get(
    String path,
    String stage, {
    Map<String, Object>? query,
    bool missingAllowed = false,
  }) => _request(path, stage, query: query, missingAllowed: missingAllowed);

  Future<Map<String, dynamic>> queryUsers(
    String database, {
    required String field,
    required String value,
    required int limit,
    String? lastId,
    String? readTime,
    List<String> selectedFields = const ['name', 'area', 'registeredAt'],
  }) async {
    if (!RegExp(
          r'^projects/[a-z][a-z0-9-]+/databases/(\(default\)|[a-z][a-z0-9-]+)$',
        ).hasMatch(database) ||
        !{'name', 'area'}.contains(field) ||
        limit < 1 ||
        limit > 101 ||
        (lastId != null &&
            (lastId.contains('/') ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(lastId)))) {
      throw const FirebaseConnectionException(
        'QUERY_SCOPE_REJECTED',
        'users_search',
      );
    }
    return (await _request(
      '$database/documents:runQuery',
      'users_search',
      method: 'POST',
      body: {
        'structuredQuery': {
          'from': [
            {'collectionId': 'users'},
          ],
          'select': {
            'fields': [
              for (final f in selectedFields) {'fieldPath': f},
            ],
          },
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': field},
              'op': 'EQUAL',
              'value': {'stringValue': value},
            },
          },
          'orderBy': [
            {
              'field': {'fieldPath': '__name__'},
              'direction': 'ASCENDING',
            },
          ],
          'limit': limit,
          if (lastId != null)
            'startAt': {
              'before': false,
              'values': [
                {'referenceValue': '$database/documents/users/$lastId'},
              ],
            },
        },
        'readTime': ?readTime,
      },
    ))!;
  }

  Future<Map<String, dynamic>> residentCases(
    String database,
    String uid, {
    required bool supply,
    String? readTime,
  }) async {
    if (!FirebaseUser.validUid(uid)) {
      throw const FirebaseConnectionException('INVALID_UID', 'resident_cases');
    }
    return (await _request(
      '$database/documents:runQuery',
      'resident_cases',
      method: 'POST',
      body: {
        if (readTime != null) 'readTime': readTime,
        'structuredQuery': {
          'from': [
            {'collectionId': supply ? 'supply_requests' : 'sos_events'},
          ],
          'select': {
            'fields': [
              for (final f
                  in supply
                      ? ['userId', 'itemName', 'quantity', 'unit', 'status']
                      : [
                          'reporterUid',
                          'sosEventId',
                          'resident.state',
                          'resident.reportedAt',
                          'handling.status',
                        ])
                {'fieldPath': f},
            ],
          },
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': supply ? 'userId' : 'reporterUid'},
              'op': 'EQUAL',
              'value': {'stringValue': uid},
            },
          },
          'orderBy': [
            {
              'field': {'fieldPath': '__name__'},
              'direction': 'ASCENDING',
            },
          ],
          'limit': 26,
        },
      },
    ))!;
  }

  Future<Map<String, dynamic>> overviewRead(
    String database,
    String operation,
    Map<String, Object?> body,
  ) async {
    if (!{'runQuery', 'runAggregationQuery', 'batchGet'}.contains(operation) ||
        !RegExp(
          r'^projects/[a-z][a-z0-9-]+/databases/[(a-z][a-z0-9()-]*$',
        ).hasMatch(database)) {
      throw const FirebaseConnectionException(
        'QUERY_SCOPE_REJECTED',
        'dashboard',
      );
    }
    final expected = DateTime.tryParse('${body['readTime']}');
    if (expected == null) throw StateError('DASHBOARD_READ_TIME_REQUIRED');
    final result = (await _request(
      '$database/documents:$operation',
      'dashboard',
      method: 'POST',
      body: body,
    ))!;
    final rows = result['results'];
    if (rows is! List || rows.isEmpty) {
      throw StateError('DASHBOARD_RESPONSE_INVALID');
    }
    for (final row in rows) {
      if (row is! Map ||
          row.containsKey('error') ||
          DateTime.tryParse('${row['readTime']}') != expected) {
        throw StateError('DASHBOARD_SNAPSHOT_MISMATCH');
      }
    }
    return result;
  }

  Future<Map<String, dynamic>?> _request(
    String path,
    String stage, {
    Map<String, Object>? query,
    bool missingAllowed = false,
    String method = 'GET',
    Map<String, Object?>? body,
  }) async {
    final abort = Completer<void>();
    try {
      if (emulator != null &&
          (!localDemoResource(path) ||
              path.split('/').any((s) => s == '.' || s == '..'))) {
        throw const FirebaseConnectionException(
          'EMULATOR_SCOPE_REJECTED',
          'emulator',
        );
      }
      final uri = emulator == null
          ? Uri.https('firestore.googleapis.com', '/v1/$path', query)
          : emulator!.replace(path: '/v1/$path', queryParameters: query);
      final request = http.AbortableRequest(
        method,
        uri.hasQuery
            ? uri.replace(query: uri.query.replaceAll('+', '%20'))
            : uri,
        abortTrigger: abort.future,
      )..followRedirects = false;
      request.headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      Map<String, dynamic>? data;
      try {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is Map<String, dynamic>) data = decoded;
        if (method == 'POST' && decoded is List) {
          data = {'results': decoded};
          if (decoded.isNotEmpty &&
              decoded.first is Map &&
              (decoded.first as Map)['error'] is Map) {
            data['error'] = (decoded.first as Map)['error'];
          }
        }
      } catch (_) {
        /* Never expose response contents. */
      }
      if (response.statusCode == 404 && missingAllowed) return null;
      if (response.statusCode != 200 ||
          (method == 'POST' &&
              data?['error'] is Map &&
              const {
                'FAILED_PRECONDITION',
                'PERMISSION_DENIED',
                'UNAUTHENTICATED',
                'RESOURCE_EXHAUSTED',
                'UNAVAILABLE',
                'INVALID_ARGUMENT',
              }.contains((data!['error'] as Map)['status']))) {
        final error = data?['error'];
        final details = error is Map ? error['details'] : null;
        final reasons = <String>{};
        if (details is List) {
          for (final detail in details) {
            if (detail is Map && detail['reason'] is String) {
              reasons.add(detail['reason'] as String);
            }
          }
        }
        final code =
            reasons.contains('SERVICE_DISABLED') ||
                reasons.contains('API_DISABLED')
            ? 'API_NOT_ENABLED'
            : response.statusCode == 401
            ? 'ADC_REJECTED'
            : response.statusCode == 403
            ? 'PERMISSION_DENIED'
            : response.statusCode == 404
            ? 'DATABASE_NOT_FOUND_OR_INACCESSIBLE'
            : response.statusCode == 429
            ? 'QUOTA_EXCEEDED'
            : (error is Map && error['status'] == 'FAILED_PRECONDITION')
            ? 'QUERY_INDEX_REQUIRED'
            : 'FIRESTORE_HTTP_ERROR';
        throw FirebaseConnectionException(code, stage, response.statusCode);
      }
      if (data == null || data.containsKey('error')) {
        throw FirebaseConnectionException(
          'INVALID_FIRESTORE_RESPONSE',
          stage,
          200,
        );
      }
      return data;
    } catch (error) {
      throw firebaseConnectionFailure(error, stage);
    } finally {
      // Real IOClient cancels an outstanding request on timeout/disconnect.
      // Mock tests can also observe this signal; no automatic retry is issued.
      if (!abort.isCompleted) abort.complete();
    }
  }
}
