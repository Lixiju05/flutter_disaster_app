import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/sos/sos_bootstrap.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';

const project = 'demo-hucares-sos';
const reader = 'hucares-firestore-reader@$project.iam.gserviceaccount.com';
const writer = 'hucares-firestore-writer@$project.iam.gserviceaccount.com';
Matcher authCode(String code) =>
    isA<FirestoreAuthException>().having((e) => e.code, 'code', code);
Map<String, dynamic> userSource() => {
  'type': 'authorized_user',
  'client_id': 'synthetic.apps.googleusercontent.com',
  'client_secret': 'synthetic-client-secret',
  'refresh_token': 'synthetic-refresh-token',
};
Map<String, dynamic> readerSource() => {
  'type': 'impersonated_service_account',
  'service_account_impersonation_url':
      'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/$reader:generateAccessToken',
  'source_credentials': userSource(),
};
Map<String, String> settings() => {
  'FIRESTORE_WRITER_ENABLED': 'true',
  'FIRESTORE_PROJECT_ID': project,
  'FIRESTORE_DATABASE_ID': '(default)',
  'FIRESTORE_READER_SERVICE_ACCOUNT': reader,
  'FIRESTORE_WRITER_SERVICE_ACCOUNT': writer,
  'FIRESTORE_WRITER_SOURCE_ADC': r'C:\synthetic\writer-source.json',
  'FIRESTORE_READER_ADC_FILE': r'C:\synthetic\reader-adc.json',
  'FIREBASE_PROJECT_ID': project,
  'FIREBASE_DATABASE_ID': '(default)',
  'FIREBASE_READ_ONLY': 'true',
};

