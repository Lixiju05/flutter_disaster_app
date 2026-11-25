import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/sos_emulator_fixture.dart';

void main() {
  group(
    'REAL local indexed search and snapshot aggregation',
    () {
      test(
        'global SOS count includes missing GPS/time while list remains bounded',
        () async {
          final f = SosEmulatorFixture(project: 'demo-hucares-step7-stats');
          try {
            await f.seed('pending');
            await f.seed(
              'processing',
              status: 'processing',
              state: 'withdrawn',
            );
            await f.seed('completed', status: 'completed');
            final missing = '${f.prefix}-no-time';
            f.ids.add(missing);
            final seeded = await f.client.post(
              f.endpoint(':commit'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'writes': [
                  {
                    'update': {
                      'name': '${f.database}/documents/sos_events/$missing',
                      'fields': encodeFirestoreFields({'schemaVersion': 999}),
                    },
                    'currentDocument': {'exists': false},
                  },
                ],
              }),
            );
            expect(seeded.statusCode, 200);
            final page = await f.store.listEvents(limit: 1);
            expect(page.records, hasLength(1));
            expect(page.nextPageToken, isNotNull);
            final counts = await f.store.countEvents(page.readTime!);
            expect(counts, {
              'total': 4,
              'pending': 1,
              'processing': 1,
              'completed': 1,
              'active': 1,
              'activePending': 1,
              'activeProcessing': 0,
              'unclassified': 1,
            });
          } finally {
            await f.close();
          }
        },
      );
      test(
        'exact name/area search spans the collection with masked snapshot pagination',
        () async {
          const project = 'demo-hucares-step7-search',
              database = 'projects/$project/databases/(default)';
          final client = SosEmulatorClient(project: project),
              owned = <String>[];
          final prefix = 'search-${DateTime.now().microsecondsSinceEpoch}';
          Future<void> seed(String suffix) async {
            final id = '$prefix-$suffix';
            owned.add(id);
            final response = await client.post(
              Uri.parse('http://127.0.0.1:9099/v1/$database/documents:commit'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'writes': [
                  {
                    'update': {
                      'name': '$database/documents/users/$id',
                      'fields': encodeFirestoreFields({
                        'name': prefix,
                        'area': '$prefix-area',
                        'email': 'synthetic@example.invalid',
                        'medicalInfo': 'not-approved',
                        'registeredAt': DateTime.utc(2026, 11, 22),
                      }),
                    },
                    'currentDocument': {'exists': false},
                  },
                ],
              }),
            );
            expect(response.statusCode, 200);
          }

          final users = FirebaseUsersService(
            FirebaseConfig.fromEnvironment({
              'FIREBASE_ENABLED': 'true',
              'FIREBASE_PROJECT_ID': project,
            }),
            FirebaseUsersPolicy({7}),
            FirestoreReadonlyReader(
              SosEmulatorClient(project: project),
              emulator: Uri.parse('http://127.0.0.1:9099'),
            ),
          );
          try {
            await seed('a');
            await seed('b');
            final first = await users.search(7, {
              'keyword': prefix,
              'limit': 1,
            });
            expect(first['searchScope'], 'collection');
            expect(first['nextPageToken'], isNotNull);
            await seed(
              'c',
            ); // Must not enter the continuation of the old snapshot.
            final second = await users.search(7, {
              'keyword': prefix,
              'limit': 1,
              'pageToken': first['nextPageToken'],
            });
            expect(second['readTime'], first['readTime']);
            expect(second['nextPageToken'], null);
            expect(
              ((second['users'] as List).single as Map)['uid'],
              '$prefix-b',
            );
            final current = await users.search(7, {
              'keyword': '$prefix-area',
              'searchField': 'area',
            });
            expect(current['users'], hasLength(3));
            for (final row in current['users'] as List) {
              expect((row as Map).keys.toSet(), {
                'uid',
                'name',
                'area',
                'registeredAt',
              });
            }
            expect(
              (await users.search(7, {'keyword': '$prefix-absent'}))['users'],
              isEmpty,
            );
          } finally {
            for (final id in owned) {
              await client.delete(
                Uri.parse(
                  'http://127.0.0.1:9099/v1/$database/documents/users/$id',
                ),
              );
            }
            users.close();
            client.close();
          }
        },
      );
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] == null
        ? 'Requires local Firestore, never cloud'
        : false,
  );
}
