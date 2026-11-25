import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../sos/firestore_sos_event_store.dart';
import '../sos/sos_event.dart';
import '../supply_firestore/firestore_supply_store.dart';
import '../supply_firestore/supply_store.dart';
import 'firebase_connection.dart';
import 'firestore_readonly_reader.dart';
import 'staging_acceptance.dart';

/// Narrow capability for query acceptance. POST query/count RPCs are read-only;
/// commit, transaction, writes and arbitrary projects are forbidden. batchGet
/// is restricted to at most five management-handling documents for list joins.
class StagingQueryTransport extends http.BaseClient {
  final http.Client inner;
  int requests = 0;
  final statuses = <int>[];
  final queryEvidence = <Map<String, Object?>>[];
  static const collections = {
    'sos_events',
    'users',
    'health_reports',
    'supply_items',
    'supply_requests',
    'supply_pledges',
    'supply_operations',
    'supply_request_handling',
  };
  StagingQueryTransport(this.inner);
  void validate(http.BaseRequest r) {
    const prefix = '/v1/${StagingConfig.db}/documents';
    final u = r.url;
    if (u.scheme != 'https' ||
        u.host != 'firestore.googleapis.com' ||
        u.port != 443 ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        requests >= 140 ||
        u.pathSegments.any(
          (s) => s == '.' || s == '..' || s.contains('/') || s.contains(r'\'),
        )) {
      throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
    }
    if (r.method == 'GET' && u.path.startsWith('$prefix/')) {
      final parts = u.path.substring(prefix.length + 1).split('/');
      if (!collections.contains(parts.first) ||
          parts.length > 2 ||
          parts.any((s) => s.isEmpty) ||
          u.queryParameters.keys.any(
            (k) => !{
              'pageSize',
              'orderBy',
              'mask.fieldPaths',
              'pageToken',
            }.contains(k),
          )) {
        throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
      }
      if (parts.length == 1) {
        final size = int.tryParse(u.queryParameters['pageSize'] ?? '');
        if (size == null || size < 1 || size > 5) {
          throw const StagingFailure('STAGING_QUERY_LIMIT_REJECTED');
        }
      }
    } else if (r.method == 'POST' && r is http.Request && !u.hasQuery) {
      if (u.path == '$prefix:batchGet') {
        final body = jsonDecode(r.body) as Map;
        final docs = body['documents'];
        const start = '${StagingConfig.db}/documents/supply_request_handling/';
        if (body.keys.any((k) => !{'documents', 'mask'}.contains(k)) ||
            docs is! List ||
            docs.isEmpty ||
            docs.length > 5 ||
            docs.toSet().length != docs.length ||
            docs.any(
              (d) =>
                  d is! String ||
                  !d.startsWith(start) ||
                  !supplyId(d.substring(start.length)),
            )) {
          throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
        }
        requests++;
        r.followRedirects = false;
        return;
      }
      final aggregation = u.path == '$prefix:runAggregationQuery';
      final actions = RegExp(
        '^${RegExp.escape(prefix)}'
        r'/sos_events/[^/]+:runQuery$',
      ).hasMatch(u.path);
      if (!(u.path == '$prefix:runQuery' || aggregation || actions)) {
        throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
      }
      final body = jsonDecode(r.body) as Map;
      if (body.keys.any(
        (k) => !{
          'structuredQuery',
          'structuredAggregationQuery',
          'readTime',
        }.contains(k),
      )) {
        throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
      }
      final container = aggregation
          ? body['structuredAggregationQuery'] as Map
          : body;
      final query = container['structuredQuery'] as Map;
      final from = (query['from'] as List).single as Map;
      final collection = from['collectionId'];
      if (from['allDescendants'] == true ||
          (actions
              ? collection != 'actions'
              : !{
                  'sos_events',
                  'users',
                  'supply_items',
                }.contains(collection)) ||
          (aggregation && collection != 'sos_events') ||
          (!aggregation &&
              (query['limit'] is! int ||
                  query['limit'] < 1 ||
                  query['limit'] > 4))) {
        throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
      }
      if (aggregation) {
        final sums = container['aggregations'] as List;
        if (sums.length != 1 ||
            (sums.single as Map)['alias'] != 'count' ||
            (sums.single as Map)['count'] is! Map) {
          throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
        }
      }
    } else {
      throw const StagingFailure('STAGING_QUERY_SCOPE_REJECTED');
    }
    requests++;
    r.followRedirects = false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    // googleapis_auth may clone a JSON Request into StreamedRequest. Inspect a
    // bounded copy instead of rejecting valid read-only query RPCs or trusting
    // an uninspected stream. No commit/transaction RPC is allowed afterward.
    if (r.method == 'POST' && r is! http.Request) {
      if (r.contentLength == null || r.contentLength! > 32768) {
        throw const StagingFailure('STAGING_QUERY_BODY_REJECTED');
      }
      final bytes = await r.finalize().toBytes().timeout(
        const Duration(seconds: 20),
      );
      if (bytes.length > 32768) {
        throw const StagingFailure('STAGING_QUERY_BODY_REJECTED');
      }
      r = http.Request(r.method, r.url)
        ..headers.addAll(r.headers)
        ..bodyBytes = bytes;
    }
    validate(r);
    final response = await http.Response.fromStream(
      await inner.send(r),
    ).timeout(const Duration(seconds: 20));
    statuses.add(response.statusCode);
    Map? upstreamError;
    try {
      final decoded = jsonDecode(response.body);
      final envelope = decoded is List && decoded.isNotEmpty
          ? decoded.first
          : decoded;
      if (envelope is Map && envelope['error'] is Map) {
        upstreamError = envelope['error'] as Map;
      }
    } catch (_) {
      /* Never log response bodies. */
    }
    if (r.method == 'POST' && r is http.Request) {
      final body = jsonDecode(r.body) as Map;
      if (body['documents'] is List) {
        queryEvidence.add({
          'collection': 'supply_request_handling',
          'kind': 'batch_get',
          'httpStatus': response.statusCode,
        });
      } else {
        final aggregate = body['structuredAggregationQuery'];
        final q = aggregate is Map
            ? aggregate['structuredQuery'] as Map
            : body['structuredQuery'] as Map;
        final fields = <String>[];
        void filter(Object? f) {
          if (f is! Map) return;
          if (f['fieldFilter'] is Map) {
            fields.add(
              ((f['fieldFilter'] as Map)['field'] as Map)['fieldPath']
                  as String,
            );
          }
          if (f['compositeFilter'] is Map) {
            for (final child
                in ((f['compositeFilter'] as Map)['filters'] as List)) {
              filter(child);
            }
          }
        }

        filter(q['where']);
        queryEvidence.add({
          'collection': ((q['from'] as List).single as Map)['collectionId'],
          'kind': aggregate is Map ? 'count' : 'query',
          'filterFields': fields,
          'orderBy': [
            for (final o in q['orderBy'] as List? ?? [])
              {
                'field': (o['field'] as Map)['fieldPath'],
                'direction': o['direction'],
              },
          ],
          'httpStatus': response.statusCode,
          if (upstreamError != null)
            'upstreamStatus':
                const {
                  'FAILED_PRECONDITION',
                  'INVALID_ARGUMENT',
                  'PERMISSION_DENIED',
                  'UNAVAILABLE',
                  'UNAUTHENTICATED',
                  'RESOURCE_EXHAUSTED',
                }.contains(upstreamError['status'])
                ? upstreamError['status']
                : 'OTHER',
          if (upstreamError != null)
            'requiresIndexHint':
                upstreamError['message'] is String &&
                (upstreamError['message'] as String).toLowerCase().contains(
                  'requires an index',
                ),
        });
      }
    }
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
    );
  }

