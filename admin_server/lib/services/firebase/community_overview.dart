import 'firestore_readonly_reader.dart';
import 'firebase_connection.dart';
import '../notifications/notification_store.dart' show decodeFirestoreFields;

/// Snapshot-pinned global counts, and bounded, explicitly partial map layers.
/// Joins are bounded at 2000 source records; exceeding the bound is unavailable,
/// never a page count disguised as a global total.
class CommunityOverview {
  final FirestoreReadonlyReader reader;
  final String database;
  static const joinLimit = 2000;
  CommunityOverview(this.reader, this.database);
  Map<String, Object?> filter(String field, Object value) => {
    'fieldFilter': {
      'field': {'fieldPath': field},
      'op': value is List ? 'IN' : 'EQUAL',
      'value': value is List
          ? {
              'arrayValue': {
                'values': [
                  for (final v in value) {'stringValue': v},
                ],
              },
            }
          : value is bool
          ? {'booleanValue': value}
          : {'stringValue': value},
    },
  };
  Future<Map<String, Object?>> query(
    String collection,
    String readTime, {
    Map<String, Object?>? where,
    int limit = joinLimit + 1,
    List<String>? fields,
  }) async => reader.overviewRead(database, 'runQuery', {
    'readTime': readTime,
    'structuredQuery': {
      'from': [
        {'collectionId': collection},
      ],
      if (where != null) 'where': where,
      'orderBy': [
        {
          'field': {'fieldPath': '__name__'},
          'direction': 'ASCENDING',
        },
      ],
      'limit': limit,
      if (fields != null)
        'select': {
          'fields': [
            for (final f in fields) {'fieldPath': f},
          ],
        },
    },
  });
  List<Map<String, Object?>> documents(Map data, String collection) {
    final rows = data['results'];
    if (rows is! List) throw StateError('DASHBOARD_RESPONSE_INVALID');
    for (final row in rows) {
      if (row is! Map ||
          row.containsKey('error') ||
          DateTime.tryParse('${row['readTime']}') == null) {
        throw StateError('DASHBOARD_RESPONSE_INVALID');
      }
    }
    return [
      for (final row in rows)
        if (row is Map && row['document'] is Map)
          parse(row['document'] as Map, collection),
    ];
  }

  Map<String, Object?> parse(Map raw, String collection) {
    final prefix = '$database/documents/$collection/';
    final name = raw['name'];
    if (name is! String ||
        !name.startsWith(prefix) ||
        name.substring(prefix.length).contains('/')) {
      throw StateError('DASHBOARD_RESPONSE_INVALID');
    }
    return {
      ...decodeFirestoreFields(raw['fields'] as Map? ?? {}),
      'documentId': name.substring(prefix.length),
    };
  }

  Future<int> count(
    String collection,
    String time, {
    Map<String, Object?>? where,
  }) async {
    final r = await reader.overviewRead(database, 'runAggregationQuery', {
      'readTime': time,
      'structuredAggregationQuery': {
        'structuredQuery': {
          'from': [
            {'collectionId': collection},
          ],
          if (where != null) 'where': where,
        },
        'aggregations': [
          {'alias': 'count', 'count': {}},
        ],
      },
    });
    final rows = r['results'];
    if (rows is! List || rows.length != 1) {
      throw StateError('DASHBOARD_RESPONSE_INVALID');
    }
    final raw =
        rows.single['result']?['aggregateFields']?['count']?['integerValue'];
    final n = int.tryParse('$raw');
    if (n == null || n < 0) throw StateError('DASHBOARD_RESPONSE_INVALID');
    return n;
  }

  Future<Map<String, Map<String, Object?>>> joined(
    String collection,
    List<Map<String, Object?>> rows,
    String time,
  ) async {
    if (rows.length > joinLimit) throw StateError('DASHBOARD_JOIN_LIMIT');
    final result = <String, Map<String, Object?>>{};
    for (var offset = 0; offset < rows.length; offset += 100) {
      final chunk = rows.skip(offset).take(100);
      final r = await reader.overviewRead(database, 'batchGet', {
        'readTime': time,
        'documents': [
          for (final row in chunk)
            '$database/documents/$collection/${row['documentId']}',
        ],
      });
      final requested = chunk.map((r) => r['documentId']).toSet(),
          seen = <Object?>{};
      final values = r['results'];
      if (values is! List || values.length != chunk.length) {
        throw StateError('DASHBOARD_RESPONSE_INVALID');
      }
      for (final value in values) {
        if (value['found'] is Map) {
          final d = parse(value['found'] as Map, collection);
          if (!requested.contains(d['documentId']) ||
              !seen.add(d['documentId'])) {
            throw StateError('DASHBOARD_RESPONSE_INVALID');
          }
          result[d['documentId'] as String] = d;
        } else if (value['missing'] is String) {
          final missing = value['missing'] as String;
          final prefix = '$database/documents/$collection/';
          if (!missing.startsWith(prefix) ||
              !requested.contains(missing.substring(prefix.length)) ||
              !seen.add(missing.substring(prefix.length))) {
            throw StateError('DASHBOARD_RESPONSE_INVALID');
          }
        } else {
          throw StateError('DASHBOARD_RESPONSE_INVALID');
        }
      }
    }
    return result;
  }

