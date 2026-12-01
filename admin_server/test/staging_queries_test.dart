import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_queries.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'staging_acceptance_test.dart' show stagingAdc;

Uri root(String suffix) => Uri.https(
  'firestore.googleapis.com',
  '/v1/${StagingConfig.db}/documents$suffix',
);
Map<String, Object?> q({
  String collection = 'sos_events',
  int limit = 2,
  bool descendants = false,
}) => {
  'structuredQuery': {
    'from': [
      {'collectionId': collection, if (descendants) 'allDescendants': true},
    ],
    'select': {
      'fields': [
        {'fieldPath': '__name__'},
      ],
    },
    'limit': limit,
  },
};
void main() {
  test(
    'remaining scope does not rerun SOS filters, aggregation or action queries',
    () async {
      final guard = StagingQueryTransport(
        MockClient((r) async {
          if (r.method == 'GET') return http.Response('{}', 200);
          final body = jsonDecode(r.body) as Map;
          expect(body.containsKey('structuredAggregationQuery'), false);
          final query = body['structuredQuery'];
          if (query is Map &&
              (query['from'] as List).first['collectionId'] == 'sos_events') {
            expect(query.containsKey('where'), false);
          }
          return http.Response('[{"readTime":"2026-11-23T00:00:00Z"}]', 200);
        }),
      );
      try {
        final result = await StagingQueries(
          guard,
          guard,
        ).run(remainingOnly: true);
        expect(result['queryScope'], 'remaining');
        expect(
          (result['results'] as List).any(
            (r) => RegExp(
              r'^sos\.(handling|resident|actions)|^dashboard\.',
            ).hasMatch(r['query'] as String),
          ),
          false,
        );
      } finally {
        guard.close();
      }
    },
  );
  for (final kind in [
    'valid',
    'other_project',
    'other_collection',
    'too_many',
  ]) {
    test('bounded handling batchGet: $kind', () async {
      var calls = 0;
      final client = StagingQueryTransport(
        MockClient((_) async {
          calls++;
          return http.Response('[]', 200);
        }),
      );
      final docs = [
        '${StagingConfig.db}/documents/supply_request_handling/synthetic',
      ];
      if (kind == 'other_project') {
        docs.add(
          'projects/bitchat-android-disaster-app/databases/(default)/documents/supply_request_handling/synthetic',
        );
      }
      if (kind == 'other_collection') {
        docs.add('${StagingConfig.db}/documents/admin_roles/synthetic');
      }
      if (kind == 'too_many') {
        docs.addAll([
          for (var i = 0; i < 5; i++)
            '${StagingConfig.db}/documents/supply_request_handling/synthetic-$i',
        ]);
      }
      final request = http.Request('POST', root(':batchGet'))
        ..body = jsonEncode({'documents': docs});
      try {
        if (kind == 'valid') {
          expect((await client.send(request)).statusCode, 200);
          expect(calls, 1);
        } else {
          await expectLater(
            client.send(request),
            throwsA(isA<StagingFailure>()),
          );
          expect(calls, 0);
        }
      } finally {
        client.close();
      }
    });
  }
  for (final shape in ['object', 'stream_array']) {
    for (final adapter in ['sos', 'users', 'supply']) {
      test(
        '$adapter classifies $shape missing-index response without disclosure',
        () async {
          final error = {
            'error': {
              'status': 'FAILED_PRECONDITION',
              'message': 'PRIVATE_MUST_NOT_LEAK',
            },
          };
          final client = MockClient(
            (_) async => http.Response(
              jsonEncode(shape == 'object' ? error : [error]),
              400,
            ),
          );
          try {
            if (adapter == 'sos') {
              final store = FirestoreSosEventStore(
                StagingConfig.project,
                client,
                allowWrites: false,
              );
              await expectLater(
                store.listEvents(limit: 1, handlingStatus: 'pending'),
                throwsA(
                  isA<SosException>().having(
                    (e) => e.code,
                    'code',
                    'SOS_QUERY_INDEX_REQUIRED',
                  ),
                ),
              );
            } else if (adapter == 'users') {
              await expectLater(
                FirestoreReadonlyReader(client).queryUsers(
                  StagingConfig.db,
                  field: 'name',
                  value: 'Synthetic',
                  limit: 1,
                ),
                throwsA(
                  isA<FirebaseConnectionException>().having(
                    (e) => e.code,
                    'code',
                    'QUERY_INDEX_REQUIRED',
                  ),
                ),
              );
            } else {
              await expectLater(
                FirestoreSupplyStore(
                  project: StagingConfig.project,
                  reader: client,
                ).findItems('Synthetic', 'bottle'),
                throwsA(
                  isA<SupplyException>().having(
                    (e) => e.code,
                    'code',
                    'SUPPLY_INDEX_REQUIRED',
                  ),
                ),
              );
            }
          } finally {
            client.close();
          }
        },
      );
    }
  }
  for (final kind in [
    'production',
    'database',
    'patch',
    'delete',
    'commit',
    'begin',
    'batch',
    'unknown_collection',
    'unbounded',
    'zero_page',
    'descendants',
  ]) {
    test('query capability rejects $kind before resource IO', () async {
      var calls = 0;
      final c = StagingQueryTransport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      var request = http.Request('POST', root(':runQuery'))
        ..body = jsonEncode(q());
      switch (kind) {
        case 'production':
          request = http.Request(
            'POST',
            Uri.https(
              'firestore.googleapis.com',
              '/v1/projects/bitchat-android-disaster-app/databases/(default)/documents:runQuery',
            ),
          )..body = jsonEncode(q());
        case 'database':
          request = http.Request(
            'GET',
            Uri.https(
              'firestore.googleapis.com',
              '/v1/projects/hucares-staging/databases/other/documents/users',
              {'pageSize': '2'},
            ),
          );
        case 'patch':
          request = http.Request('PATCH', root('/supply_items/synthetic'));
        case 'delete':
          request = http.Request('DELETE', root('/supply_items/synthetic'));
        case 'commit':
          request = http.Request('POST', root(':commit'))
            ..body = '{"writes":[]}';
        case 'begin':
          request = http.Request('POST', root(':beginTransaction'))
            ..body = '{}';
        case 'batch':
          request = http.Request('POST', root(':batchGet'))..body = '{}';
        case 'unknown_collection':
          request.body = jsonEncode(q(collection: 'unapproved'));
        case 'unbounded':
          request.body = jsonEncode(q(limit: 10000));
        case 'zero_page':
          request = http.Request(
            'GET',
            root('/users').replace(queryParameters: {'pageSize': '0'}),
          );
        case 'descendants':
          request.body = jsonEncode(q(descendants: true));
      }
      try {
        await expectLater(c.send(request), throwsA(isA<StagingFailure>()));
        expect(calls, 0);
      } finally {
        c.close();
      }
    });
  }
  test(
    'streamed read-only query inspected; streamed writes still rejected',
    () async {
      var calls = 0;
      final c = StagingQueryTransport(
        MockClient((_) async {
          calls++;
          return http.Response('[]', 200);
        }),
      );
      try {
        final bytes = utf8.encode(jsonEncode(q()));
        final request = http.StreamedRequest('POST', root(':runQuery'))
          ..contentLength = bytes.length;
        request.sink.add(bytes);
        unawaited(request.sink.close());
        expect((await c.send(request)).statusCode, 200);
        final bad = http.StreamedRequest('POST', root(':commit'))
          ..contentLength = 2;
        bad.sink.add(utf8.encode('{}'));
        unawaited(bad.sink.close());
        await expectLater(c.send(bad), throwsA(isA<StagingFailure>()));
        expect(calls, 1);
      } finally {
        c.close();
      }
    },
  );
  for (final mode in ['empty', 'index', 'denied']) {
    test(
      'catalog reports $mode honestly through actual Reader Factory (Mock IO)',
      () async {
        final guard = StagingQueryTransport(
          MockClient((r) async {
            if (mode == 'denied') {
              return http.Response(
                '{"error":{"status":"PERMISSION_DENIED","message":"PRIVATE_MUST_NOT_LEAK"}}',
                403,
              );
            }
            if (r.method == 'GET') return http.Response('{}', 200);
            final body = jsonDecode(r.body) as Map;
            final aggregation = body['structuredAggregationQuery'];
            final query = aggregation is Map
                ? aggregation['structuredQuery'] as Map
                : body['structuredQuery'] as Map;
            if (mode == 'index' &&
                query['where'] != null &&
                query['orderBy'] != null) {
              return http.Response(
                '{"error":{"status":"FAILED_PRECONDITION","message":"PRIVATE_MUST_NOT_LEAK"}}',
                400,
              );
            }
            return http.Response(
              jsonEncode([
                {
                  'readTime': '2026-11-23T00:00:00Z',
                  if (aggregation is Map)
                    'result': {
                      'aggregateFields': {
                        'count': {'integerValue': '0'},
                      },
                    },
                },
              ]),
              200,
            );
          }),
        );
        final factory = FirestoreClientFactory(
          environment: {
            'FIRESTORE_WRITER_ENABLED': 'false',
            'FIRESTORE_READER_SERVICE_ACCOUNT': StagingConfig.reader,
            'FIRESTORE_READER_ADC_FILE': r'C:\synthetic\reader.json',
          },
          projectId: StagingConfig.project,
          databaseId: StagingConfig.database,
          credentialLoader: (_) async => stagingAdc(StagingConfig.reader),
          authTransportFactory: () => MockClient(
            (r) async => http.Response(
              jsonEncode(
                r.url.host == 'oauth2.googleapis.com'
                    ? {
                        'access_token': 'synthetic',
                        'token_type': 'Bearer',
                        'expires_in': 3600,
                      }
                    : {
                        'accessToken': 'synthetic-reader',
                        'expireTime': DateTime.now()
                            .toUtc()
                            .add(const Duration(hours: 1))
                            .toIso8601String(),
                      },
              ),
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
          resourceTransportFactory: () => guard,
        );
        final reader = await factory.createReader();
        try {
          final result = await StagingQueries(reader, guard).run();
          expect(result['firestoreWrites'], 0);
          expect(result['fullIndexCoverageClaimed'], false);
          expect(result['source'], 'reader_query_layer');
          final results = result['results'] as List;
          if (mode == 'empty') {
            expect(
              results.where((r) => r['status'] == 'success_with_data'),
              isEmpty,
            );
            expect(results.any((r) => r['status'] == 'success_no_data'), true);
            expect(
              results.any(
                (r) =>
                    r['query'] == 'users.exact.name' &&
                    r['status'] == 'not_verified',
              ),
              true,
            );
          } else if (mode == 'index') {
            expect(results.any((r) => r['status'] == 'index_required'), true);
          } else {
            expect(results.any((r) => r['status'] == 'error'), true);
          }
          expect(jsonEncode(result), isNot(contains('PRIVATE_MUST_NOT_LEAK')));
          expect(guard.requests, lessThan(140));
        } finally {
          reader.close();
        }
      },
    );
  }
  test('production CLI rejected before opening ADC', () async {
    final r = await Process.run(Platform.resolvedExecutable, [
      '--suppress-analytics',
      'run',
      'bin/firebase_staging_queries.dart',
      '--project',
      'bitchat-android-disaster-app',
      '--reader-adc',
      r'C:\private-do-not-read.json',
    ]);
    expect(r.exitCode, 1);
    expect(
      r.stderr.toString(),
      contains('STAGING_QUERY_CONFIGURATION_REJECTED'),
    );
    expect(r.stderr.toString(), isNot(contains('private-do-not-read')));
  });
}
