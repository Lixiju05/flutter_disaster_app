import 'dart:convert';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/services/firebase/community_overview.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';

const db = 'projects/demo-hucares-sos/databases/(default)';
const time = '2026-11-24T00:00:00Z';
http.Response response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
void main() {
  test(
    'enabled single-center role grants all approved business capabilities even with empty legacy grants',
    () async {
      final f = FirebaseAdminFixture()..grants = {};
      final auth = f.auth(singleCenterAdmins: true);
      try {
        final a = await auth.authenticate(f.bearer);
        expect(a.fullBusinessAccess, true);
        expect(a.permissions, containsAll(FirebaseAdminAuth.permissions));
        f.role = 'resident';
        await expectLater(
          auth.authenticate(f.bearer),
          throwsA(isA<FirebaseAdminException>()),
        );
        f.role = 'admin';
        f.roleEnabled = false;
        await expectLater(
          auth.authenticate(f.bearer),
          throwsA(isA<FirebaseAdminException>()),
        );
      } finally {
        auth.close();
      }
    },
  );
  test(
    'user list and detail return approved contact fields, not password or encryption secrets',
    () async {
      final f = FirebaseAdminFixture();
      final auth = f.auth(singleCenterAdmins: true);
      final actor = await auth.authenticate(f.bearer);
      final service = FirebaseUsersService(
        FirebaseConfig.fromEnvironment({
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        }),
        FirebaseUsersPolicy({}),
        FirestoreReadonlyReader(
          MockClient((r) async {
            final sensitive = r.url.path.contains('health_report_sensitive');
            final name = sensitive
                ? '$db/documents/health_report_sensitive/u1'
                : '$db/documents/users/u1';
            final fields = {
              'name': '合成居民',
              'phone': '09XX-00-01',
              'emergencyContactName': '合成家屬',
              'emergencyContactPhone': '09XX-88-01',
              'medicalInfo': '合成過敏史',
              'password': 'must not return',
              'privateKey': 'must not return',
            };
            return response(
              r.url.path.endsWith('/users')
                  ? {
                      'documents': [
                        {'name': name, 'fields': encodeFirestoreFields(fields)},
                      ],
                    }
                  : {'name': name, 'fields': encodeFirestoreFields(fields)},
            );
          }),
        ),
      );
      try {
        final page = await service.list(actor, {});
        final u = (page['users'] as List).single as Map;
        expect(u['phone'], '09XX-00-01');
        expect(u.containsKey('medicalInfo'), false);
        final detail = await service.get(actor, {'uid': 'u1'});
        expect(detail['emergencyContactPhone'], '09XX-88-01');
        expect((detail['rescueHealth'] as Map)['medicalInfo'], '合成過敏史');
        expect(detail.containsKey('password'), false);
        expect(detail.containsKey('privateKey'), false);
      } finally {
        service.close();
        auth.close();
      }
    },
  );
  for (final scenario in ['normal', 'cap', 'permission', 'mismatched_time']) {
    test(
      'global overview snapshot aggregation and bounded join: $scenario',
      () async {
        final requests = <http.Request>[];
        final client = MockClient((r) async {
          requests.add(r);
          expect(r.method, 'POST');
          expect(r.url.host, 'firestore.googleapis.com');
          final b = jsonDecode(r.body) as Map;
          expect(b['readTime'], time);
          if (r.url.path.endsWith(':batchGet'))
            return response([
              for (final name in b['documents'] as List)
                name.endsWith('/r1')
                    ? {
                        'found': {
                          'name': name,
                          'fields': encodeFirestoreFields({
                            'status': 'processing',
                          }),
                        },
                        'readTime': time,
                      }
                    : name.endsWith('/p1')
                    ? {
                        'found': {
                          'name': name,
                          'fields': encodeFirestoreFields({
                            'status': 'received',
                          }),
                        },
                        'readTime': time,
                      }
                    : {'missing': name, 'readTime': time},
            ]);
          final q =
              (b['structuredAggregationQuery'] as Map?)?['structuredQuery'] ??
              b['structuredQuery'];
          final collection = q['from'][0]['collectionId'];
          if (r.url.path.endsWith(':runAggregationQuery')) {
            if (scenario == 'permission' && collection == 'health_reports')
              return response({
                'error': {'status': 'PERMISSION_DENIED'},
              }, 403);
            final where = q['where'];
            final n = collection == 'users'
                ? 18
                : where == null
                ? 4
                : 1;
            return response([
              {
                'result': {
                  'aggregateFields': {
                    'count': {'integerValue': '$n'},
                  },
                },
                'readTime': scenario == 'mismatched_time'
                    ? '2026-11-25T00:00:00Z'
                    : time,
              },
            ]);
          }
          final ids = collection == 'supply_requests'
              ? (scenario == 'cap'
                    ? List.generate(2001, (i) => 'r$i')
                    : ['r1', 'r2'])
              : collection == 'supply_pledges'
              ? ['p1', 'p2']
              : ['h1'];
          return response([
            for (final id in ids)
              {
                'document': {
                  'name': '$db/documents/$collection/$id',
                  'fields': encodeFirestoreFields({
                    'status': collection == 'health_reports' ? '輕傷' : 'pending',
                    'lat': null,
                    'lng': null,
                    'reportTime': null,
                  }),
                },
                'readTime': time,
              },
          ]);
        });
        try {
          final data = await CommunityOverview(
            FirestoreReadonlyReader(client),
            db,
          ).load(time);
          final m = data['metrics'] as Map;
          final errors = data['errors'] as Map;
          if (scenario == 'normal') {
            expect(m['registeredResidents'], 18);
            expect(m['injuredResidents'], 2);
            expect(m['pendingSupplyRequests'], 1);
            expect(m['pendingPledgeReceipts'], 1);
            expect((data['healthCounts'] as Map)['unknown'], 0);
            expect((data['healthCounts'] as Map)['undeclared'], 1);
            expect(data['scope'], 'collection');
            expect((data['healthMap'] as List).single['latitude'], null);
            expect(errors, isEmpty);
            final undeclared = requests
                .where((r) => r.body.contains('未宣告'))
                .toList();
            expect(undeclared, isNotEmpty);
            expect(
              undeclared.every(
                (r) =>
                    r.body.contains('booleanValue') && r.body.contains('sos'),
              ),
              true,
            );
          }
          if (scenario == 'cap') {
            expect(m.containsKey('pendingSupplyRequests'), false);
            expect(errors['supply'], 'DASHBOARD_JOIN_LIMIT');
            expect(m['registeredResidents'], 18);
          }
          if (scenario == 'permission') {
            expect(m.containsKey('injuredResidents'), false);
            expect(errors.containsKey('health'), true);
          }
          if (scenario == 'mismatched_time') {
            expect(m.containsKey('registeredResidents'), false);
            expect(errors['residents'], 'DASHBOARD_SNAPSHOT_MISMATCH');
          }
          expect(requests.every((r) => !r.url.path.contains(':commit')), true);
        } finally {
          client.close();
        }
      },
    );
  }
  for (final mismatch in [false, true]) {
    test(
      'resident overview joins cases by exact UID and preserves independent states; mismatch=$mismatch',
      () async {
        final f = FirebaseAdminFixture();
        final auth = f.auth(singleCenterAdmins: true);
        final actor = await auth.authenticate(f.bearer);
        final service = FirebaseUsersService(
          FirebaseConfig.fromEnvironment({
            'FIREBASE_ENABLED': 'true',
            'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
          }),
          FirebaseUsersPolicy({}),
          FirestoreReadonlyReader(
            MockClient((r) async {
              if (r.method == 'GET') {
                final collection = r.url.path.split('/').reversed.skip(1).first;
                return response({
                  'name': '$db/documents/$collection/u1',
                  'fields': encodeFirestoreFields({
                    'name': '合成居民',
                    'phone': null,
                    'status': '重傷',
                    'sos': true,
                  }),
                });
              }
              final b = jsonDecode(r.body) as Map;
              if (r.url.path.endsWith(':batchGet') &&
                  (b['documents'] as List).single.toString().contains(
                    '/health_reports/',
                  ))
                return response([
                  {
                    'found': {
                      'name': '$db/documents/health_reports/u1',
                      'fields': encodeFirestoreFields({
                        'status': '重傷',
                        'sos': true,
                      }),
                    },
                    'readTime': time,
                  },
                ]);
              if (r.url.path.endsWith(':batchGet'))
                return response([
                  {
                    'found': {
                      'name': '$db/documents/supply_request_handling/r1',
                      'fields': encodeFirestoreFields({'status': 'processing'}),
                    },
                    'readTime': time,
                  },
                ]);
              final collection =
                  b['structuredQuery']['from'][0]['collectionId'];
              final supply = collection == 'supply_requests';
              return response([
                {
                  'document': {
                    'name':
                        '$db/documents/$collection/${supply ? 'r1' : 'event-a'}',
                    'fields': encodeFirestoreFields(
                      supply
                          ? {
                              'userId': 'u1',
                              'itemName': '合成飲水',
                              'quantity': 2,
                              'unit': '瓶',
                              'status': 'pending',
                            }
                          : {
                              'reporterUid': mismatch ? 'other' : 'u1',
                              'sosEventId': 'untrusted-inner-id',
                              'documentId': 'spoofed-field-id',
                              'resident': {'state': 'withdrawn'},
                              'handling': {'status': 'processing'},
                            },
                    ),
                  },
                  'readTime': time,
                },
              ]);
            }),
          ),
        );
        try {
          if (mismatch) {
            await expectLater(
              service.get(actor, {'uid': 'u1', 'includeCases': true}),
              throwsA(
                isA<FirebaseConnectionException>().having(
                  (e) => e.code,
                  'code',
                  'RESIDENT_IDENTITY_MISMATCH',
                ),
              ),
            );
          } else {
            final result = await service.get(actor, {
              'uid': 'u1',
              'includeCases': true,
            });
            expect(result['phone'], null);
            final summary = result['residentSummary'] as Map;
            expect(
              (summary['sosEvents'] as List).single['sosEventId'],
              'event-a',
            );
            expect(
              (summary['sosEvents'] as List).single['residentState'],
              'withdrawn',
            );
            expect(
              (summary['supplyRequests'] as List).single['handlingStatus'],
              'processing',
            );
            expect((summary['health'] as Map)['status'], '重傷');
          }
        } finally {
          service.close();
          auth.close();
        }
      },
    );
  }
}