  @override
  void close() => inner.close();
}

class StagingQueries {
  final http.Client client;
  final StagingQueryTransport guard;
  final results = <Map<String, Object?>>[];
  late final sos = FirestoreSosEventStore(
    StagingConfig.project,
    client,
    readClient: client,
    allowWrites: false,
  );
  late final supply = FirestoreSupplyStore(
    project: StagingConfig.project,
    reader: client,
  );
  late final readonly = FirestoreReadonlyReader(client);
  StagingQueries(this.client, this.guard);

  Future<T?> check<T>(
    String id,
    Future<T> Function() run,
    int Function(T) count, {
    bool aggregate = false,
  }) async {
    final before = guard.statuses.length;
    try {
      final value = await run();
      final n = count(value);
      results.add({
        'query': id,
        'status': n > 0 ? 'success_with_data' : 'success_no_data',
        'returnedCount': n,
        'httpStatuses': guard.statuses.skip(before).toSet().toList(),
        'coverage': n == 0
            ? 'missing_matching_test_data'
            : aggregate
            ? 'aggregate_executed'
            : 'bounded_sample_only',
      });
      return value;
    } catch (e) {
      final code = e is SosException
          ? e.code
          : e is SupplyException
          ? e.code
          : e is FirebaseConnectionException
          ? e.code
          : e is StagingFailure
          ? e.code
          : e is TimeoutException
          ? 'TIMEOUT'
          : 'QUERY_CHECK_FAILED';
      results.add({
        'query': id,
        'status': code.contains('INDEX_REQUIRED') ? 'index_required' : 'error',
        'code': code,
        'httpStatuses': guard.statuses.skip(before).toSet().toList(),
      });
      return null;
    }
  }

