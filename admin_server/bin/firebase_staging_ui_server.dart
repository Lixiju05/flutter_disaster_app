import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/staging_ui.dart';
import 'package:admin_server/services/firebase/staging_ui_acceptance.dart';
import 'package:admin_server/services/firebase/staging_v2_scope.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firebase_users_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_reports_bootstrap.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import 'package:admin_server/services/weather_proxy.dart';
import 'admin_server.dart' as api;

Future<void> main() async {
  HttpServer? server;
  final clients = <http.Client>[];
  final pool = IsolatedRequestPool(maxConcurrent: 12);
  StreamSubscription<ProcessSignal>? signal;
  try {
    final raw = Platform.environment;
    final ui = StagingUiConfig(raw);
    final config = StagingConfig.load(
      raw,
    ); // Both ADC identities before ANY network.
    config.preflight(raw['STAGING_PREFLIGHT_FILE'] ?? '');
    final manifest = ui.loadWriteManifest();
    final acceptanceManifest = ui.loadAcceptanceManifest();
    final factory = config.factory();
    Future<http.Client> reader() async {
      final c = await factory.createReader();
      clients.add(c);
      return c;
    }

    final scopeReader = await reader();
    final acceptance = acceptanceManifest == null
        ? null
        : StagingUiAcceptance(
            File(raw['STAGING_UI_WRITE_MANIFEST']!),
            acceptanceManifest,
            scopeReader,
          );
    final roles = FirestoreReadonlyReader(await reader());
    api.configuredAdminAuthMode = 'firebase';
    api.stagingCorsOrigin = 'http://127.0.0.1:8093';
    final authClient = http.Client();
    clients.add(authClient);
    final auth = FirebaseAdminAuth(
      project: StagingConfig.project,
      database: StagingConfig.database,
      apiKey: config.require('STAGING_AUTH_API_KEY'),
      client: authClient,
      roles: roles,
    );
    api.firebaseAdminAuth = auth;
    final gatewayClient = http.Client();
    clients.add(gatewayClient);
    final gateway = StagingAuthGateway(auth, gatewayClient);
    http.Client? writer;
    if (acceptanceManifest != null) {
      writer = StagingV2Transport(
        await factory.createStagingWriterFromImpersonatedAdc(),
        acceptanceManifest,
      );
      clients.add(writer);
    } else if (manifest != null) {
      writer = StagingTransport(
        await factory.createStagingWriterFromImpersonatedAdc(),
        manifest,
      );
      clients.add(writer);
    }
    final env = <String, String>{
      ...raw,
      'ADMIN_AUTH_MODE': 'firebase',
      'FIREBASE_ENABLED': 'true',
      'FIREBASE_READ_ONLY': 'true',
      'NOTIFICATIONS_ENABLED': 'false',
      'FIREBASE_PROJECT_ID': StagingConfig.project,
      'FIREBASE_DATABASE_ID': StagingConfig.database,
      'FIREBASE_USERS_ENABLED': 'true',
      'FIREBASE_USERS_SCOPE': 'project',
      'FIREBASE_REPORTS_ENABLED': 'true',
      'FIREBASE_REPORTS_SCOPE': 'project',
    };
    api.firebaseUsersService = await createFirebaseUsersServiceFromEnvironment(
      environment: env,
      authenticatedClientFactory: reader,
    );
    api.firebaseReportsReader =
        await createFirebaseReportsReaderFromEnvironment(
          environment: env,
          authenticatedClientFactory: reader,
        );
    api.firestoreSupplyService = FirestoreSupplyService(
      FirestoreSupplyStore(
        project: StagingConfig.project,
        reader: await reader(),
        writer: writer,
      ),
      auth,
      readsEnabled: true,
      writesEnabled: writer != null,
      meshReadsEnabled: true,
      requestIssueTracking: true,
    );
    api.sosEventService = SosEventService(
      FirestoreSosEventStore(
        StagingConfig.project,
        writer ?? await reader(),
        readClient: await reader(),
        allowWrites: writer != null,
      ),
      SosAdminGuard.firebase(auth),
      readsEnabled: true,
      writesEnabled: writer != null,
    );
    final health = HealthHandlingService(
      api.firestoreSupplyService!.store,
      auth,
      writesEnabled: writer != null,
    );
    // Safe metadata GET validates actual Reader access before bind/READY.
    await roles.get(StagingConfig.db, 'staging_database_preflight');
    api.weatherProxy = WeatherProxy.fromEnvironment({
      'CWA_WEATHER_ENABLED': 'false',
    });
    Future<void> handle(HttpRequest r) async {
      try {
        api.setCorsHeaders(r);
        r.response.headers.set('Cache-Control', 'no-store');
        r.response.headers.set('Vary', 'Origin');
        final origin = r.headers.value('origin');
        if (origin != null && origin != 'http://127.0.0.1:8093') {
          await api.sendJson(r, 403, {
            'success': false,
            'code': 'STAGING_ORIGIN_REJECTED',
          });
          return;
        }
        if (r.method == 'OPTIONS') {
          r.response.statusCode = 204;
          await r.response.close();
          return;
        }
        if (r.method == 'GET' && {'/healthz', '/readyz'}.contains(r.uri.path)) {
          await api.sendJson(r, 200, {
            'success': true,
            'environment': 'staging',
            'scope': StagingConfig.db,
          });
          return;
        }
        if (r.method != 'POST' || r.uri.path != '/') {
          await api.sendJson(r, 405, {
            'success': false,
            'code': 'POST_REQUIRED',
          });
          return;
        }
        final input = await readStagingInput(r);
        final type = input['type'];
        if (type == 'getServiceStatus') {
          await api.sendJson(r, 200, {
            'success': true,
            'data': {
              'http': true,
              'sqlite': false,
              'environment': 'staging',
              'projectId': StagingConfig.project,
              'databaseId': StagingConfig.database,
              'adminAuthMode': 'firebase',
              'roleSource': 'admin_roles',
              'readOnly': writer == null,
              'sosEvents': true,
              'firestoreSupply': true,
              'firestoreReports': true,
              'noticeRulesVerified': false,
              'writeScope': acceptance?.run ?? 'existing_step8_manifest_only',
              'noticeAcceptanceEnabled': acceptance != null,
            },
          });
          return;
        }
        if (type == 'stagingAuth') {
          await api.sendJson(r, 200, {
            'success': true,
            'data': await gateway.execute(input),
          });
          return;
        }
        if (type == 'login') {
          await api.handleFirebaseBusiness(input, r);
          return;
        }
        final bearer = r.headers.value('authorization');
        final actor = await auth.authenticate(bearer);
        if (type == 'registerStagingNoticePlan' ||
            type == 'approveStagingNoticeCommit') {
          if (acceptance == null)
            throw const StagingFailure('STAGING_ACCEPTANCE_DISABLED');
          if (type == 'registerStagingNoticePlan') {
            await acceptance.registerNotice(actor.uid, input['plans'] as List);
          } else {
            acceptance.approveNoticeCommit(
              actor.uid,
              Map<String, dynamic>.from(input['commit'] as Map),
            );
          }
          await api.sendJson(r, 200, {
            'success': true,
            'data': {'approved': true, 'runId': acceptance.run},
          });
          return;
        }
        if (acceptance != null &&
            !(type.toString().startsWith('get') ||
                type.toString().startsWith('search'))) {
          await acceptance.registerBusiness(actor.uid, input);
        }

        if (healthHandlingTypes.contains(type)) {
          await api.sendJson(r, 200, {
            'success': true,
            'source': 'firestore',
            'data': await health.execute(bearer, input),
          });
        } else if (supplyApiTypes.contains(type)) {
          await api.handleFirestoreSupply(input, r);
        } else if ({
          'getSosEvents',
          'getSosEventById',
          'getSosEventActions',
          'startSosEventProcessing',
          'completeSosEventProcessing',
        }.contains(type)) {
          await api.handleSosEventTransition(input, r);
        } else if ({
          'getFirebaseUsers',
          'getFirebaseUserById',
          'searchFirebaseUsers',
        }.contains(type)) {
          await api.handleFirebaseUsers(input, r);
        } else if ({
          'getFirebaseHealthReports',
          'getFirebaseHealthReportById',
          'getFirebaseSosReports',
        }.contains(type)) {
          await api.handleFirebaseReports(input, r);
        } else if (type == 'getWeatherData') {
          await api.handleWeatherData(input, r);
        } else if ({
          'getFirestoreDashboard',
          'getAllUsers',
          'getUser',
          'searchUsers',
          'getAllReports',
          'getReports',
          'searchReports',
          'getHealthReportsByAdmin',
        }.contains(type)) {
          await api.handleFirebaseBusiness(input, r);
        } else {
          await api.sendJson(r, 409, {
            'success': false,
            'code': 'STAGING_API_NOT_AVAILABLE',
          });
        }
      } on FirebaseAdminException catch (e) {
        await api.sendJson(r, e.statusCode, {'success': false, 'code': e.code});
      } on SupplyException catch (e) {
        await api.sendJson(r, e.statusCode, {'success': false, 'code': e.code});
      } on StagingFailure catch (e) {
        await api.sendJson(r, 403, {'success': false, 'code': e.code});
      } on FormatException {
        await api.sendJson(r, 400, {
          'success': false,
          'code': 'STAGING_INVALID_BODY',
        });
      } on TimeoutException {
        await api.sendJson(r, 504, {
          'success': false,
          'code': 'STAGING_TIMEOUT_KEEP_OPERATION_ID',
        });
      }
    }

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8088);
    signal = ProcessSignal.sigint.watch().listen((_) {
      server?.close();
    });
    stdout.writeln(
      'READY staging http://127.0.0.1:8088 project=hucares-staging database=(default) sqlite=not_initialized writes=${writer != null}',
    );
    await for (final request in server) {
      await pool.dispatch(
        () => handle(request),
        onUnavailable: (_) => api.sendJson(request, 429, {
          'success': false,
          'code': 'STAGING_BUSY',
        }),
        onFailure: () => api.sendJson(request, 503, {
          'success': false,
          'code': 'STAGING_REQUEST_FAILED',
        }),
      );
    }
  } catch (e) {
    stderr.writeln(e is StagingFailure ? e.code : 'STAGING_UI_STARTUP_FAILED');
    exitCode = 1;
  } finally {
    await server?.close();
    await pool.close();
    await signal?.cancel();
    api.firebaseUsersService?.close();
    api.firebaseReportsReader?.close();
    api.firestoreSupplyService?.close();
    api.sosEventService?.close();
    api.firebaseAdminAuth?.close();
    api.weatherProxy?.close();
    for (final c in clients) {
      c.close();
    }
  }
}
