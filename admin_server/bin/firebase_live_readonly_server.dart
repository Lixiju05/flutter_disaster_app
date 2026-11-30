import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/firebase_users_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_reports_bootstrap.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/firebase/live_readonly_ui.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'admin_server.dart' as api;

Future<void> main() async {
  final raw = Platform.environment;
  HttpServer? server;
  try {
    validateLiveReadonlyEnvironment(raw);
    final path =
        '${raw['APPDATA']}/gcloud/application_default_credentials.json';
    final env = <String, String>{
      ...raw,
      'FIREBASE_ENABLED': 'true',
      'ADMIN_AUTH_MODE': 'firebase',
      'FIREBASE_USERS_ENABLED': 'true',
      'FIREBASE_USERS_SCOPE': 'project',
      'FIREBASE_REPORTS_ENABLED': 'true',
      'FIREBASE_REPORTS_SCOPE': 'project',
      'FIRESTORE_READER_SERVICE_ACCOUNT':
          'hucares-firestore-reader@$liveReadonlyProject.iam.gserviceaccount.com',
      'FIRESTORE_READER_ADC_FILE': path,
      'GOOGLE_APPLICATION_CREDENTIALS': path,
    };
    final factory = FirestoreClientFactory(
      environment: env,
      projectId: liveReadonlyProject,
      databaseId: '(default)',
    );
    Future<http.Client> client() => factory.createReader();
    api.configuredAdminAuthMode = 'firebase';
    api.firebaseAdminAuth = FirebaseAdminAuth(
      project: liveReadonlyProject,
      database: '(default)',
      apiKey: raw['FIREBASE_AUTH_API_KEY']!,
      client: http.Client(),
      roles: FirestoreReadonlyReader(await client()),
      readOnly: true,
      roleCollection: 'admins',
    );
    api.firebaseUsersService = await createFirebaseUsersServiceFromEnvironment(
      environment: env,
      authenticatedClientFactory: client,
    );
    api.firebaseReportsReader =
        await createFirebaseReportsReaderFromEnvironment(
          environment: env,
          authenticatedClientFactory: client,
        );
    api.firestoreSupplyService = FirestoreSupplyService(
      FirestoreSupplyStore(
        project: liveReadonlyProject,
        reader: await client(),
      ),
      api.firebaseAdminAuth!,
      readsEnabled: true,
      writesEnabled: false,
      meshReadsEnabled: raw['MESH_REPORTS_ENABLED'] == 'true',
      requestIssueTracking: false,
    );
    final handling = HealthHandlingService(
      api.firestoreSupplyService!.store,
      api.firebaseAdminAuth!,
      writesEnabled: false,
    );
    final extra = LiveReadonlyUi(
      api.firebaseAdminAuth!,
      api.firebaseReportsReader!,
      FirestoreReadonlyReader(await client()),
    );
    // Probe only a masked existing role collection; never attempts a write.
    await api.firebaseAdminAuth!.roles.get(
      'projects/$liveReadonlyProject/databases/(default)/documents/admins',
      'readonly_role_preflight',
      query: {
        'pageSize': '1',
        'mask.fieldPaths': ['role'],
      },
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8087);
    stdout.writeln(
      'READY live-readonly http://127.0.0.1:8087 project=$liveReadonlyProject database=(default) sqlite=not_initialized',
    );
    final requests = <Future<void>>{};
    Future<void> handle(HttpRequest r) async {
      try {
        r.response.headers.set('Cache-Control', 'no-store');
        final origin = r.headers.value('origin');
        if (origin != null && origin != 'http://127.0.0.1:8092') {
          r.response.statusCode = 403;
          await r.response.close();
          return;
        }
        if (r.method == 'OPTIONS') {
          r.response.headers.set(
            'Access-Control-Allow-Origin',
            origin ?? 'http://127.0.0.1:8092',
          );
          r.response.headers.set(
            'Access-Control-Allow-Headers',
            'Content-Type, Authorization, ngrok-skip-browser-warning',
          );
          r.response.headers.set(
            'Access-Control-Allow-Methods',
            'POST, OPTIONS',
          );
          await r.response.close();
          return;
        }
        if (r.method != 'POST') {
          await api.sendJson(r, 405, {
            'success': false,
            'code': 'POST_REQUIRED',
          });
          return;
        }
        final bytes = await r.fold<List<int>>(<int>[], (a, b) {
          if (a.length + b.length > 65536) throw const FormatException();
          return a..addAll(b);
        });
        final input = jsonDecode(utf8.decode(bytes));
        if (input is! Map<String, dynamic>) throw const FormatException();
        final type = input['type'];
        if (type == 'getServiceStatus') {
          await api.sendJson(r, 200, {
            'success': true,
            'data': {
              'http': true,
              'sqlite': false,
              'readOnly': true,
              'environment': 'live_readonly',
              'projectId': liveReadonlyProject,
              'databaseId': '(default)',
              'adminAuthMode': 'firebase',
              'roleSource': 'admins',
            },
          });
          return;
        }
        final bearer = r.headers.value('authorization');
        if (type == 'login') {
          final data = await api.firebaseAdminAuth!.login(input);
          final token = data['token'] as String;
          final claims =
              jsonDecode(
                    utf8.decode(
                      base64Url.decode(
                        base64Url.normalize(token.split('.')[1]),
                      ),
                    ),
                  )
                  as Map;
          await api.sendJson(r, 200, {
            ...data,
            'readOnly': true,
            'environment': 'live_readonly',
            'expiresAt': DateTime.fromMillisecondsSinceEpoch(
              (claims['exp'] as int) * 1000,
              isUtc: true,
            ).toIso8601String(),
          });
          return;
        }
        await api.firebaseAdminAuth!.authenticate(bearer);
        if (!liveReadonlyTypes.contains(type)) {
          await api.sendJson(r, 403, {
            'success': false,
            'code': 'LIVE_READONLY_OPERATION_DISABLED',
          });
          return;
        }
        if (type == 'getReadonlySosReports' ||
            type == 'getReadonlySosReportById' ||
            type == 'getReadonlyDashboard') {
          await api.sendJson(r, 200, {
            'success': true,
            'source': 'firestore',
            'collection': 'health_reports',
            'data': await extra.execute(bearer, input),
          });
          return;
        }
        if (healthHandlingTypes.contains(type)) {
          await api.sendJson(r, 200, {
            'success': true,
            'source': 'firestore',
            'data': await handling.execute(bearer, input),
          });
          return;
        }
        // Shared handlers are called only after strict read allowlist + Auth checks.
        if (type == 'getFirebaseUsers' ||
            type == 'getFirebaseUserById' ||
            type == 'searchFirebaseUsers') {
          await api.handleFirebaseUsers(input, r);
          return;
        }
        if (type == 'getFirebaseHealthReports' ||
            type == 'getFirebaseSosReports' ||
            type == 'getFirebaseHealthReportById') {
          await api.handleFirebaseReports(input, r);
          return;
        }
        await api.handleFirestoreSupply(input, r);
      } on FirebaseAdminException catch (e) {
        await api.sendJson(r, e.statusCode, {'success': false, 'code': e.code});
      } on FirebaseReportsException catch (e) {
        await api.sendJson(r, e.statusCode, {'success': false, 'code': e.code});
      } on FirebaseConnectionException catch (e) {
        await api.sendJson(r, 503, {'success': false, 'code': e.code});
      } catch (_) {
        try {
          await api.sendJson(r, 503, {
            'success': false,
            'code': 'LIVE_READONLY_QUERY_FAILED',
          });
        } catch (_) {
          await r.response.close();
        }
      }
    }

    await for (final request in server) {
      if (requests.length >= 12) {
        await api.sendJson(request, 429, {'success': false, 'code': 'BUSY'});
        continue;
      }
      late Future<void> task;
      task = handle(request).whenComplete(() => requests.remove(task));
      requests.add(task);
    }
    await Future.wait(requests);
    extra.reader.client.close();
  } catch (_) {
    stderr.writeln(
      'LIVE_READONLY_STARTUP_FAILED_CHECK_CONFIGURATION_AND_READER',
    );
    exitCode = 1;
  } finally {
    await server?.close(force: true);
    api.firebaseUsersService?.close();
    api.firebaseReportsReader?.close();
    api.firestoreSupplyService?.close();
    api.firebaseAdminAuth?.close();
  }
}
