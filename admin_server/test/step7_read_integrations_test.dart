import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firestore_dashboard.dart';
import 'package:admin_server/services/sos/sos_event_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/memory_sos_store.dart';

class _StatsStore extends MemorySosStore implements SosStatisticsStore {
  SosException? statisticsFailure;
  @override
  Future<Map<String, int>> countEvents(String readTime) async {
    if (statisticsFailure != null) throw statisticsFailure!;
    return {
      'total': 20,
      'pending': 10,
      'processing': 7,
      'completed': 2,
      'active': 16,
      'unclassified': 1,
    };
  }
}

void main() {
  const db = 'projects/demo-hucares-sos/databases/(default)';
  const time = '2026-11-22T01:00:00.000Z';
  http.Response json(Object data, [int status = 200]) => http.Response(
    jsonEncode(data),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  test(
    'aggregation uses only reader, six fixed count queries and one snapshot',
    () async {
      var requests = 0, writeRequests = 0;
      final reader = MockClient((r) async {
        requests++;
        expect(r.method, 'POST');
        expect(r.url.path, '/v1/$db/documents:runAggregationQuery');
        final body = jsonDecode(r.body);
        expect(body['readTime'], time);
        expect(body.containsKey('transaction'), false);
        final query =
            body['structuredAggregationQuery']['structuredQuery'] as Map;
        expect(query['from'], [
          {'collectionId': 'sos_events'},
        ]);
        expect(query.containsKey('limit'), false);
        final text = jsonEncode(query);
        final count = !query.containsKey('where')
            ? 12
            : text.contains('active')
            ? 2
            : 4;
        return json([
          {
            'result': {
              'aggregateFields': {
                'count': {'integerValue': '$count'},
              },
            },
            'readTime': time,
          },
        ]);
      });
      final store = FirestoreSosEventStore(
        'demo-hucares-sos',
        MockClient((_) async {
          writeRequests++;
          return json({});
        }),
        readClient: reader,
        allowWrites: false,
      );
      try {
        final result = await store.countEvents(time);
        expect(result['total'], 12);
        expect(result['active'], 4);
        expect(requests, 6);
        expect(writeRequests, 0);
      } finally {
        store.close();
      }
    },
  );
  test(
    'aggregation rejects malformed count and preserves index failures',
    () async {
      for (final malformed in [true, false]) {
        final store = FirestoreSosEventStore(
          'demo-hucares-sos',
          MockClient(
            (_) async => malformed
                ? json([
                    {
                      'result': {
                        'aggregateFields': {
                          'count': {'integerValue': 'bad'},
                        },
                      },
                      'readTime': time,
                    },
                  ])
                : json({
                    'error': {'status': 'FAILED_PRECONDITION'},
                  }, 400),
          ),
          allowWrites: false,
        );
        try {
          await expectLater(
            store.countEvents(time),
            throwsA(isA<SosException>()),
          );
        } finally {
          store.close();
        }
      }
    },
  );
  test(
    'Dashboard separates global totals, visible page, map markers and unknown GPS',
    () async {
      final fixture = FirebaseAdminFixture(),
          auth = FirebaseAdminFixture().auth(),
          store = _StatsStore();
      store.documents['sos_events/event-1'] = syntheticSos();
      final sos = SosEventService(
        store,
        SosAdminGuard.firebase(auth),
        readsEnabled: true,
      );
      try {
        final result = await firestoreDashboardPage(auth, sos, fixture.bearer, {
          'limit': 1,
        });
        expect(result['total'], 20);
        expect(result['countsScope'], 'collection');
        expect(result['activeSosCount'], 16);
        expect(result['pageCount'], 1);
        expect(result['pageActiveSosCount'], 1);
        expect(result['markers'], isEmpty);
        expect(result['markersScope'], 'page');
      } finally {
        auth.close();
      }
    },
  );
  test(
    'failed aggregation leaves explicit page scope and unknown total, not fake global zero',
    () async {
      final fixture = FirebaseAdminFixture(),
          auth = FirebaseAdminFixture().auth(),
          store = _StatsStore()
            ..statisticsFailure = const SosException(
              503,
              'SOS_QUERY_INDEX_REQUIRED',
            );
      store.documents['sos_events/event-1'] = syntheticSos();
      try {
        final result = await firestoreDashboardPage(
          auth,
          SosEventService(
            store,
            SosAdminGuard.firebase(auth),
            readsEnabled: true,
          ),
          fixture.bearer,
          {},
        );
        expect(result['total'], null);
        expect(result['countsScope'], 'page');
        expect(result['statisticsError'], 'SOS_QUERY_INDEX_REQUIRED');
        expect(result['activeSosCount'], 1);
      } finally {
        auth.close();
      }
    },
  );
  test(
    'global exact search uses projected indexed runQuery, stable bound cursors and no contact data',
    () async {
      final calls = <http.Request>[];
      final service = FirebaseUsersService(
        FirebaseConfig.fromEnvironment({
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        }),
        FirebaseUsersPolicy({7}),
        FirestoreReadonlyReader(
          MockClient((r) async {
            calls.add(r);
            expect(r.method, 'POST');
            expect(r.url.path, '/v1/$db/documents:runQuery');
            final b = jsonDecode(r.body),
                q = jsonDecode(r.body)['structuredQuery'];
            expect(q['limit'], 2);
            expect(q['where']['fieldFilter']['op'], 'EQUAL');
            expect(q['where']['fieldFilter']['field']['fieldPath'], 'name');
            expect(q['select']['fields'], [
              for (final f in FirebaseUsersService.fields) {'fieldPath': f},
            ]);
            if (calls.length > 1) {
              expect(b['readTime'], time);
              expect(
                q['startAt']['values'].single['referenceValue'],
                '$db/documents/users/a',
              );
            }
            return json([
              for (final id in calls.length == 1 ? ['a', 'b'] : ['b'])
                {
                  'readTime': time,
                  'document': {
                    'name': '$db/documents/users/$id',
                    'fields': encodeFirestoreFields({
                      'name': 'Synthetic',
                      'email': 'do-not-return',
                      'medicalInfo': 'do-not-return',
                    }),
                  },
                },
            ]);
          }),
        ),
      );
      try {
        final first = await service.search(7, {
          'keyword': 'Synthetic',
          'limit': 1,
        });
        expect(first['searchScope'], 'collection');
        expect(first['searchMode'], 'exact');
        final user = (first['users'] as List).single as Map;
        expect(user.keys.toSet(), {'uid', 'name', 'area', 'registeredAt'});
        final next = await service.search(7, {
          'keyword': 'Synthetic',
          'limit': 1,
          'pageToken': first['nextPageToken'],
        });
        expect(next['nextPageToken'], null);
        await expectLater(
          service.search(7, {
            'keyword': 'changed',
            'limit': 1,
            'pageToken': first['nextPageToken'],
          }),
          throwsA(isA<FirebaseUsersException>()),
        );
        expect(calls, hasLength(2));
      } finally {
        service.close();
      }
    },
  );
  test(
    'unsupported contact search, unapproved admin and injected project never open a connection',
    () async {
      var calls = 0;
      final service = FirebaseUsersService(
        FirebaseConfig.fromEnvironment({
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        }),
        FirebaseUsersPolicy({7}),
        FirestoreReadonlyReader(
          MockClient((_) async {
            calls++;
            return json({});
          }),
        ),
      );
      try {
        for (final input in [
          {'keyword': 'x', 'searchField': 'email'},
          {'keyword': 'x', 'project': 'other'},
          {'keyword': 'x', 'limit': 101},
        ]) {
          await expectLater(
            service.search(7, input),
            throwsA(isA<FirebaseUsersException>()),
          );
        }
        await expectLater(
          service.search(8, {'keyword': 'x'}),
          throwsA(isA<FirebaseUsersException>()),
        );
        expect(calls, 0);
      } finally {
        service.close();
      }
    },
  );
  test(
    'search upstream errors are redacted and never fall back to list or SQLite',
    () async {
      var calls = 0;
      final service = FirebaseUsersService(
        FirebaseConfig.fromEnvironment({
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        }),
        FirebaseUsersPolicy({7}),
        FirestoreReadonlyReader(
          MockClient((_) async {
            calls++;
            return json({
              'error': {
                'status': 'FAILED_PRECONDITION',
                'message': 'SYNTHETIC_PRIVATE_INDEX_LINK',
              },
            }, 400);
          }),
        ),
      );
      try {
        await expectLater(
          service.search(7, {'keyword': 'x'}),
          throwsA(
            isA<FirebaseConnectionException>().having(
              (e) => e.code,
              'code',
              'QUERY_INDEX_REQUIRED',
            ),
          ),
        );
        expect(calls, 1);
      } finally {
        service.close();
      }
    },
  );
}