void main() {
  late List<http.Request> authRequests, resourceRequests;
  late Map<String, dynamic> writerCredential, readerCredential;
  var loaderCalls = 0;
  var denied = false;
  var expireFirst = false;
  var mintCount = 0;
  FirestoreClientFactory factory([Map<String, String>? env]) =>
      FirestoreClientFactory(
        environment: env ?? settings(),
        projectId: project,
        databaseId: '(default)',
        credentialLoader: (path) async {
          loaderCalls++;
          return path.contains('reader') ? readerCredential : writerCredential;
        },
        authTransportFactory: () => MockClient((r) async {
          authRequests.add(r);
          expect(r.url.scheme, 'https');
          expect(r.followRedirects, false);
          if (r.url.host == 'oauth2.googleapis.com') {
            expect(r.body, isNot(contains('private_key')));
            return http.Response(
              jsonEncode({
                'access_token': 'synthetic-source-token',
                'expires_in': 3600,
                'token_type': 'Bearer',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          expect(r.url.host, 'iamcredentials.googleapis.com');
          expect(r.headers['authorization'], 'Bearer synthetic-source-token');
          expect(jsonDecode(r.body)['scope'], [
            'https://www.googleapis.com/auth/datastore',
          ]);
          expect(jsonDecode(r.body)['lifetime'], '3600s');
          if (denied) {
            return http.Response(
              '{"error":{"message":"PRIVATE_RESPONSE_MUST_NOT_LEAK"}}',
              403,
              headers: {'content-type': 'application/json'},
            );
          }
          mintCount++;
          final identity = r.url.pathSegments.last.startsWith(writer)
              ? 'writer'
              : 'reader';
          return http.Response(
            jsonEncode({
              'accessToken': 'synthetic-$identity-token',
              'expireTime': DateTime.now()
                  .toUtc()
                  .add(
                    Duration(
                      seconds: expireFirst && mintCount == 1 ? -60 : 3600,
                    ),
                  )
                  .toIso8601String(),
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
        resourceTransportFactory: () => MockClient((r) async {
          resourceRequests.add(r);
          expect(r.followRedirects, false);
          return http.Response('{}', 200);
        }),
      );
  setUp(() {
    authRequests = [];
    resourceRequests = [];
    loaderCalls = 0;
    denied = false;
    expireFirst = false;
    mintCount = 0;
    writerCredential = userSource();
    readerCredential = readerSource();
  });
  final uri = Uri.parse(
    'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents:runQuery',
  );
  test('disabled writer reads no ADC and makes zero connections', () async {
    final f = factory({...settings(), 'FIRESTORE_WRITER_ENABLED': 'false'});
    await expectLater(
      f.createWriter(),
      throwsA(authCode('FIRESTORE_WRITER_DISABLED')),
    );
    expect(loaderCalls, 0);
    expect(authRequests, isEmpty);
    expect(resourceRequests, isEmpty);
  });
  test(
    'writer uses explicit user source and IAM impersonation, never source token for data',
    () async {
      final client = await factory().createWriter();
      try {
        expect(client.serviceAccount, writer);
        expect(client.writer, true);
        await client.post(uri, body: '{}');
        await client.get(
          Uri.parse(
            'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents/sos_events/synthetic',
          ),
        );
        expect(mintCount, 1);
        expect(authRequests.length, 2);
        expect(
          resourceRequests.every(
            (r) =>
                r.headers['authorization'] == 'Bearer synthetic-writer-token',
          ),
          true,
        );
      } finally {
        client.close();
        client.close();
      }
    },
  );
  test(
    'reader and writer credentials remain distinct; reader blocks writes locally',
    () async {
      final f = factory();
      final r = await f.createReader(), w = await f.createWriter();
      try {
        expect(r.writer, false);
        expect(r.serviceAccount, reader);
        await r.post(uri, body: '{}');
        await w.post(uri, body: '{}');
        expect(
          resourceRequests[0].headers['authorization'],
          'Bearer synthetic-reader-token',
        );
        expect(
          resourceRequests[1].headers['authorization'],
          'Bearer synthetic-writer-token',
        );
        await r.post(
          uri.replace(
            path: uri.path.replaceAll(':runQuery', ':runAggregationQuery'),
          ),
          body: '{}',
        );
        expect(
          resourceRequests.last.headers['authorization'],
          'Bearer synthetic-reader-token',
        );
        expect(r.writer, false);
        final count = resourceRequests.length;
        for (final method in ['POST', 'PATCH', 'DELETE']) {
          await expectLater(
            r.send(
              http.Request(
                method,
                uri.replace(path: uri.path.replaceAll(':runQuery', ':commit')),
              ),
            ),
            throwsA(authCode('FIRESTORE_READER_WRITE_REJECTED')),
          );
        }
        expect(resourceRequests.length, count);
      } finally {
        r.close();
        w.close();
      }
    },
  );
  test(
    'expired impersonated token refreshes through IAM with same writer identity',
    () async {
      expireFirst = true;
      final client = await factory().createWriter();
      try {
        await client.post(uri, body: '{}');
        expect(mintCount, 2);
        expect(
          resourceRequests.single.headers['authorization'],
          'Bearer synthetic-writer-token',
        );
      } finally {
        client.close();
      }
    },
  );
  test(
    'wrong project/database/account/reader-writer collision fail before ADC or network',
    () {
      for (final env in [
        {...settings(), 'FIRESTORE_PROJECT_ID': 'other-project'},
        {...settings(), 'FIREBASE_PROJECT_ID': 'other-project'},
        {...settings(), 'FIREBASE_DATABASE_ID': 'otherdb'},
        {...settings(), 'FIRESTORE_DATABASE_ID': 'otherdb'},
        {
          ...settings(),
          'FIRESTORE_WRITER_SERVICE_ACCOUNT':
              'writer@other-project.iam.gserviceaccount.com',
        },
        {...settings(), 'FIRESTORE_WRITER_SERVICE_ACCOUNT': reader},
        {...settings(), 'FIRESTORE_WRITER_SOURCE_ADC': 'relative.json'},
        {...settings(), 'FIRESTORE_WRITER_ENABLED': 'TRUE'},
        {...settings()}..remove('FIRESTORE_PROJECT_ID'),
        {...settings()}..remove('FIRESTORE_WRITER_SERVICE_ACCOUNT'),
      ]) {
        expect(() => factory(env), throwsA(isA<FirestoreAuthException>()));
      }
      expect(loaderCalls, 0);
      expect(authRequests, isEmpty);
    },
  );
  test(
    'reader ADC, service-account keys and nested identity cannot be writer sources',
    () async {
      for (final credential in [
        readerSource(),
        {'type': 'service_account', 'private_key': 'SYNTHETIC_NOT_A_KEY'},
        {...userSource(), 'private_key': 'SYNTHETIC_NOT_A_KEY'},
        {...userSource(), 'source_credentials': userSource()},
      ]) {
        writerCredential = credential;
        await expectLater(
          factory().createWriter(),
          throwsA(authCode('FIRESTORE_SOURCE_IDENTITY_FORBIDDEN')),
        );
      }
      expect(authRequests, isEmpty);
    },
  );
  test(
    'quota project mismatch and malformed source rejected without connections',
    () async {
      writerCredential = {...userSource(), 'quota_project_id': 'other-project'};
      await expectLater(
        factory().createWriter(),
        throwsA(authCode('FIRESTORE_AUTH_PROJECT_MISMATCH')),
      );
      writerCredential = {...userSource()}..remove('refresh_token');
      await expectLater(
        factory().createWriter(),
        throwsA(authCode('FIRESTORE_SOURCE_CREDENTIALS_INVALID')),
      );
      expect(authRequests, isEmpty);
    },
  );
  test(
    'reader target must match its ADC and cannot be writer identity',
    () async {
      readerCredential = {
        ...readerSource(),
        'service_account_impersonation_url':
            'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/$writer:generateAccessToken',
      };
      await expectLater(
        factory().createReader(),
        throwsA(authCode('FIRESTORE_READER_IDENTITY_INVALID')),
      );
      readerCredential = userSource();
      await expectLater(
        factory().createReader(),
        throwsA(authCode('FIRESTORE_READER_IDENTITY_INVALID')),
      );
      expect(authRequests, isEmpty);
    },
  );
  test(
    'missing source path and unreadable file return fixed errors, no secret data',
    () async {
      final env = {
        ...settings(),
        'FIRESTORE_WRITER_SOURCE_ADC': r'C:\synthetic\does-not-exist.json',
      };
      final f = FirestoreClientFactory(
        environment: env,
        projectId: project,
        databaseId: '(default)',
      );
      await expectLater(
        f.createWriter(),
        throwsA(authCode('FIRESTORE_CREDENTIAL_SOURCE_UNAVAILABLE')),
      );
    },
  );
  test(
    'IAM denial is explicit and upstream sensitive content is redacted',
    () async {
      denied = true;
      try {
        await factory().createWriter();
        fail('must reject');
      } on FirestoreAuthException catch (e) {
        expect(e.code, 'FIRESTORE_IMPERSONATION_DENIED');
        expect(e.toString(), isNot(contains('PRIVATE_RESPONSE')));
      }
      expect(resourceRequests, isEmpty);
    },
  );
  test(
    'authentication timeout is bounded and exposes no upstream content',
    () async {
      final f = FirestoreClientFactory(
        environment: settings(),
        projectId: project,
        databaseId: '(default)',
        credentialLoader: (_) async => userSource(),
        authTransportFactory: () => MockClient((_) async {
          throw TimeoutException('PRIVATE_RESPONSE_MUST_NOT_LEAK');
        }),
        resourceTransportFactory: () => MockClient((r) async {
          resourceRequests.add(r);
          return http.Response('{}', 200);
        }),
      );
      await expectLater(
        f.createWriter(),
        throwsA(authCode('FIRESTORE_AUTH_TIMEOUT')),
      );
      expect(resourceRequests, isEmpty);
    },
  );
  test('resource client pins project, database, HTTPS host, port and path', () async {
    final client = await factory().createWriter();
    try {
      for (final url in [
        'https://example.com/v1/projects/$project/databases/(default)/documents',
        'http://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents',
        'https://firestore.googleapis.com:8443/v1/projects/$project/databases/(default)/documents',
        'https://firestore.googleapis.com/v1/projects/other-project/databases/(default)/documents',
        'https://firestore.googleapis.com/v1/projects/$project/databases/otherdb/documents',
        'https://firestore.googleapis.com/v1/projects/$project/databases/(default)/documents/../escape',
      ]) {
        await expectLater(
          client.get(Uri.parse(url)),
          throwsA(authCode('FIRESTORE_RESOURCE_SCOPE_REJECTED')),
        );
      }
      expect(resourceRequests, isEmpty);
    } finally {
      client.close();
    }
    await expectLater(
      client.get(uri),
      throwsA(authCode('FIRESTORE_CLIENT_CLOSED')),
    );
  });
  test(
    'SOS bootstrap can use shared writer without enabling or changing reader configuration',
    () async {
      final env = {
        ...settings(),
        'SOS_ENABLED': 'true',
        'SOS_WRITES_ENABLED': 'true',
        'SOS_FIREBASE_PROJECT_ID': project,
        'SOS_FIREBASE_DATABASE_ID': '(default)',
        'SOS_SCOPE': 'project',
        'SOS_ADMIN_IDS': '7',
      };
      final service = await createSosEventService(
        environment: env,
        sessions: AdminSessionStore(),
        adminExists: (_) async => true,
        firestoreClientFactory: factory(),
      );
      try {
        expect(
          ((service!.store as FirestoreSosEventStore).client
                  as FirestoreIdentityClient)
              .serviceAccount,
          writer,
        );
        expect(env['FIREBASE_READ_ONLY'], 'true');
        expect(service.readsEnabled, false);
      } finally {
        service?.close();
      }
    },
  );
}
