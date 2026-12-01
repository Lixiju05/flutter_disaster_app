import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_business_check.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';

// Test-only bridge: staging HTTPS requests NEVER leave this test process.
// Real Firestore transactions run solely in an isolated demo namespace.
class _LocalBridge extends http.BaseClient {
  static const project = 'demo-hucares-staging-entry';
  static const db = 'projects/$project/databases/(default)';
  final inner = SosEmulatorClient(project: project);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request ||
        request.url.scheme != 'https' ||
        request.url.host != 'firestore.googleapis.com' ||
        !request.url.path.startsWith('/v1/${StagingConfig.db}')) {
      throw StateError('No live network permitted');
    }
    final local =
        http.Request(
            request.method,
            Uri.parse('http://127.0.0.1:9099').replace(
              path: request.url.path.replaceAll(StagingConfig.db, db),
              query: request.url.hasQuery ? request.url.query : null,
            ),
          )
          ..headers.addAll(request.headers)
          ..body = request.body.replaceAll(StagingConfig.db, db);
    local.headers.remove('authorization');
    final response = await http.Response.fromStream(await inner.send(local));
    final bytes = utf8.encode(
      utf8.decode(response.bodyBytes).replaceAll(db, StagingConfig.db),
    );
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      headers: {'content-type': 'application/json'},
    );
  }

  @override
  void close() => inner.close();
}

void main() {
  test(
    'complete staging runner, manifest and exact cleanup use only local transactions; Auth is Mock',
    () async {
      if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099') {
        throw StateError('Explicit local emulator required');
      }
      final m = StagingManifest.fresh();
      final uid = '${m.runId}-resident', profile = 'users/${m.runId}-resident';
      final reader = StagingTransport(
        _LocalBridge(),
        m,
        sharedReads: {profile},
      );
      final writer = StagingTransport(
        _LocalBridge(),
        m,
        sharedReads: {profile},
      );
      final operator = _LocalBridge();
      final fixture = FirebaseAdminFixture();
      final token = fixture.token(
        content: fixture.claims({
          'aud': StagingConfig.project,
          'iss': 'https://securetoken.google.com/${StagingConfig.project}',
        }),
      );
      final auth = FirebaseAdminAuth(
        project: StagingConfig.project,
        database: StagingConfig.database,
        apiKey: 'synthetic',
        client: fixture.authClient(),
        clock: () => FirebaseAdminFixture.now,
        roles: FirestoreReadonlyReader(
          MockClient(
            (_) async => http.Response(
              jsonEncode({
                'name':
                    '${StagingConfig.db}/documents/admin_roles/${FirebaseAdminFixture.uid}',
                'fields': encodeFirestoreFields({
                  'schemaVersion': 1,
                  'role': 'admin',
                  'enabled': true,
                  'permissions': FirebaseAdminAuth.permissions.toList(),
                }),
              }),
              200,
            ),
          ),
        ),
      );
      final dir = await Directory.systemTemp.createTemp(
        'hucares_staging_runner_',
      );
      final path = '${dir.path}/manifest.json';
      try {
        final seeded = await operator.post(
          stagingUri('/documents:commit'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name': '${StagingConfig.db}/documents/$profile',
                  'fields': encodeFirestoreFields({
                    'name': 'Synthetic local resident',
                  }),
                },
                'currentDocument': {'exists': false},
              },
            ],
          }),
        );
        expect(seeded.statusCode, 200);
        final runner = StagingBusinessCheck(
          m,
          reader,
          writer,
          auth,
          'Bearer $token',
          uid,
          checkpoint: () => m.save(path),
        );
        final result = await runner.run();
        expect(result['status'], 'passed');
        expect(result['stockQty'], 6);
        expect(m.state, 'passed');
        expect(m.created, hasLength(10));
        expect(
          result['handlingCompletion'],
          'not_verified_requires_issuance_manifest',
        );
        final stored = StagingManifest.fromJson(
          jsonDecode(File(path).readAsStringSync()) as Map,
        );
        expect(stored.created, m.created);
        expect(writer.writes, lessThanOrEqualTo(80));
        final cleanup = StagingTransport(_LocalBridge(), stored, cleanup: true);
        try {
          final cleaned = await stagingCleanup(cleanup, stored, stored.runId);
          expect(cleaned['documents'], 10);
          expect(await stagingGet(reader, profile), isNotNull);
        } finally {
          cleanup.close();
        }
      } finally {
        // Only this test's prefixed data, never a database clear.
        for (final item in [...m.paths, profile]) {
          await operator.delete(stagingUri('/documents/$item'));
        }
        auth.close();
        reader.close();
        writer.close();
        operator.close();
        await dir.delete(recursive: true);
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] == null
        ? 'Local emulator only, no cloud verification'
        : false,
  );
}