  Future<Map<String, Object?>> load(String time) async {
    if (DateTime.tryParse(time) == null) {
      throw StateError('DASHBOARD_READ_TIME_REQUIRED');
    }
    final metrics = <String, Object?>{}, errors = <String, String>{};
    Map<String, int>? health;
    Future<void> group(String key, Future<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        errors[key] = e is FirebaseConnectionException
            ? 'FIRESTORE_${e.code}'
            : e is StateError
            ? '${e.message}'
            : 'DASHBOARD_UNAVAILABLE';
      }
    }

    await Future.wait([
      group('residents', () async {
        metrics['registeredResidents'] = await count('users', time);
      }),
      group('health', () async {
        final c = await Future.wait([
          count('health_reports', time),
          count(
            'health_reports',
            time,
            where: filter('status', ['安全', 'safe', 'ok']),
          ),
          count(
            'health_reports',
            time,
            where: filter('status', ['輕傷', '轻伤', 'injured', 'minor']),
          ),
          count(
            'health_reports',
            time,
            where: filter('status', ['重傷', '重伤', 'critical']),
          ),
        ]);
        if (c.skip(1).fold<int>(0, (a, b) => a + b) > c[0]) {
          throw StateError('HEALTH_COUNTS_INVALID');
        }
        health = {
          'total': c[0],
          'safe': c[1],
          'injured': c[2],
          'critical': c[3],
          'unknown': c[0] - c[1] - c[2] - c[3],
        };
        metrics['injuredResidents'] = c[2] + c[3];
        health!['undeclared'] = await count(
          'health_reports',
          time,
          where: {
            'compositeFilter': {
              'op': 'AND',
              'filters': [filter('status', '未宣告'), filter('sos', true)],
            },
          },
        );
        health!['unknown'] = health!['unknown']! - health!['undeclared']!;
      }),
      group('supply', () async {
        final r = documents(
          await query(
            'supply_requests',
            time,
            where: filter('status', 'pending'),
            fields: ['status'],
          ),
          'supply_requests',
        );
        final h = await joined('supply_request_handling', r, time);
        var pending = 0;
        for (final row in r) {
          final d = h[row['documentId']];
          final status = d == null ? 'pending' : d['status'];
          if (!{'pending', 'processing', 'completed'}.contains(status)) {
            throw StateError('SUPPLY_HANDLING_SCHEMA_INVALID');
          }
          if (status == 'pending') pending++;
        }
        metrics['pendingSupplyRequests'] = pending;
      }),
      group('donations', () async {
        final r = documents(
          await query(
            'supply_pledges',
            time,
            where: filter('status', ['pledged', 'delivered']),
            fields: ['status'],
          ),
          'supply_pledges',
        );
        final receipts = await joined('supply_pledge_receipts', r, time);
        var pending = 0;
        for (final row in r) {
          final receipt = receipts[row['documentId']];
          if (receipt == null || receipt['status'] == 'pending') {
            pending++;
          } else if (receipt['status'] != 'received')
            throw StateError('PLEDGE_RECEIPT_SCHEMA_INVALID');
        }
        metrics['pendingPledgeReceipts'] = pending;
      }),
    ]);
    List<Map<String, Object?>> healthMap = [];
    String? mapNext;
    await group('healthMap', () async {
      final rows = documents(
        await query(
          'health_reports',
          time,
          where: filter('status', [
            '輕傷',
            '轻伤',
            'injured',
            'minor',
            '重傷',
            '重伤',
            'critical',
          ]),
          limit: 101,
          fields: [
            'id',
            'name',
            'status',
            'description',
            'lat',
            'lng',
            'reportTime',
          ],
        ),
        'health_reports',
      );
      healthMap = [
        for (final d in rows.take(100))
          {
            'uid': d['documentId'],
            'eventId': d['id'],
            'description': d['description'],
            'name': d['name'],
            'status': d['status'],
            'latitude': d['lat'],
            'longitude': d['lng'],
            'reportTime': d['reportTime'] is DateTime
                ? (d['reportTime'] as DateTime).toUtc().toIso8601String()
                : d['reportTime'],
            'source': 'health_reports',
            'locationSemantics': 'last_reported_not_live',
          },
      ];
      if (rows.length > 100) mapNext = 'use_getFirebaseHealthReports';
    });
    return {
      'metrics': metrics,
      'healthCounts': health,
      'scope': 'collection',
      'readTime': time,
      'errors': errors,
      'status': errors.isEmpty ? 'ok' : 'partial',
      'healthMap': healthMap,
      'healthMapScope': 'bounded_first_100',
      'healthMapHasMore': mapNext != null,
      'sheltersStatus': 'external_source_not_configured',
    };
  }
}
