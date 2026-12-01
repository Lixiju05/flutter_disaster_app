import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_business_check.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';

Map<String, dynamic> stagingAdc(String target) => {
  'type': 'impersonated_service_account',
  'service_account_impersonation_url':
      'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/$target:generateAccessToken',
  'quota_project_id': 'hucares-staging',
  'source_credentials': {
    'type': 'authorized_user',
    'client_id': 'synthetic-client',
    'client_secret': 'synthetic-secret',
    'refresh_token': 'synthetic-refresh',
    'quota_project_id': 'hucares-staging',
  },
};
Map<String, String> stagingEnvironment() => {
  'STAGING_APPROVED_PROJECT': 'hucares-staging',
  'STAGING_DATABASE_ID': '(default)',
  'STAGING_READER_SERVICE_ACCOUNT': StagingConfig.reader,
  'STAGING_WRITER_SERVICE_ACCOUNT': StagingConfig.writer,
  'STAGING_READER_ADC': r'C:\synthetic\reader.json',
  'STAGING_WRITER_ADC': r'C:\synthetic\writer.json',
};
Matcher stageCode(String code) =>
    isA<StagingFailure>().having((e) => e.code, 'code', code);
void main() {
  test(
    'Rules probes permit only fixed protected-field masks, not OAuth commits',
    () async {
      final m = StagingManifest.fresh();
      var calls = 0;
      final c = StagingTransport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 403);
        }),
        m,
        rulesProbe: true,
      );
      final uri = stagingUri('/documents/supply_items/${m.item}');
      try {
        await expectLater(
          c.patch(
            uri.replace(queryParameters: {'updateMask.fieldPaths': 'name'}),
            body: '{}',
          ),
          throwsA(isA<StagingFailure>()),
        );
        await expectLater(
          c.patch(
            uri.replace(
              queryParameters: {
                'updateMask.fieldPaths': ['name', 'inventoryQty'],
              },
            ),
            body: '{}',
          ),
          throwsA(isA<StagingFailure>()),
        );
        expect(calls, 0);
        expect(
          (await c.patch(
            uri.replace(
              queryParameters: {'updateMask.fieldPaths': 'inventoryQty'},
            ),
            body: '{}',
          )).statusCode,
          403,
        );
        await expectLater(
          c.post(stagingUri('/documents:commit'), body: '{"writes":[]}'),
          throwsA(isA<StagingFailure>()),
        );
        expect(calls, 1);
      } finally {
        c.close();
      }
    },
  );
  test(
    'unexpected reader IAM success is a failure recorded for manual cleanup',
    () async {
      final m = StagingManifest.fresh();
      var created = false;
      final c = MockClient((r) async {
        if (r.method == 'POST') {
          created = true;
          return http.Response('{}', 200);
        }
        if (!created) return http.Response('{}', 404);
        return http.Response(
          jsonEncode({
            'name':
                '${StagingConfig.db}/documents/supply_operations/${m.runId}-reader-denial',
            'fields': {},
            'updateTime': '2026-01-01T00:00:00Z',
          }),
          200,
        );
      });
      try {
        await expectLater(
          stagingReaderDenial(c, m),
          throwsA(stageCode('STAGING_READER_UNEXPECTED_WRITE_ACCESS')),
        );
        expect(m.state, 'failed');
        expect(m.created, hasLength(1));
      } finally {
        c.close();
      }
    },
  );
  test(
    'missing opt-in, production, unknown database/account, emulators fail before loading credentials',
    () {
      var loads = 0;
      final env = stagingEnvironment();
      for (final bad in [
        <String, String>{},
        {...env, 'STAGING_APPROVED_PROJECT': 'bitchat-android-disaster-app'},
        {...env, 'FIREBASE_PROJECT_ID': 'bitchat-android-disaster-app'},
        {...env, 'STAGING_DATABASE_ID': 'other'},
        {...env, 'STAGING_WRITER_SERVICE_ACCOUNT': StagingConfig.reader},
        {...env, 'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099'},
        {...env, 'FIREBASE_READ_ONLY': 'false'},
        {...env, 'NOTIFICATIONS_ENABLED': 'true'},
      ]) {
        expect(
          () => StagingConfig.load(
            bad,
            loader: (_) {
              loads++;
              return {};
            },
          ),
          throwsA(stageCode('STAGING_CONFIGURATION_REJECTED')),
        );
      }
      expect(loads, 0);
    },
  );
  test(
    'both exact impersonation targets, source type, quota and no keys are mandatory',
    () {
      for (final variant in [
        'formal',
        'swapped',
        'key',
        'quota',
        'nested',
        'delegates',
      ]) {
        expect(
          () => StagingConfig.load(
            stagingEnvironment(),
            loader: (path) {
              final data = stagingAdc(
                path.contains('reader')
                    ? StagingConfig.reader
                    : StagingConfig.writer,
              );
              if (path.contains('writer')) {
                switch (variant) {
                  case 'formal':
                    data['service_account_impersonation_url'] =
                        'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/writer@bitchat-android-disaster-app.iam.gserviceaccount.com:generateAccessToken';
                  case 'swapped':
                    data['service_account_impersonation_url'] = stagingAdc(
                      StagingConfig.reader,
                    )['service_account_impersonation_url'];
                  case 'key':
                    data['private_key'] = 'SYNTHETIC_NOT_A_KEY';
                  case 'quota':
                    data['quota_project_id'] = 'other-project';
                  case 'nested':
                    (data['source_credentials'] as Map)['type'] =
                        'impersonated_service_account';
                  case 'delegates':
                    data['delegates'] = ['unapproved'];
                }
              }
              return data;
            },
          ),
          throwsA(stageCode('STAGING_CREDENTIAL_TARGET_REJECTED')),
        );
      }
    },
  );
  test(
    'credential snapshots cannot be swapped after preflight and do not alter global mode',
    () {
      final env = stagingEnvironment()..['FIREBASE_READ_ONLY'] = 'true';
      final source = stagingAdc(StagingConfig.writer);
      final c = StagingConfig.load(
        env,
        loader: (path) =>
            path.contains('reader') ? stagingAdc(StagingConfig.reader) : source,
      );
      source['service_account_impersonation_url'] = 'changed';
      expect(
        c.writerCredentials['service_account_impersonation_url'],
        contains(StagingConfig.writer),
      );
      expect(env['FIRESTORE_WRITER_ENABLED'], null);
      expect(env['FIREBASE_READ_ONLY'], 'true');
      final noQuota = stagingAdc(StagingConfig.writer)
        ..remove('quota_project_id');
      (noQuota['source_credentials'] as Map).remove('quota_project_id');
      final normalized = StagingConfig.load(
        env,
        loader: (path) => path.contains('reader')
            ? stagingAdc(StagingConfig.reader)
            : noQuota,
      );
      expect(
        (normalized.writerCredentials['source_credentials']
            as Map)['quota_project_id'],
        'hucares-staging',
      );
      expect(
        (noQuota['source_credentials'] as Map).containsKey('quota_project_id'),
        false,
      );
    },
  );
  test('manifest rejects foreign project, paths and injected IDs', () {
    final m = StagingManifest.fresh();
    expect(m.paths.length, lessThanOrEqualTo(16));
    final raw = m.toJson();
    expect(
      () => StagingManifest.fromJson({...raw, 'project': 'other'}),
      throwsA(stageCode('STAGING_MANIFEST_REJECTED')),
    );
    expect(
      () => StagingManifest.fromJson({
        ...raw,
        'created': {'users/other': '2026-01-01T00:00:00Z'},
      }),
      throwsA(stageCode('STAGING_MANIFEST_REJECTED')),
    );
    expect(
      () => StagingManifest.fromJson({...raw, 'runId': '../foreign'}),
      throwsA(stageCode('STAGING_MANIFEST_REJECTED')),
    );
  });
  test(
    'scope denies unknown hosts/projects/collections, collection scans and delete with zero network',
    () async {
      final m = StagingManifest.fresh();
      var calls = 0;
      final c = StagingTransport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
        m,
      );
      try {
        for (final uri in [
          Uri.parse('http://firestore.googleapis.com/v1/${StagingConfig.db}'),
          Uri.parse('https://example.invalid/'),
          Uri.parse(
            'https://firestore.googleapis.com/v1/projects/bitchat-android-disaster-app/databases/(default)',
          ),
          stagingUri('/documents/sos_events'),
          stagingUri('/documents/users/other'),
        ]) {
          await expectLater(c.get(uri), throwsA(isA<StagingFailure>()));
        }
        await expectLater(
          c.delete(stagingUri('/documents/sos_events/${m.event}')),
          throwsA(isA<StagingFailure>()),
        );
        expect(calls, 0);
      } finally {
        c.close();
      }
    },
  );
  test(
    'mixed batch, oversized batch and shared-profile writes are refused atomically before network',
    () async {
      final m = StagingManifest.fresh();
      var calls = 0;
      final c = StagingTransport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
        m,
        sharedReads: {'users/synthetic'},
      );
      final own = {
        'update': {
          'name': '${StagingConfig.db}/documents/supply_items/${m.item}',
          'fields': {},
        },
      };
      try {
        for (final writes in [
          [
            own,
            {
              'update': {
                'name': '${StagingConfig.db}/documents/users/synthetic',
                'fields': {},
              },
            },
          ],
          List.filled(17, own),
        ]) {
          await expectLater(
            c.post(
              stagingUri('/documents:commit'),
              body: jsonEncode({'writes': writes}),
            ),
            throwsA(isA<StagingFailure>()),
          );
        }
        expect(calls, 0);
      } finally {
        c.close();
      }
    },
  );
  test(
    'cleanup requires matching run confirmation and unchanged recorded updateTime',
    () async {
      final m = StagingManifest.fresh();
      m.created['supply_items/${m.item}'] = '2026-01-01T00:00:00Z';
      var commits = 0;
      final c = StagingTransport(
        MockClient((r) async {
          if (r.method == 'POST') commits++;
          return http.Response(
            jsonEncode({
              'name': '${StagingConfig.db}/documents/supply_items/${m.item}',
              'fields': {},
              'updateTime': '2026-01-02T00:00:00Z',
            }),
            200,
          );
        }),
        m,
        cleanup: true,
      );
      try {
        await expectLater(
          stagingCleanup(c, m, 'wrong'),
          throwsA(stageCode('STAGING_CLEANUP_CONFIRMATION_REQUIRED')),
        );
        await expectLater(
          stagingCleanup(c, m, m.runId),
          throwsA(stageCode('STAGING_CLEANUP_DOCUMENT_CHANGED')),
        );
        expect(commits, 0);
        await expectLater(
          c.post(
            stagingUri('/documents:commit'),
            body: jsonEncode({
              'writes': [
                {
                  'delete':
                      '${StagingConfig.db}/documents/sos_events/${m.event}',
                },
              ],
            }),
          ),
          throwsA(stageCode('STAGING_WRITE_REJECTED')),
        );
        expect(commits, 0);
      } finally {
        c.close();
      }
    },
  );
  test(
    'cleanup submits only owned tracked documents in one preconditioned commit',
    () async {
      final m = StagingManifest.fresh(), stamp = '2026-01-01T00:00:00Z';
      final path = 'supply_items/${m.item}';
      m.created[path] = stamp;
      var deleted = false, commits = 0;
      final c = StagingTransport(
        MockClient((r) async {
          if (r.method == 'GET') {
            return deleted
                ? http.Response('{}', 404)
                : http.Response(
                    jsonEncode({
                      'name': '${StagingConfig.db}/documents/$path',
                      'fields': {},
                      'updateTime': stamp,
                    }),
                    200,
                  );
          }
          final writes = jsonDecode(r.body)['writes'] as List;
          expect(writes, hasLength(1));
          expect(writes.single['currentDocument'], {'updateTime': stamp});
          commits++;
          deleted = true;
          return http.Response('{}', 200);
        }),
        m,
        cleanup: true,
      );
      try {
        expect((await stagingCleanup(c, m, m.runId))['status'], 'cleaned');
        expect(commits, 1);
        expect(m.state, 'cleaned');
      } finally {
        c.close();
      }
    },
  );
  test(
    'IAM reader denial requires real upstream 403, not local guard or API-disabled error',
    () async {
      for (final disabled in [false, true]) {
        final m = StagingManifest.fresh();
        var calls = 0;
        final c = MockClient((r) async {
          calls++;
          if (r.method == 'GET') return http.Response('{}', 404);
          return http.Response(
            jsonEncode({
              'error': {
                'status': 'PERMISSION_DENIED',
                if (disabled)
                  'details': [
                    {'reason': 'SERVICE_DISABLED'},
                  ],
              },
            }),
            403,
          );
        });
        try {
          if (disabled) {
            await expectLater(
              stagingReaderDenial(c, m),
              throwsA(stageCode('STAGING_DENIAL_NOT_PROVEN')),
            );
          } else {
            expect(
              (await stagingReaderDenial(c, m))['cloudIamWriteDenied'],
              true,
            );
          }
          expect(calls, 2);
        } finally {
          c.close();
        }
      }
    },
  );
  test(
    'preflight is project-bound and expires; no implicit fallback to formal project',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'hucares_preflight_test_',
      );
      final c = StagingConfig.load(
        stagingEnvironment(),
        loader: (path) => stagingAdc(
          path.contains('reader') ? StagingConfig.reader : StagingConfig.writer,
        ),
      );
      final file = File('${dir.path}/report.json');
      final report = {
        'project': StagingConfig.project,
        'database': StagingConfig.database,
        'reader': StagingConfig.reader,
        'writer': StagingConfig.writer,
        'checkedAt': DateTime.now().toUtc().toIso8601String(),
        'iamChecked': true,
        'apisChecked': true,
        'indexesChecked': true,
        'authEmailPasswordEnabled': true,
      };
      try {
        file.writeAsStringSync(jsonEncode(report));
        c.preflight(file.path);
        file.writeAsStringSync(
          jsonEncode({...report, 'checkedAt': '2020-01-01T00:00:00Z'}),
        );
        expect(
          () => c.preflight(file.path),
          throwsA(stageCode('STAGING_PREFLIGHT_REQUIRED')),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'staging writer and special IAM probe remain separate from general reader',
    () async {
      final env = stagingEnvironment();
      final snapshots = {
        env['STAGING_READER_ADC']: stagingAdc(StagingConfig.reader),
        env['STAGING_WRITER_ADC']: stagingAdc(StagingConfig.writer),
      };
      final cfg = StagingConfig.load(env, loader: (path) => snapshots[path]!);
      final calls = <http.Request>[];
      final f = FirestoreClientFactory(
        environment: cfg.factory().environment,
        projectId: StagingConfig.project,
        databaseId: StagingConfig.database,
        credentialLoader: (path) async => snapshots[path]!,
        authTransportFactory: () => MockClient((r) async {
          if (r.url.host == 'oauth2.googleapis.com') {
            return http.Response(
              jsonEncode({
                'access_token': 'synthetic-source',
                'token_type': 'Bearer',
                'expires_in': 3600,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          final account = r.url.pathSegments.last;
          return http.Response(
            jsonEncode({
              'accessToken': account.startsWith(StagingConfig.writer)
                  ? 'synthetic-writer'
                  : 'synthetic-reader',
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
          calls.add(r);
          if (r.method == 'GET' && r.url == stagingUri('')) {
            return http.Response(jsonEncode({'name': StagingConfig.db}), 200);
          }
          if (r.method == 'GET') return http.Response('{}', 404);
          return http.Response('{"error":{"status":"PERMISSION_DENIED"}}', 403);
        }),
      );
      final reader = await f.createReader(),
          writer = await f.createStagingWriterFromImpersonatedAdc(),
          denial = await f.createStagingReaderDenialClient();
      final m = StagingManifest.fresh();
      final body = jsonEncode({
        'writes': [
          {
            'update': {
              'name':
                  '${StagingConfig.db}/documents/supply_operations/${m.runId}-reader-denial',
              'fields': {
                'stagingRunId': {'stringValue': m.runId},
              },
            },
            'currentDocument': {'exists': false},
          },
        ],
      });
      try {
        // Exercise the same nested transport stack as the real probe.
        final scopedReader = StagingTransport(reader, m);
        final metadata = await scopedReader.get(stagingUri(''));
        expect(metadata.statusCode, 200);
        expect(jsonDecode(metadata.body)['name'], StagingConfig.db);
        expect(await stagingGet(scopedReader, 'sos_events/${m.event}'), isNull);
        expect(calls.length, 2);
        expect(calls.every((r) => r.method == 'GET'), true);
        final count = calls.length;
        for (final suffix in [
          '/documents/sos_events/not-in-manifest',
          '/documents/sos_events',
        ]) {
          await expectLater(
            scopedReader.get(stagingUri(suffix)),
            throwsA(stageCode('STAGING_DOCUMENT_REJECTED')),
          );
        }
        // Verify the inner factory too, independently of the staging guard.
        for (final path in [
          '/v1/projects/bitchat-android-disaster-app/databases/(default)',
          '/v1/projects/unknown-project/databases/(default)',
          '/v1/projects/hucares-staging/databases/other',
          '/v1/projects/hucares-staging/databases',
          '/v1/${StagingConfig.db}/indexes',
          '/v1/${StagingConfig.db}/',
        ]) {
          await expectLater(
            reader.get(Uri.https('firestore.googleapis.com', path)),
            throwsA(
              isA<FirestoreAuthException>().having(
                (e) => e.code,
                'code',
                'FIRESTORE_RESOURCE_SCOPE_REJECTED',
              ),
            ),
          );
        }
        for (final method in ['POST', 'PATCH', 'DELETE']) {
          await expectLater(
            reader.send(http.Request(method, stagingUri(''))),
            throwsA(
              isA<FirestoreAuthException>().having(
                (e) => e.code,
                'code',
                'FIRESTORE_RESOURCE_SCOPE_REJECTED',
              ),
            ),
          );
        }
        await expectLater(
          reader.get(stagingUri('').replace(queryParameters: {'x': '1'})),
          throwsA(isA<FirestoreAuthException>()),
        );
        expect(calls.length, count);
        calls.clear();
        await expectLater(
          reader.post(stagingUri('/documents:commit'), body: body),
          throwsA(isA<FirestoreAuthException>()),
        );
        expect(calls, isEmpty);
        expect(
          (await denial.post(
            stagingUri('/documents:commit'),
            body: body,
          )).statusCode,
          403,
        );
        expect(calls.last.headers['authorization'], 'Bearer synthetic-reader');
        expect(denial.writer, false);
        await writer.post(stagingUri('/documents:commit'), body: body);
        expect(calls.last.headers['authorization'], 'Bearer synthetic-writer');
        await expectLater(
          denial.post(stagingUri('/documents:commit'), body: '{"writes":[]}'),
          throwsA(isA<FirestoreAuthException>()),
        );
      } finally {
        reader.close();
        writer.close();
        denial.close();
      }
    },
  );
  test(
    'new CLI rejects missing/stale configuration without SQLite, network or manifest writes',
    () async {
      final dir = await Directory.systemTemp.createTemp('hucares_cli_guard_');
      final path = '${dir.path}/plan.json';
      try {
        final r = await Process.run(
          Platform.resolvedExecutable,
          [
            '--suppress-analytics',
            'run',
            'bin/firebase_staging_acceptance.dart',
            'plan',
            '--manifest',
            path,
          ],
          environment: {
            'STAGING_APPROVED_PROJECT': 'bitchat-android-disaster-app',
          },
        );
        expect(r.exitCode, 1);
        expect(File(path).existsSync(), false);
        expect(r.stderr.toString(), contains('STAGING_CONFIGURATION_REJECTED'));
        expect(r.stderr.toString(), isNot(contains('synthetic-refresh')));
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