  void skip(String id, String reason) =>
      results.add({'query': id, 'status': 'not_verified', 'reason': reason});

  Future<Map<String, Object?>> run({bool remainingOnly = false}) async {
    final first = await check(
      'sos.list',
      () => sos.listEvents(limit: 1),
      (p) => p.records.length,
    );
    if (first?.nextPageToken != null) {
      await check(
        'sos.next_page',
        () => sos.listEvents(limit: 1, pageToken: first!.nextPageToken),
        (p) => p.records.length,
      );
    } else {
      skip('sos.next_page', 'not_enough_events');
    }
    if (!remainingOnly) {
      if (first != null && first.records.isNotEmpty) {
        final id = first.records.first.id;
        await check(
          'sos.detail',
          () => sos.getEvent(id),
          (d) => d == null ? 0 : 1,
        );
        final actions = await check(
          'sos.actions',
          () => sos.listActions(id, limit: 1),
          (p) => p.records.length,
        );
        if (actions?.nextPageToken != null) {
          await check(
            'sos.actions.next_page',
            () => sos.listActions(
              id,
              limit: 1,
              pageToken: actions!.nextPageToken,
            ),
            (p) => p.records.length,
          );
        } else {
          skip('sos.actions.next_page', 'not_enough_actions');
        }
      } else {
        skip('sos.detail_and_actions', 'missing_events');
      }
      for (final status in ['pending', 'processing', 'completed']) {
        await check(
          'sos.handling.$status',
          () => sos.listEvents(limit: 1, handlingStatus: status),
          (p) => p.records.length,
        );
        for (final state in ['active', 'withdrawn']) {
          await check(
            'sos.handling.$status.$state',
            () => sos.listEvents(
              limit: 1,
              handlingStatus: status,
              residentState: state,
            ),
            (p) => p.records.length,
          );
        }
      }
      for (final state in ['active', 'withdrawn']) {
        await check(
          'sos.resident.$state',
          () => sos.listEvents(limit: 1, residentState: state),
          (p) => p.records.length,
        );
      }
      if (first?.readTime != null) {
        final counts = await check(
          'dashboard.counts',
          () => sos.countEvents(first!.readTime!),
          (c) => c['total']!,
          aggregate: true,
        );
        if (counts != null) results.last['counts'] = counts;
      } else {
        skip('dashboard.counts', 'missing_snapshot_from_sos_query');
      }
    }

    Future<Map<String, dynamic>> list(
      String collection,
      List<String> fields, {
      String? token,
    }) async => (await readonly.get(
      '${StagingConfig.db}/documents/$collection',
      'query_acceptance',
      query: {
        'pageSize': '2',
        'orderBy': '__name__ asc',
        'mask.fieldPaths': fields,
        'pageToken': ?token,
      },
    ))!;
    final users = await check(
      'users.list',
      () => list('users', ['name', 'area', 'registeredAt']),
      (p) => (p['documents'] as List? ?? []).length,
    );
    if (users?['nextPageToken'] is String) {
      await check(
        'users.next_page',
        () => list('users', [
          'name',
          'area',
          'registeredAt',
        ], token: users!['nextPageToken'] as String),
        (p) => (p['documents'] as List? ?? []).length,
      );
    } else {
      skip('users.next_page', 'not_enough_users');
    }
    final rows = users?['documents'] as List? ?? [];
    if (rows.isNotEmpty) {
      await check('users.detail', () async {
        final path = (rows.first as Map)['name'];
        if (path is! String ||
            !path.startsWith('${StagingConfig.db}/documents/users/')) {
          throw const StagingFailure('STAGING_QUERY_RESPONSE_SCOPE');
        }
        return readonly.get(
          path,
          'users_detail',
          query: {
            'mask.fieldPaths': ['name', 'area', 'registeredAt'],
          },
          missingAllowed: true,
        );
      }, (d) => d == null ? 0 : 1);
    } else {
      skip('users.detail', 'missing_users');
    }
    for (final field in ['name', 'area']) {
      String? sample;
      for (final row in rows) {
        final f = (row as Map)['fields'];
        final v = f is Map && f[field] is Map
            ? (f[field] as Map)['stringValue']
            : null;
        if (v is String && v.trim().isNotEmpty && v.length <= 100) {
          sample = v.trim();
          break;
        }
      }
      if (sample == null) {
        skip('users.exact.$field', 'missing_sample_field');
        continue;
      }
      final response = await check(
        'users.exact.$field',
        () => readonly.queryUsers(
          StagingConfig.db,
          field: field,
          value: sample!,
          limit: 2,
        ),
        (p) => (p['results'] as List)
            .where((r) => r is Map && r['document'] is Map)
            .length,
      );
      final docs = (response?['results'] as List? ?? [])
          .where((r) => r is Map && r['document'] is Map)
          .toList();
      if (docs.length > 1) {
        final row = docs.last as Map, doc = row['document'] as Map;
        final last = (doc['name'] as String).split('/').last;
        await check(
          'users.exact.$field.next_page',
          () => readonly.queryUsers(
            StagingConfig.db,
            field: field,
            value: sample!,
            limit: 2,
            lastId: last,
            readTime: row['readTime'] as String,
          ),
          (p) => (p['results'] as List)
              .where((r) => r is Map && r['document'] is Map)
              .length,
        );
      } else {
        skip('users.exact.$field.next_page', 'not_enough_matching_users');
      }
    }
    final health = await check(
      'health.list',
      () => list('health_reports', [
        'id',
        'reporterId',
        'name',
        'status',
        'description',
        'sos',
        'lat',
        'lng',
        'reportTime',
      ]),
      (p) => (p['documents'] as List? ?? []).length,
    );
    if (health != null) {
      final reports = health['documents'] as List? ?? [];
      if (reports.isNotEmpty) {
        await check('health.detail', () async {
          final path = (reports.first as Map)['name'];
          if (path is! String ||
              !path.startsWith(
                '${StagingConfig.db}/documents/health_reports/',
              )) {
            throw const StagingFailure('STAGING_QUERY_RESPONSE_SCOPE');
          }
          return readonly.get(
            path,
            'health_detail',
            query: {
              'mask.fieldPaths': [
                'id',
                'reporterId',
                'name',
                'status',
                'description',
                'sos',
                'lat',
                'lng',
                'reportTime',
              ],
            },
            missingAllowed: true,
          );
        }, (d) => d == null ? 0 : 1);
      } else {
        skip('health.detail', 'missing_reports');
      }
      final n = reports
          .where(
            (d) =>
                d is Map &&
                d['fields'] is Map &&
                d['fields']['sos'] is Map &&
                d['fields']['sos']['booleanValue'] == true,
          )
          .length;
      results.add({
        'query': 'health.sos_source_page_filter',
        'status': n > 0 ? 'success_with_data' : 'success_no_data',
        'returnedCount': n,
        'coverage': 'source_page_only',
      });
      if (health['nextPageToken'] is String) {
        await check(
          'health.next_page',
          () => list('health_reports', [
            'id',
            'reporterId',
            'name',
            'status',
            'description',
            'sos',
            'lat',
            'lng',
            'reportTime',
          ], token: health['nextPageToken'] as String),
          (p) => (p['documents'] as List? ?? []).length,
        );
      } else {
        skip('health.next_page', 'not_enough_reports');
      }
    }
    for (final collection in [
      'supply_items',
      'supply_requests',
      'supply_pledges',
      'supply_operations',
    ]) {
      final page = await check(
        '$collection.list',
        () => supply.list(collection, limit: 2),
        (p) => p.documents.length,
      );
      if (collection == 'supply_requests' &&
          page != null &&
          page.documents.isNotEmpty) {
        await check(
          'supply.handling.list_join',
          () => supply.getMany(
            'supply_request_handling',
            page.documents.map((d) => d.id).toList(),
          ),
          (m) => m.values.where((v) => v != null).length,
        );
      }
      if (page?.nextPageToken != null) {
        await check(
          '$collection.next_page',
          () =>
              supply.list(collection, limit: 2, pageToken: page!.nextPageToken),
          (p) => p.documents.length,
        );
      } else {
        skip('$collection.next_page', 'not_enough_documents');
      }
      if (page != null && page.documents.isNotEmpty) {
        final doc = page.documents.first;
        await check(
          '$collection.detail',
          () => supply.get(collection, doc.id),
          (d) => d == null ? 0 : 1,
        );
        if (collection == 'supply_requests') {
          await check(
            'supply.handling.detail',
            () => supply.get('supply_request_handling', doc.id),
            (d) => d == null ? 0 : 1,
          );
        }
        if (collection == 'supply_items') {
          final name = doc.data['name'], unit = doc.data['unit'];
          if (name is String && unit is String) {
            await check(
              'supply.items.exact_name_unit',
              () => supply.findItems(name, unit),
              (d) => d.length,
            );
          } else {
            skip('supply.items.exact_name_unit', 'missing_item_metadata');
          }
        }
      }
    }
    final summary = {
      for (final status in [
        'success_with_data',
        'success_no_data',
        'not_verified',
        'index_required',
        'error',
      ])
        status: results.where((r) => r['status'] == status).length,
    };
    return {
      'status': summary['index_required']! + summary['error']! > 0
          ? 'queries_checked_with_issues'
          : 'queries_checked',
      'source': 'reader_query_layer',
      'project': StagingConfig.project,
      'database': StagingConfig.database,
      'verificationScope': 'store_rest_queries_not_http_api_auth',
      'queryScope': remainingOnly ? 'remaining' : 'all',
      'results': results,
      'summary': summary,
      'queryEvidence': guard.queryEvidence,
      'firestoreRequests': guard.requests,
      'firestoreWrites': 0,
      'indexDeployments': 0,
      'fullIndexCoverageClaimed': false,
    };
  }
}
