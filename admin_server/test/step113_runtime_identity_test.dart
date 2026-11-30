import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';

const project = 'hucares-staging';
const reader = 'hucares-test-reader@$project.iam.gserviceaccount.com';
const writer = 'hucares-test-writer@$project.iam.gserviceaccount.com';
const runtime = 'hucares-admin-runtime@$project.iam.gserviceaccount.com';
Map<String, String> runtimeEnv() => {
  'FIREBASE_PROJECT_ID': project,
  'FIREBASE_DATABASE_ID': '(default)',
  'DEPLOYMENT_CREDENTIAL_MODE': 'metadata',
  'DEPLOYMENT_CONTAINER': 'true',
  'K_SERVICE': 'synthetic-cloudrun',
  'FIRESTORE_RUNTIME_SERVICE_ACCOUNT': runtime,
  'FIRESTORE_READER_SERVICE_ACCOUNT': reader,
  'FIRESTORE_WRITER_SERVICE_ACCOUNT': writer,
  'DEPLOYMENT_WRITER_ENABLED': 'true',
};
void main() {
  int loads = 0, metadata = 0, resources = 0;
  final targets = <String>[], tokens = <String>[];
  String actualProject = project, actualRuntime = runtime;
  bool deny = false;
  FirestoreClientFactory factory([Map<String, String>? settings]) =>
      FirestoreClientFactory(
        environment: settings ?? runtimeEnv(),
        projectId: project,
        databaseId: '(default)',
        credentialLoader: (_) async {
          loads++;
          throw StateError('Local ADC must never load');
        },
        authTransportFactory: () => MockClient((r) async {
          if (r.url.host == 'metadata.google.internal') {
            metadata++;
            expect(r.headers['Metadata-Flavor'], 'Google');
            final body = r.url.path.endsWith('project-id')
                ? actualProject
                : r.url.path.endsWith('/email')
                ? actualRuntime
                : r.url.path.endsWith('/scopes')
                ? 'https://www.googleapis.com/auth/cloud-platform'
                : jsonEncode({
                    'access_token': 'synthetic-runtime',
                    'expires_in': 3600,
                    'token_type': 'Bearer',
                  });
            return http.Response(
              body,
              200,
              headers: {
                'Metadata-Flavor': 'Google',
                'content-type': 'application/json',
              },
            );
          }
          targets.add(Uri.decodeComponent(r.url.path));
          if (deny)
            return http.Response('{"error":{"message":"MUST_NOT_LEAK"}}', 403);
          return http.Response(
            jsonEncode({
              'accessToken': Uri.decodeComponent(r.url.path).contains(reader)
                  ? 'synthetic-reader'
                  : 'synthetic-writer',
              'expireTime': DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 1))
                  .toIso8601String(),
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
        resourceTransportFactory: () => MockClient((r) async {
          resources++;
          tokens.add(
            r.headers["Authorization"] ?? r.headers["authorization"] ?? "",
          );
          return http.Response('{}', 200);
        }),
      );
  setUp(() {
    loads = metadata = resources = 0;
    targets.clear();
    tokens.clear();
    actualProject = project;
    actualRuntime = runtime;
    deny = false;
  });
  test(
    'metadata verifies actual project/SA then independently impersonates reader/writer',
    () async {
      final f = factory();
      final a = await f.createRuntimeReader(),
          b = await f.createRuntimeWriter();
      try {
        expect(a.serviceAccount, reader);
        expect(b.serviceAccount, writer);
        expect(a.writer, false);
        expect(b.writer, true);
        expect(loads, 0);
        final doc = Uri.parse(
          'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents/users/synthetic',
        );
        await a.get(doc);
        await b.get(doc);
        expect(tokens, ['Bearer synthetic-reader', 'Bearer synthetic-writer']);
        expect(targets.any((s) => s.contains(reader)), true);
        expect(targets.any((s) => s.contains(writer)), true);
      } finally {
        a.close();
        b.close();
      }
    },
  );
  test(
    'wrong metadata project or attached account rejected before impersonation',
    () async {
      actualProject = 'bitchat-android-disaster-app';
      await expectLater(
        factory().createRuntimeReader(),
        throwsA(isA<FirestoreAuthException>()),
      );
      expect(targets, isEmpty);
      actualProject = project;
      actualRuntime = reader;
      await expectLater(
        factory().createRuntimeReader(),
        throwsA(isA<FirestoreAuthException>()),
      );
      expect(targets, isEmpty);
      expect(loads, 0);
    },
  );
  test(
    'forbidden ADC/metadata override/source identity/disabled writer are local rejects',
    () async {
      for (final extra in [
        {'GOOGLE_APPLICATION_CREDENTIALS': '/adc.json'},
        {'GCE_METADATA_HOST': 'evil'},
        {'FIRESTORE_RUNTIME_SERVICE_ACCOUNT': reader},
        {'K_SERVICE': ''},
      ]) {
        await expectLater(
          factory({...runtimeEnv(), ...extra}).createRuntimeReader(),
          throwsA(isA<FirestoreAuthException>()),
        );
      }
      await expectLater(
        factory({
          ...runtimeEnv(),
          'DEPLOYMENT_WRITER_ENABLED': 'false',
        }).createRuntimeWriter(),
        throwsA(isA<FirestoreAuthException>()),
      );
      await expectLater(
        factory({
          ...runtimeEnv(),
          'FIRESTORE_WRITER_SERVICE_ACCOUNT':
              'other-reader@$project.iam.gserviceaccount.com',
        }).createRuntimeWriter(),
        throwsA(isA<FirestoreAuthException>()),
      );
      expect(metadata, 0);
      expect(loads, 0);
    },
  );
  test(
    'reader cannot write and cannot access other project before transport',
    () async {
      final c = await factory().createRuntimeReader();
      try {
        for (final r in [
          http.Request(
            'POST',
            Uri.parse(
              'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:commit',
            ),
          )..body = '{"writes":[]}',
          http.Request(
            'GET',
            Uri.parse(
              'https://firestore.googleapis.com/v1/projects/bitchat-android-disaster-app/databases/(default)/documents/users/x',
            ),
          ),
        ]) {
          await expectLater(c.send(r), throwsA(isA<FirestoreAuthException>()));
        }
        expect(resources, 0);
      } finally {
        c.close();
      }
    },
  );
  test(
    'writer refuses Notice, deletion, foreign body resources but allows business commit',
    () async {
      final c = await factory().createRuntimeWriter();
      try {
        Future<http.Response> commit(
          String path, {
          bool remove = false,
        }) => c.post(
          Uri.parse(
            'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:commit',
          ),
          body: jsonEncode({
            'writes': [
              remove
                  ? {
                      'delete':
                          'projects/$project/databases/(default)/documents/$path',
                    }
                  : {
                      'update': {
                        'name':
                            'projects/$project/databases/(default)/documents/$path',
                        'fields': {},
                      },
                      'currentDocument': {'exists': false},
                    },
            ],
          }),
        );
        for (final p in [
          'admin_notices/id',
          'admin_notice_records/id',
          'admins/user',
          'users/resident',
        ]) {
          await expectLater(commit(p), throwsA(isA<FirestoreAuthException>()));
        }
        await expectLater(
          commit('supply_operations/id', remove: true),
          throwsA(isA<FirestoreAuthException>()),
        );
        await expectLater(
          c.patch(
            Uri.parse(
              'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents/supply_items/id',
            ),
            body: '{}',
          ),
          throwsA(isA<FirestoreAuthException>()),
        );
        await expectLater(
          c.post(
            Uri.parse(
              'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:batchWrite',
            ),
            body: '{}',
          ),
          throwsA(isA<FirestoreAuthException>()),
        );
        await expectLater(
          c.post(
            Uri.parse(
              'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:commit',
            ),
            body: jsonEncode({
              'writes': [
                {
                  'update': {
                    'name':
                        'projects/other-project/databases/(default)/documents/supply_operations/id',
                    'fields': {},
                  },
                },
              ],
            }),
          ),
          throwsA(isA<FirestoreAuthException>()),
        );
        expect(resources, 0);
        expect((await commit('supply_operations/valid')).statusCode, 200);
        expect(resources, 1);
      } finally {
        c.close();
      }
    },
  );
  test(
    'missing impersonation IAM yields safe code without raw upstream details',
    () async {
      deny = true;
      try {
        await factory().createRuntimeReader();
        fail('Must deny');
      } catch (e) {
        expect(e, isA<FirestoreAuthException>());
        expect(e.toString().contains('MUST_NOT_LEAK'), false);
      }
      expect(loads, 0);
    },
  );
}
