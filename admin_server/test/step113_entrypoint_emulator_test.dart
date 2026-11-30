import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;

void main() {
  test(
    'real no-SQLite deployment process uses local Auth, roles, API and backend write gate',
    () async {
      final c = http.Client();
      addTearDown(c.close);
      final slot = await ServerSocket.bind('127.0.0.1', 0), port = slot.port;
      await slot.close();
      final run = 'deploy113-${DateTime.now().microsecondsSinceEpoch}';
      final dir = await Directory.systemTemp.createTemp('hucares-deploy113-');
      final env = <String, String>{
        for (final k in [
          'PATH',
          'Path',
          'SystemRoot',
          'TEMP',
          'TMP',
          'USERPROFILE',
          'LOCALAPPDATA',
          'APPDATA',
        ])
          if (Platform.environment[k] != null) k: Platform.environment[k]!,
        'DEPLOYMENT_MODE': 'local-emulator',
        'DEPLOYMENT_CREDENTIAL_MODE': 'emulator',
        'FIREBASE_ENABLED': 'true',
        'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        'FIREBASE_DATABASE_ID': '(default)',
        'FIREBASE_READ_ONLY': 'true',
        'FIREBASE_ADMIN_ROLE_COLLECTION': 'admin_roles',
        'FIREBASE_AUTH_API_KEY': 'synthetic-local-only',
        'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
        'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
        'PORT': '$port',
        'CORS_ALLOWED_ORIGINS': 'http://127.0.0.1:8094',
      };
      final process = await Process.start(
        Platform.environment['STEP113_DART_EXECUTABLE'] ??
            Platform.resolvedExecutable,
        [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          File('bin/firebase_deployment_server.dart').absolute.path,
        ],
        workingDirectory: dir.path,
        environment: env,
        includeParentEnvironment: false,
      );
      final ready = Completer<void>();
      final out = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((s) {
            if (s.startsWith('{') &&
                jsonDecode(s)['status'] == 'READY' &&
                !ready.isCompleted)
              ready.complete();
          });
      final errors = <String>[];
      final err = process.stderr.transform(utf8.decoder).listen(errors.add);
      process.exitCode.then((code) {
        if (!ready.isCompleted)
          ready.completeError(
            StateError(
              'Deployment failed before READY: $code ${errors.join()}',
            ),
          );
      });
      addTearDown(() async {
        process.kill();
        await process.exitCode.timeout(const Duration(seconds: 10));
        await out.cancel();
        await err.cancel();
      });
      await ready.future.timeout(const Duration(seconds: 40));
      final base = Uri.parse('http://127.0.0.1:$port/api');
      Future<http.Response> call(Map b, {String? token}) => c.post(
        base,
        headers: {
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
        body: jsonEncode(b),
      );
      expect(
        (await c.get(Uri.parse('http://127.0.0.1:$port/readyz'))).statusCode,
        200,
      );
      expect((await call({'type': 'getFirebaseUsers'})).statusCode, 401);
      final signup = await c.post(
        Uri.parse(
          'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:signUp?key=synthetic-local-only',
        ),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'email': '$run@example.invalid',
          'password': '$run-synthetic',
          'returnSecureToken': true,
        }),
      );
      expect(signup.statusCode, 200);
      final account = jsonDecode(signup.body),
          uid = account['localId'],
          token = account['idToken'];
      expect(
        (await call({'type': 'getFirebaseUsers'}, token: token)).statusCode,
        403,
      );
      final roleUri = Uri.parse(
        'http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/(default)/documents:commit',
      );
      Future<http.Response> role(bool enabled) => c.post(
        roleUri,
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'writes': [
            {
              'update': {
                'name':
                    'projects/demo-hucares-sos/databases/(default)/documents/admin_roles/$uid',
                'fields': encodeFirestoreFields({
                  'schemaVersion': 1,
                  'role': 'admin',
                  'enabled': enabled,
                  'permissions': ['users.read'],
                }),
              },
            },
          ],
        }),
      );
      expect((await role(true)).statusCode, 200);
      final login = await call({
        'type': 'cloudAuth',
        'operation': 'signInWithPassword',
        'data': {
          'email': '$run@example.invalid',
          'password': '$run-synthetic',
          'returnSecureToken': true,
        },
      });
      expect(login.statusCode, 200);
      final signed = jsonDecode(login.body)['data']['idToken'];
      expect(
        (await call({'type': 'login', 'idToken': signed})).statusCode,
        200,
      );
      final users = await call({
        'type': 'getFirebaseUsers',
        'limit': 1,
      }, token: signed);
      expect(users.statusCode, 200);
      expect(jsonDecode(users.body)['source'], 'firestore');
      for (final type in [
        'getAllUsers',
        'getInventory',
        'getRequestsByAdmin',
        'getSupplyPledges',
        'getMeshReports',
        'getMeshSupplyPackets',
        'getFirestoreDashboard',
        'getRescueUsers',
      ]) {
        final result = await call({'type': type, 'limit': 1}, token: signed);
        expect(
          result.statusCode,
          200,
          reason: 'Read-only deployment route $type failed',
        );
      }

      expect(
        (await call({
          'type': 'startSosEventProcessing',
          'sosEventId': run,
          'expectedVersion': 0,
          'clientRequestId': 'start',
        }, token: signed)).statusCode,
        403,
      );
      expect(
        (await call({'type': 'sendNotification'}, token: signed)).statusCode,
        409,
      );
      expect((await role(false)).statusCode, 200);
      expect(
        (await call({'type': 'getFirebaseUsers'}, token: signed)).statusCode,
        403,
      );
      expect(
        dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => RegExp(r'\.(db|sqlite|sqlite3)$').hasMatch(f.path)),
        isEmpty,
      );
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099',
    timeout: const Timeout(Duration(seconds: 75)),
  );
}
