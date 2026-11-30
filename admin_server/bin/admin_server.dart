import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/firebase/community_overview.dart';
import 'package:admin_server/database/production_database.dart';
import 'package:admin_server/services/reverse_geocoding_service.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_admin_bootstrap.dart';
import 'package:admin_server/services/firebase/firestore_dashboard.dart';
import 'package:admin_server/services/supply_firestore/supply_bootstrap.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/firebase_users_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firebase_reports_bootstrap.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import 'package:admin_server/services/sos/sos_bootstrap.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/core/models/report_location.dart';
import 'dart:io';
import 'package:admin_server/services/weather_proxy.dart';

import 'dart:convert';

import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/notifications/notification_bootstrap.dart';
import 'package:admin_server/services/notifications/notification_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart';

import 'package:admin_server/database/database_service.dart';

import 'package:admin_server/core/models/healthReport.dart';

import 'package:admin_server/core/models/supply_request.dart';

import 'package:admin_server/core/models/emergency_request.dart';

import 'package:admin_server/services/supply/supply_request_service.dart';
import 'package:admin_server/services/supply/station_transfer_service.dart';

WeatherProxy? weatherProxy;
IsolatedRequestPool weatherRequests = IsolatedRequestPool(maxConcurrent: 3);
final adminSessions = AdminSessionStore();
String configuredAdminAuthMode = 'sqlite';
FirebaseAdminAuth? firebaseAdminAuth;
FirestoreSupplyService? firestoreSupplyService;
IsolatedRequestPool firestoreSupplyRequests = IsolatedRequestPool(
  maxConcurrent: 4,
);
String? localDemoArea;
IsolatedRequestPool notificationRequests = IsolatedRequestPool(
  maxConcurrent: 3,
);
NotificationService? notificationService;
ReverseGeocodingService? reverseGeocodingService;
FirebaseUsersService? firebaseUsersService;
IsolatedRequestPool firebaseUsersRequests = IsolatedRequestPool();
FirestoreHealthReportReader? firebaseReportsReader;
IsolatedRequestPool firebaseReportsRequests = IsolatedRequestPool(
  maxConcurrent: 4,
);
SosEventService? sosEventService;
IsolatedRequestPool sosRequests = IsolatedRequestPool(maxConcurrent: 4);

Future<void> main() async {
  try {
    await runProductionServer();
  } on DatabaseStartupException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on FirebaseAdminException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on SupplyException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on FirebaseConfigurationException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on FirebaseConnectionException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on NotificationException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on SosException catch (error) {
    stderr.writeln('STARTUP_FAILED: ${error.code}');
    exitCode = 1;
  } on SocketException {
    stderr.writeln('STARTUP_LISTEN_FAILED: check listen address and port');
    exitCode = 1;
  } catch (_) {
    stderr.writeln('STARTUP_FAILED: initialization did not complete');
    exitCode = 1;
  }
}

/// Production bootstrap; injectable network seams are used only by isolated tests.
/// No socket binds before database/configuration and enabled services are ready.
Future<void> runProductionServer({
  Map<String, String>? environment,
  Future<void> Function(Map<String, String>)? initializeServices,
  Future<HttpServer> Function()? bindServer,
  Future<void> Function(HttpServer)? requestLoop,
  void Function(String)? announce,
}) async {
  final env = environment ?? Platform.environment;
  HttpServer? server;
  bool databaseOpened = false;
  try {
    final path = ProductionDatabase.configuredPath(env);
    FirebaseConfig.fromEnvironment(
      env,
    ); // Configuration only; no ADC or cloud IO.
    weatherProxy = WeatherProxy.fromEnvironment(env);
    configuredAdminAuthMode = adminAuthMode(env);
    for (final name in [
      'FIREBASE_USERS_ENABLED',
      'FIREBASE_REPORTS_ENABLED',
      'REVERSE_GEOCODING_DEMO',
    ]) {
      if (env.containsKey(name) &&
          !const ['true', 'false'].contains(env[name])) {
        throw const DatabaseStartupException(
          'STARTUP_FLAG_INVALID',
          'Optional service flags must be true or false',
        );
      }
    }
    await DatabaseService.init(
      databasePath: path,
      seedDemo: false,
      createDefaultAdmin: false,
      validateExistingOnly: true,
    );
    databaseOpened = true;
    weatherRequests = IsolatedRequestPool(maxConcurrent: 3);
    firebaseUsersRequests = IsolatedRequestPool();
    firebaseReportsRequests = IsolatedRequestPool(maxConcurrent: 4);
    sosRequests = IsolatedRequestPool(maxConcurrent: 4);
    firestoreSupplyRequests = IsolatedRequestPool(maxConcurrent: 4);
    await (initializeServices ?? _initializeProductionServices)(env);
    server =
        await (bindServer ??
            () => HttpServer.bind(InternetAddress.anyIPv4, 8080))();
    (announce ?? print)(
      'READY http://${server.address.address}:${server.port} '
      'sqlite=validated adminAuth=$configuredAdminAuthMode firebaseUsers=${firebaseUsersService == null ? 'disabled' : 'initialized'} '
      'firebaseReports=${firebaseReportsReader == null ? 'disabled' : 'initialized'} '
      'notifications=${notificationService == null ? 'disabled' : 'initialized'} '
      'reverseGeocoding=${reverseGeocodingService == null ? 'disabled' : 'initialized'}',
    );
    await (requestLoop ?? serveRequests)(server);
  } finally {
    // Stop intake, drain detached queries, then release their database/resources.
    await server?.close(force: true);
    await weatherRequests.close();
    weatherProxy?.close();
    weatherProxy = null;
    if (databaseOpened) {
      await firebaseUsersRequests.close();
      await firebaseReportsRequests.close();
      await sosRequests.close();
      await firestoreSupplyRequests.close();
      firestoreSupplyService?.close();
      firestoreSupplyService = null;
      sosEventService?.close();
      sosEventService = null;
      firebaseAdminAuth?.close();
      firebaseAdminAuth = null;
      configuredAdminAuthMode = 'sqlite';
      firebaseUsersService?.close();
      firebaseReportsReader?.close();
      final store = notificationService?.store;
      if (store is FirestoreNotificationStore) store.client.close();
      reverseGeocodingService?.client.close();
      reverseGeocodingService?.state.dispose();
      firebaseUsersService = null;
      firebaseReportsReader = null;
      notificationService = null;
      reverseGeocodingService = null;
      DatabaseService.instance.close();
    }
  }
}

Future<void> _initializeProductionServices(Map<String, String> env) async {
  await initializeFirebaseBusinessServices(env);
  reverseGeocodingService = createReverseGeocodingService(env);
  notificationService = await createNotificationServiceFromEnvironment(
    environment: env,
  );
}

/// Shared composition root, also used by the strictly local, no-SQLite launcher.
Future<void> initializeFirebaseBusinessServices(Map<String, String> env) async {
  configuredAdminAuthMode = adminAuthMode(env);
  firebaseAdminAuth = await createFirebaseAdminAuth(env);
  firestoreSupplyService = await createFirestoreSupplyService(
    env,
    firebaseAdminAuth,
  );
  final cloud = configuredAdminAuthMode == 'firebase';
  final emulator = cloud && env['FIREBASE_ADMIN_ENV'] == 'emulator'
      ? Uri.parse('http://127.0.0.1:9099')
      : null;
  sosEventService = await createSosEventService(
    environment: env,
    sessions: adminSessions,
    adminExists: (id) async => (await DatabaseService.instance.select(
      'SELECT id FROM admins WHERE id=?',
      [id],
    )).isNotEmpty,
    adminGuard: cloud ? SosAdminGuard.firebase(firebaseAdminAuth!) : null,
    approvedReaderClientFactory: cloud
        ? () => createFirebaseBusinessReader(env)
        : null,
    approvedWriterClientFactory: emulator != null
        ? () => createFirebaseBusinessReader(env)
        : null,
    emulator: emulator,
  );
  firebaseUsersService = await createFirebaseUsersServiceFromEnvironment(
    environment: env,
    authenticatedClientFactory: cloud
        ? () => createFirebaseBusinessReader(env)
        : null,
    emulator: emulator,
  );
  firebaseReportsReader = await createFirebaseReportsReaderFromEnvironment(
    environment: env,
    authenticatedClientFactory: cloud
        ? () => createFirebaseBusinessReader(env)
        : null,
    emulator: emulator,
  );
}

/// Selected cloud requests use bounded pools after JSON parsing;
/// SQLite writers stay ordered. Shutdown drains cloud work before releasing DB.
Future<void> serveRequests(
  HttpServer server, {
  Set<String>? allowedTypes,
}) async {
  try {
    await for (final request in server) {
      await handleRequest(request, allowedTypes: allowedTypes);
    }
  } finally {
    await firebaseUsersRequests.close();
    await firebaseReportsRequests.close();
    await sosRequests.close();
    await firestoreSupplyRequests.close();
  }
}

///共用：CORS Header

/// Set only by the separate staging process; legacy entry points keep defaults.
String? stagingCorsOrigin;
Set<String>? deploymentCorsOrigins;

void setCorsHeaders(HttpRequest request) {
  if (deploymentCorsOrigins != null) {
    final origin = request.headers.value('origin');
    if (origin != null && deploymentCorsOrigins!.contains(origin)) {
      request.response.headers.set('Access-Control-Allow-Origin', origin);
    } else {
      request.response.headers.removeAll('Access-Control-Allow-Origin');
    }
    request.response.headers.set('Vary', 'Origin');
  } else {
    request.response.headers.set(
      'Access-Control-Allow-Origin',
      stagingCorsOrigin ?? '*',
    );
  }

  request.response.headers.set(
    'Access-Control-Allow-Methods',

    'GET, POST, OPTIONS',
  );

  request.response.headers.set(
    'Access-Control-Allow-Headers',

    'Origin, Content-Type, Accept, Authorization, ngrok-skip-browser-warning',
  );

  request.response.headers.set('Access-Control-Max-Age', '86400');
}

/// 共用：JSON 回應

Future<void> sendJson(
  HttpRequest request,

  int statusCode,

  Map<String, dynamic> data,
) async {
  setCorsHeaders(request);

  request.response
    ..statusCode = statusCode
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(data));

  await request.response.close();
}

///共用：產生 Token

String generateToken() {
  return AdminSessionStore.generateToken();
}

/// 主請求入口

Future<void> handleRequest(
  HttpRequest request, {
  Set<String>? allowedTypes,
}) async {
  // URLs can contain PII or cursors. Do not log paths or query strings.
  print("INCOMING REQUEST: ${request.method}");

  setCorsHeaders(request);

  if (request.method == 'OPTIONS') {
    request.response.statusCode = HttpStatus.noContent;

    await request.response.close();

    return;
  }

  if (request.method != 'POST') {
    sendJson(request, HttpStatus.methodNotAllowed, {
      "success": false,

      "message": "Only POST supported",
    });

    return;
  }

  try {
    final body = await utf8.decoder.bind(request).join();

    // Do not log request bodies: login contains credentials.

    if (body.trim().isEmpty) {
      sendJson(request, HttpStatus.badRequest, {
        "success": false,

        "message": "Empty body",
      });

      return;
    }

    final jsonData = jsonDecode(body);
    if (jsonData is! Map<String, dynamic> ||
        jsonData['type'] is! String ||
        (jsonData['type'] as String).isEmpty) {
      await sendJson(request, HttpStatus.badRequest, {
        'success': false,
        'code': 'INVALID_REQUEST',
        'message': 'A JSON object with a non-empty type is required',
      });
      return;
    }

    final type = jsonData['type'];
    // Non-sensitive capability check: no paths, identities, credentials or cloud IO.
    if (type == 'getServiceStatus') {
      var sqlite = allowedTypes == null;
      if (sqlite) {
        try {
          await DatabaseService.instance.select('SELECT 1 FROM users LIMIT 1');
        } catch (_) {
          sqlite = false;
        }
      }
      await sendJson(request, 200, {
        'success': true,
        'data': {
          'http': true,
          'sqlite': sqlite,
          'adminAuthMode': configuredAdminAuthMode,
          'displayArea': localDemoArea,
          'demoDataset': localDemoArea == null ? null : 'puli',
          'notifications': notificationService != null,
          'sosEvents': sosEventService?.readsEnabled ?? false,
          'firestoreSupply': firestoreSupplyService?.readsEnabled ?? false,
          'firestoreReports': firebaseReportsReader != null,
          'firestoreReportsState': firebaseReportsReader == null
              ? 'disabled'
              : 'configured_not_verified',
        },
      });
      return;
    }
    if (allowedTypes != null && !allowedTypes.contains(type)) {
      await sendJson(request, 404, {
        'success': false,
        'code': 'ROUTE_NOT_AVAILABLE',
        'message': 'Route is unavailable in this test server',
      });
      return;
    }
    if (configuredAdminAuthMode == 'firebase') {
      if (healthHandlingTypes.contains(type)) {
        await firestoreSupplyRequests.dispatch(
          () async {
            try {
              final supply = firestoreSupplyService;
              if (supply == null || firebaseReportsReader == null)
                throw const SupplyException(503, 'HEALTH_SERVICE_DISABLED');
              final service = HealthHandlingService(
                supply.store,
                supply.auth,
                writesEnabled:
                    Platform.environment['HEALTH_HANDLING_ENABLED'] == 'true' &&
                    supply.writesEnabled &&
                    Platform.environment['FIREBASE_ADMIN_ENV'] == 'emulator',
              );
              final result = await service.execute(
                request.headers.value(HttpHeaders.authorizationHeader),
                jsonData,
              );
              await sendJson(request, 200, {
                'success': true,
                'source': 'firestore',
                'data': result,
              });
            } on FirebaseAdminException catch (e) {
              await sendJson(request, e.statusCode, {
                'success': false,
                'code': e.code,
              });
            } on SupplyException catch (e) {
              await sendJson(request, e.statusCode, {
                'success': false,
                'code': e.code,
                'message': e.message,
              });
            }
          },
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'code': 'HEALTH_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'code': 'HEALTH_UNAVAILABLE',
          }),
        );
        return;
      }
      if (supplyApiTypes.contains(type)) {
        await firestoreSupplyRequests.dispatch(
          () => handleFirestoreSupply(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'source': 'firestore',
            'code': 'SUPPLY_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'source': 'firestore',
            'code': 'SUPPLY_UNAVAILABLE',
          }),
        );
        return;
      }
      if (const {
        'getNotificationRecipients',
        'sendNotification',
        'getSentNotifications',
      }.contains(type)) {
        await notificationRequests.dispatch(
          () => handleNotification(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'code': 'NOTIFICATION_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'code': 'NOTIFICATION_UNCONFIRMED',
          }),
        );
        return;
      }
      const available = {
        'getWeatherData',
        'login',
        'getFirebaseUsers',
        'getFirebaseUserById',
        'searchFirebaseUsers',
        'getFirebaseHealthReports',
        'getFirebaseSosReports',
        'getFirebaseHealthReportById',
        'getFirestoreDashboard',
        'getSosEvents',
        'getSosEventById',
        'getSosEventActions',
        'startSosEventProcessing',
        'completeSosEventProcessing',
        'getAllUsers',
        'getUser',
        'searchUsers',
        'getHealthReportsByAdmin',
        'getAllReports',
        'getReports',
        'searchReports',
      };
      if (!available.contains(type)) {
        await sendJson(request, 409, {
          'success': false,
          'code': 'API_NOT_MIGRATED',
          'message':
              'This SQLite operation is unavailable in Firebase administrator mode',
        });
        return;
      }
      if (const [
        'login',
        'getFirestoreDashboard',
        'getAllUsers',
        'getUser',
        'searchUsers',
        'getHealthReportsByAdmin',
        'getAllReports',
        'getReports',
        'searchReports',
      ].contains(type)) {
        await firebaseUsersRequests.dispatch(
          () => handleFirebaseBusiness(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'code': 'FIREBASE_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'code': 'FIREBASE_UNAVAILABLE',
          }),
        );
        return;
      }
    }

    if (configuredAdminAuthMode == 'sqlite' &&
        !DatabaseService.instance.allowLegacyInventoryWrites &&
        const ['allocate', 'dispatch', 'cancelAllocation'].contains(type)) {
      await sendJson(request, 409, {
        'success': false,
        'message': '單中心模式已停用舊 allocate/dispatch 寫入，請使用物資需求與義工取貨流程',
      });
      return;
    }

    print('REQUEST ROUTE SELECTED');

    /// API 分流

    switch (type) {
      case 'getSosEvents':
      case 'getSosEventById':
      case 'getSosEventActions':
      case 'startSosEventProcessing':
      case 'completeSosEventProcessing':
        await sosRequests.dispatch(
          () => handleSosEventTransition(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'source': 'firestore',
            'code': closing ? 'SOS_SHUTTING_DOWN' : 'SOS_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'source': 'firestore',
            'code': 'SOS_UNAVAILABLE',
          }),
        );
        break;
      case 'getFirebaseHealthReports':
      case 'getFirebaseSosReports':
      case 'getFirebaseHealthReportById':
        await firebaseReportsRequests.dispatch(
          () => handleFirebaseReports(jsonData, request),
          onUnavailable: (closing) async {
            request.response.headers.set(
              HttpHeaders.cacheControlHeader,
              'no-store',
            );
            await sendJson(request, closing ? 503 : 429, {
              'success': false,
              'source': 'firestore',
              'code': closing
                  ? 'FIREBASE_REPORTS_SHUTTING_DOWN'
                  : 'FIREBASE_REPORTS_BUSY',
              'message': 'Firebase report queries temporarily unavailable',
            });
          },
          onFailure: () async {
            try {
              await sendJson(request, 503, {
                'success': false,
                'source': 'firestore',
                'code': 'FIREBASE_REPORTS_UNAVAILABLE',
                'message': 'Report query unavailable',
              });
            } catch (_) {
              try {
                await request.response.close();
              } catch (_) {
                /* Disconnected. */
              }
            }
          },
        );
        break;
      case 'getFirebaseUsers':
      case 'getFirebaseUserById':
      case 'searchFirebaseUsers':
        await firebaseUsersRequests.dispatch(
          () => handleFirebaseUsers(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'source': 'firestore',
            'code': closing
                ? 'FIREBASE_USERS_SHUTTING_DOWN'
                : 'FIREBASE_USERS_BUSY',
            'message': 'Firebase user queries are temporarily unavailable',
          }),
          onFailure: () async {
            try {
              await sendJson(request, 503, {
                'success': false,
                'source': 'firestore',
                'code': 'FIREBASE_USERS_UNAVAILABLE',
                'message': 'User query unavailable',
              });
            } catch (_) {
              try {
                await request.response.close();
              } catch (_) {
                /* Disconnected. */
              }
            }
          },
        );
        break;
      case 'createStationTransfer':
      case 'shipStationTransfer':
      case 'receiveStationTransfer':
      case 'getStationTransfers':
      case 'getStationInventory':
        await handleStationTransfer(jsonData, request);
        break;

      case 'healthReport':
        await handleHealthReport(jsonData, request);

        break;

      case 'login':
        await handleLogin(jsonData, request);

        break;

      case 'getWeatherData':
        await weatherRequests.dispatch(
          () => handleWeatherData(jsonData, request),
          onUnavailable: (closing) => sendJson(request, closing ? 503 : 429, {
            'success': false,
            'code': 'WEATHER_BUSY',
          }),
          onFailure: () => sendJson(request, 503, {
            'success': false,
            'code': 'WEATHER_UNAVAILABLE',
          }),
        );
        break;
      case 'reverseGeocode':
        await handleReverseGeocode(jsonData, request);
        break;

      case 'getNotificationRecipients':
      case 'sendNotification':
      case 'getSentNotifications':
        await handleNotification(jsonData, request);
        break;

      case 'assignSupplyRequestVolunteer':
        await handleAssignSupplyRequestVolunteer(jsonData, request);
        break;

      case 'adminDispatchSupplyRequest':
      case 'adminCompleteSupplyRequest':
        await handleAdminSupplyDelivery(jsonData, request);
        break;

      case 'batchReserveSupplyRequests':
      case 'batchDispatchSupplyRequests':
      case 'batchCompleteSupplyRequests':
      case 'getSupplyRequestReviews':
      case 'reviewSupplyRequest':
        await handleSupplyBatchAndReview(jsonData, request);
        break;

      case 'getAllReports':
        await handleGetAllReports(request);

        break;

      case 'getReports':
        await handleGetReports(request);

        break;

      case 'getUser':
        await handleGetUser(jsonData, request);

        break;

      case 'getAllUsers':
        await handleGetAllUsers(request);

        break;

      case 'searchUsers':
        await handleSearchUsers(jsonData, request);

        break;

      case 'searchReports':
        await handleSearchReports(jsonData, request);

        break;

      case 'getInventory':
        await handleGetInventory(request);

        break;

      case 'addInventory':
        await handleAddInventory(jsonData, request);

        break;

      case 'updateStock':
        await handleUpdateStock(jsonData, request);

        break;

      case 'updateNeeded':
        await handleUpdateNeeded(jsonData, request);

        break;

      case 'allocate':
        await handleAllocate(jsonData, request);

        break;

      case 'getAllocations':
        await handleGetAllocations(request);

        break;

      case 'dispatch':
        await handleDispatch(jsonData, request);

        break;

      case 'getDispatches':
        await handleGetDispatches(request);

        break;

      case 'addSupplyRequest':
        await handleAddSupplyRequest(jsonData, request);

        break;

      case 'getSupplyRequestDetails':
        await handleGetSupplyRequestDetails(request);

        break;

      case 'getStations':
        await handleGetStations(request);
        break;

      case 'getRequestsByAdmin':
        await handleGetRequestsByAdmin(jsonData, request);

        break;

      case 'addEmergencyRequest':
        await handleAddEmergencyRequest(jsonData, request);

        break;

      case 'getEmergencyRequestsByAdmin':
        await handleGetEmergencyRequestsByAdmin(jsonData, request);

        break;

      case 'updateEmergencyStatus':
        await handleUpdateEmergencyStatus(jsonData, request);

        break;

      case 'getHealthReportsByAdmin':
        await handleGetHealthReportsByAdmin(jsonData, request);

        break;

      case 'getVictimDashboard':
        await handleGetVictimDashboard(jsonData, request);

        break;

      case 'dispatchSupplyRequest':
        await handleDispatchSupplyRequest(jsonData, request);

        break;

      case 'claimSupplyRequest':
        await handleClaimSupplyRequest(request, jsonData);

        break;

      case 'getPendingSupplyRequests':
        await handleGetPendingSupplyRequests(jsonData, request);

        break;

      case 'deleteInventory':
        await handleDeleteInventory(jsonData, request);

        break;

      case 'cancelAllocation':
        await handleCancelAllocation(jsonData, request);

        break;

      case 'cancelSupplyRequestClaim':
        await handleCancelSupplyRequestClaim(request, jsonData);

        break;

      case 'reserveSupplyRequest':
        await handleReserveSupplyRequest(request, jsonData);

        break;

      case 'completeSupplyRequest':
        await handleCompleteSupplyRequest(jsonData, request);

        break;

      case 'autoAssignSupplyRequest':
        await handleAutoAssignSupplyRequest(jsonData, request);

        break;

      case 'getVolunteerClaims':
        await handleGetVolunteerClaims(jsonData, request);

        break;
      case 'getVolunteerHistory':
        await handleGetVolunteerHistory(jsonData, request);

        break;

      default:
        sendJson(request, HttpStatus.badRequest, {
          "success": false,

          "message": "Unknown type",
        });
    }
  } catch (e) {
    // Invalid JSON may contain credentials/PII; never print its source.
    print('SERVER ERROR: invalid request');

    sendJson(request, HttpStatus.badRequest, {
      "success": false,

      "code": "INVALID_REQUEST",

      "message": "Invalid request",
    });
  }
}

Future<void> handleFirestoreSupply(
  Map<String, dynamic> input,
  HttpRequest request,
) async {
  request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
  try {
    final service = firestoreSupplyService;
    final bearer = request.headers.value(HttpHeaders.authorizationHeader);
    if (service == null) {
      final auth = firebaseAdminAuth;
      if (auth == null)
        throw const FirebaseAdminException(503, 'FIREBASE_ADMIN_DISABLED');
      await auth.authenticate(bearer, permission: 'supply.read');
      throw const SupplyException(503, 'SUPPLY_DISABLED');
    }
    final result = await service.execute(bearer, input);
    await sendJson(request, 200, {
      'success': true,
      'source': 'firestore',
      if (supplyReadTypes.contains(input['type']))
        ...result
      else ...{
        'data': result,
        'message':
            const {
              'startMeshReportProcessing',
              'completeMeshReportProcessing',
            }.contains(input['type'])
            ? '操作已確認，請重新查詢回報處理紀錄'
            : '操作已確認，請重新查詢最新庫存',
      },
    });
  } on SupplyException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': error.message,
    });
  } on FirebaseAdminException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'source': 'firestore',
      'code': 'SUPPLY_UNAVAILABLE',
    });
  }
}

/// createdBy is audit input only; existing login does not authenticate requests.
Future<void> handleStationTransfer(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  String requiredText(String key) {
    final value = data[key];
    if (value is! String || value.trim().isEmpty) {
      throw StationTransferException('$key 必須是非空字串');
    }
    return value.trim();
  }

  int requiredInt(String key) {
    final value = data[key];
    if (value is! int || value <= 0) {
      throw StationTransferException('$key 必須是大於 0 的整數');
    }
    return value;
  }

  try {
    final service = StationTransferService(DatabaseService.instance);
    Object result;
    String message;
    switch (data['type']) {
      case 'createStationTransfer':
        result = service.create(
          fromStationId: data.containsKey('fromStationId')
              ? requiredText('fromStationId')
              : 'OFFICE001',
          toStationId: requiredText('toStationId'),
          itemId: requiredInt('itemId'),
          qty: requiredInt('qty'),
          createdBy: requiredText('createdBy'),
        );
        message = '調度已建立，來源庫存已預留';
        break;
      case 'shipStationTransfer':
        result = service.ship(requiredText('transferId'));
        message = '已確認出貨，目的據點尚未入庫';
        break;
      case 'receiveStationTransfer':
        result = service.receive(requiredText('transferId'));
        message = '已確認收貨，目的據點庫存已增加';
        break;
      case 'getStationInventory':
        result = service.getStationInventory(requiredText('stationId'));
        message = '據點庫存查詢成功';
        break;
      case 'getStationTransfers':
        result = await service.getTransfers(
          stationId: data['stationId'] == null
              ? null
              : requiredText('stationId'),
          status: data['status'] == null ? null : requiredText('status'),
        );
        message = '查詢成功';
        break;
      default:
        throw StationTransferException('Unknown type');
    }
    await sendJson(request, 200, {
      'success': true,
      'message': message,
      'data': result,
    });
  } on StationTransferException catch (e) {
    await sendJson(request, e.statusCode, {
      'success': false,
      'message': e.message,
    });
  } catch (e) {
    print('STATION TRANSFER ERROR: $e');
    await sendJson(request, 500, {
      'success': false,
      'message': '調度處理失敗，請檢查伺服器記錄',
    });
  }
}

Future<void> handleHealthReport(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    print("1. ENTER handler");

    final report = HealthReport.fromJson({
      ...jsonData,
      'receivedAt': DateTime.now().toIso8601String(),
    });

    print("2. BEFORE DB");

    await DatabaseService.instance.insertHealthReport(report);

    print("3. AFTER DB");

    sendJson(request, 200, {"success": true, "message": "Saved"});

    print("4. AFTER RESPONSE");
  } catch (e, stack) {
    print("ERROR: $e");

    print(stack);

    try {
      sendJson(request, 500, {"success": false, "message": e.toString()});
    } catch (err) {
      print(" FAILED TO SEND ERROR RESPONSE: $err");
    }
  }
}

/// 登入（含 Token）

Future<void> handleLogin(
  Map<String, dynamic> jsonData,
  HttpRequest request,
) async {
  final username = jsonData['username'];

  final password = jsonData['password'];

  // 從資料庫查出該帳號完整的資訊

  final result = await DatabaseService.instance.select(
    'SELECT * FROM admins WHERE username = ? AND password = ?',

    [username, password],
  );

  if (result.isNotEmpty) {
    final adminRow = result.first;

    sendJson(request, 200, {
      "success": true,

      "token": adminSessions.create(adminRow['id'] as int),

      "username": adminRow['username'],

      "zoneId": adminRow['zoneId'], // 回傳這帳號管哪裡
    });
  } else {
    sendJson(request, 403, {"success": false, "message": "帳號密碼錯誤"});
  }
}

/// 取得所有回報

Future<void> handleGetReports(HttpRequest request) async {
  final reports = await DatabaseService.instance.getAllReports();

  sendJson(request, HttpStatus.ok, {
    "success": true,

    "data": reports.map((r) => r.toJson()).toList(),
  });
}

/// 取得單一使用者

Future<void> handleGetUser(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final id = jsonData['id'];

  final user = await DatabaseService.instance.getUser(id);

  if (user == null) {
    sendJson(request, HttpStatus.notFound, {
      "success": false,

      "message": "User not found",
    });

    return;
  }

  sendJson(request, HttpStatus.ok, {"success": true, "data": user.toMap()});
}

/// 取得全部使用者

Future<void> handleGetAllUsers(HttpRequest request) async {
  try {
    final users = await DatabaseService.instance.getAllUsers();

    sendJson(request, HttpStatus.ok, {
      "success": true,

      "data": users.map((u) => u.toMap()).toList(),
    });
  } catch (e) {
    print("SERVER ERROR: $e");

    sendJson(request, HttpStatus.internalServerError, {
      "success": false,

      "message": "Server error",
    });
  }
}

Future<void> handleGetAllReports(HttpRequest request) async {
  final reports = await DatabaseService.instance.getAllReports();

  sendJson(request, HttpStatus.ok, {
    "success": true,

    "data": reports.map((r) => r.toJson()).toList(),
  });
}

Future<void> handleSearchReports(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final keyword = jsonData['keyword'] ?? '';

  final results = await DatabaseService.instance.searchReports(keyword);

  sendJson(request, HttpStatus.ok, {"success": true, "data": results});
}

Future<void> handleSearchUsers(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final keyword = jsonData['keyword'] ?? '';

  final results = await DatabaseService.instance.searchUsers(keyword);

  sendJson(request, HttpStatus.ok, {"success": true, "data": results});
}

//查inventory

Future<void> handleGetInventory(HttpRequest request) async {
  try {
    final items = await DatabaseService.instance.getAllInventory();
    await sendJson(request, 200, {"success": true, "data": items});
  } catch (e) {
    await sendInventoryError(request, e);
  }
}

String inventoryText(Map<String, dynamic> data, String key) {
  final value = data[key];
  if (value is! String || value.trim().isEmpty) {
    throw InventoryException('$key 必須是非空字串');
  }
  return value.trim();
}

int inventoryInt(
  Map<String, dynamic> data,
  String key, {
  bool allowZero = false,
}) {
  final value = data[key];
  if (value is! int || (allowZero ? value < 0 : value <= 0)) {
    throw InventoryException('$key 必須是${allowZero ? '非負' : '大於 0 的'}整數');
  }
  return value;
}

Future<void> sendInventoryError(HttpRequest request, Object error) async {
  if (error is InventoryException) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'message': error.message,
    });
  } else {
    print('INVENTORY ERROR: $error');
    await sendJson(request, 500, {
      'success': false,
      'message': '庫存處理失敗，請檢查伺服器記錄',
    });
  }
}

//新增物資

Future<void> handleAddInventory(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    await DatabaseService.instance.addInventory(
      name: inventoryText(jsonData, 'name'),
      category: inventoryText(jsonData, 'category'),
      unit: inventoryText(jsonData, 'unit'),
      stockQty: inventoryInt(jsonData, 'stockQty'),
      neededQty: inventoryInt(
        {'neededQty': jsonData['neededQty'] ?? 0},
        'neededQty',
        allowZero: true,
      ),
    );
    await sendJson(request, 200, {
      "success": true,
      "message": "Inventory added",
    });
  } catch (e) {
    await sendInventoryError(request, e);
  }
}

//補貨

Future<void> handleUpdateStock(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    await DatabaseService.instance.addStock(
      inventoryInt(jsonData, 'itemId'),
      inventoryInt(jsonData, 'qty'),
    );
    await sendJson(request, 200, {"success": true, "message": "Stock updated"});
  } catch (e) {
    await sendInventoryError(request, e);
  }
}

//更新需求量

Future<void> handleUpdateNeeded(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  DatabaseService.instance.updateNeeded(
    jsonData['itemId'],

    jsonData['neededQty'],
  );

  sendJson(request, 200, {"success": true, "message": "Needed updated"});
}

//分配物資

Future<void> handleAllocate(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  await DatabaseService.instance.allocate(
    itemId: jsonData['itemId'],

    zoneId: jsonData['zoneId'],

    qty: jsonData['qty'],
  );

  sendJson(request, 200, {"success": true, "message": "Allocated"});
}

//查allocation

Future<void> handleGetAllocations(HttpRequest request) async {
  final data = await DatabaseService.instance.getAllocations();

  print("DEBUG allocations: $data");

  sendJson(request, 200, {"success": true, "data": data});
}

//出貨

Future<void> handleDispatch(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  await DatabaseService.instance.dispatch(
    allocationId: jsonData['allocationId'],
  );

  sendJson(request, 200, {"success": true, "message": "Dispatched"});
}

//查出貨紀錄

Future<void> handleGetDispatches(HttpRequest request) async {
  final data = await DatabaseService.instance.getDispatches();

  sendJson(request, 200, {"success": true, "data": data});
}

//處理物資需求

Future<void> handleAddSupplyRequest(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    if (jsonData['requestId'] == null ||
        jsonData['userId'] == null ||
        jsonData['itemId'] == null ||
        jsonData['qty'] == null) {
      sendJson(request, 400, {
        "success": false,

        "message": "missing required fields",
      });

      return;
    }

    await DatabaseService.instance.insertSupplyRequest(
      SupplyRequest(
        requestId: inventoryText(jsonData, 'requestId'),

        userId: inventoryText(jsonData, 'userId'),

        itemId: inventoryInt(jsonData, 'itemId'),

        qty: inventoryInt(jsonData, 'qty'),

        lat: ReportLocation.latitude(jsonData['lat']),

        lng: ReportLocation.longitude(jsonData['lng']),
        address: jsonData['address']?.toString(),
        reportedAt: ReportLocation.time(jsonData['reportedAt']),

        receiverAdminId: jsonData['receiverAdminId'],

        hopCount: jsonData['hopCount'] ?? 0,

        status: 'pending',

        createdAt: DateTime.now(),

        receivedAt: DateTime.now(),
      ),
    );

    sendJson(request, 200, {"success": true, "message": "request saved"});
  } on InventoryException catch (e) {
    await sendInventoryError(request, e);
  } catch (e) {
    await sendJson(request, 500, {"success": false, "message": e.toString()});
  }
}

Future<void> handleGetStations(HttpRequest request) async {
  try {
    final data = await DatabaseService.instance.getStations();
    await sendJson(request, 200, {'success': true, 'data': data});
  } catch (e) {
    print('GET STATIONS ERROR: $e');
    await sendJson(request, 500, {
      'success': false,
      'message': '據點查詢失敗，請檢查伺服器記錄',
    });
  }
}

Future<void> handleGetSupplyRequestDetails(HttpRequest request) async {
  final data = await DatabaseService.instance.getSupplyRequestDetails();

  sendJson(request, 200, {"success": true, "data": data});
}

Future<void> handleGetRequestsByAdmin(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final receiverAdminId = jsonData['receiverAdminId'];

  final data = await DatabaseService.instance.getRequestsByAdmin(
    receiverAdminId,
  );

  sendJson(request, 200, {"success": true, "data": data});
}

Future<void> handleAddEmergencyRequest(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  await DatabaseService.instance.insertEmergencyRequest(
    EmergencyRequest.fromJson({
      ...jsonData,

      'receivedAt': DateTime.now().toIso8601String(),
    }),
  );

  sendJson(request, 200, {
    "success": true,

    "message": "emergency request saved",
  });
}

Future<void> handleGetEmergencyRequestsByAdmin(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final receiverAdminId = jsonData['receiverAdminId'];

  final data = await DatabaseService.instance.getEmergencyRequestsByAdmin(
    receiverAdminId,
  );

  sendJson(request, 200, {"success": true, "data": data});
}

Future<void> handleUpdateEmergencyStatus(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  await DatabaseService.instance.updateEmergencyStatus(
    jsonData['emergencyId'],

    jsonData['status'],
  );

  sendJson(request, 200, {
    "success": true,

    "message": "emergency status updated",
  });
}

Future<void> handleGetHealthReportsByAdmin(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final receiverAdminId = jsonData['receiverAdminId'];

  final reports = await DatabaseService.instance.getHealthReportsByAdmin(
    receiverAdminId,
  );

  sendJson(request, 200, {
    "success": true,

    "data": reports.map((r) => r.toJson()).toList(),
  });
}

Future<void> handleGetVictimDashboard(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  final receiverAdminId = jsonData['receiverAdminId'];

  final data = await DatabaseService.instance.getVictimDashboard(
    receiverAdminId,
  );

  sendJson(request, 200, {"success": true, "data": data});
}

Future<void> handleDispatchSupplyRequest(
  Map<String, dynamic> jsonData,
  HttpRequest request,
) async {
  try {
    final requestId = jsonData['requestId']?.toString();
    final volunteerId = jsonData['volunteerId']?.toString();
    final stationId = jsonData['stationId']?.toString();
    if (requestId == null ||
        requestId.isEmpty ||
        volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, 400, {
        'success': false,
        'message': 'requestId、volunteerId、stationId 為必填',
      });
      return;
    }
    final service = SupplyRequestService(DatabaseService.instance);
    final result = await service.dispatchSupplyRequest(
      requestId: requestId,
      volunteerId: volunteerId,
      stationId: stationId,
    );
    sendJson(request, 200, {
      'success': true,
      'message': '確認取貨成功',
      'data': result,
    });
  } catch (e) {
    sendJson(request, 400, {'success': false, 'message': e.toString()});
  }
}

Future<void> handleClaimSupplyRequest(
  HttpRequest request,

  Map<String, dynamic> data,
) async {
  try {
    final requestId = data['requestId']?.toString();

    final volunteerId = data['volunteerId']?.toString();

    final stationId = data['stationId']?.toString();

    // 檢查必要資料

    if (requestId == null ||
        requestId.isEmpty ||
        volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,

        'message': 'requestId、volunteerId、stationId 為必填',
      });

      return;
    }

    // 建立 Service

    final service = SupplyRequestService(DatabaseService.instance);

    // 執行認領

    await service.claimSupplyRequest(
      requestId: requestId.toString(),

      volunteerId: volunteerId.toString(),

      stationId: stationId.toString(),
    );

    // 成功

    sendJson(request, HttpStatus.ok, {
      'success': true,

      'message': '認領成功',

      'requestId': requestId,

      'volunteerId': volunteerId,
    });
  } catch (e) {
    // 失敗

    sendJson(request, HttpStatus.badRequest, {
      'success': false,

      'message': e.toString(),
    });
  }
}

Future<void> handleNotification(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  try {
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    final sending = data['type'] == 'sendNotification';
    final permission = sending ? 'notifications.send' : 'notifications.read';
    Object actor;
    Future<void> recheck() async {
      if (configuredAdminAuthMode == 'firebase') {
        final auth = firebaseAdminAuth;
        if (auth == null)
          throw const FirebaseAdminException(503, 'FIREBASE_AUTH_DISABLED');
        final principal = await auth.authenticate(
          header,
          permission: permission,
        );
        if (sending && data['audience'] == 'broadcast')
          principal.require('notifications.broadcast');
      } else {
        final session = adminSessions.authenticate(header);
        if (session == null)
          throw const NotificationException(
            401,
            'ADMIN_SESSION_REQUIRED',
            '需要管理員登入',
          );
        if ((await DatabaseService.instance.select(
          'SELECT id FROM admins WHERE id=?',
          [session.adminId],
        )).isEmpty) {
          throw const NotificationException(403, 'ADMIN_DISABLED', '管理員帳號已不存在');
        }
      }
    }

    await recheck();
    if (configuredAdminAuthMode == 'firebase') {
      actor = await firebaseAdminAuth!.authenticate(
        header,
        permission: permission,
      );
    } else {
      actor = adminSessions.authenticate(header)!.adminId;
    }
    final service = notificationService;
    if (service == null)
      throw const NotificationException(
        503,
        'NOTIFICATIONS_DISABLED',
        '通知發布尚未啟用',
      );
    final result = switch (data['type']) {
      'getNotificationRecipients' => await service.recipients(actor, data),
      'sendNotification' => await service.send(actor, data, recheck: recheck),
      _ => await service.sent(actor, data),
    };
    await recheck();
    await sendJson(request, 200, {
      'success': true,
      'message': data['type'] == 'sendNotification'
          ? '通知已發布（不代表已送達或已讀）'
          : '查詢成功',
      'data': notificationJson(result),
    });
  } on FirebaseAdminException catch (e) {
    await sendJson(request, e.statusCode, {'success': false, 'code': e.code});
  } on NotificationException catch (e) {
    await sendJson(request, e.statusCode, {
      'success': false,
      'code': e.code,
      'message': e.message,
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'code': 'NOTIFICATION_UNCONFIRMED',
      'message': '通知操作未確認，請使用相同 clientRequestId 重試或查詢紀錄',
    });
  }
}

Future<void> handleSupplyBatchAndReview(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  final session = adminSessions.authenticate(
    request.headers.value(HttpHeaders.authorizationHeader),
  );
  if (session == null) {
    await sendJson(request, 401, {
      'success': false,
      'message': '需要有效的管理員 Bearer Token，請重新登入',
    });
    return;
  }
  if ((await DatabaseService.instance.select(
    'SELECT id FROM admins WHERE id=?',
    [session.adminId],
  )).isEmpty) {
    await sendJson(request, 403, {'success': false, 'message': '管理員帳號已不存在'});
    return;
  }
  try {
    final service = SupplyRequestService(DatabaseService.instance);
    final type = data['type'];
    if (data.containsKey('stationId') && data['stationId'] != 'OFFICE001') {
      throw InventoryException('僅支援 OFFICE001', 400);
    }
    if (type == 'getSupplyRequestReviews' || type == 'reviewSupplyRequest') {
      final id = data['requestId'];
      if ((type == 'reviewSupplyRequest' || data.containsKey('requestId')) &&
          (id is! String || id.trim().isEmpty)) {
        throw InventoryException('requestId 必須為非空字串', 400);
      }
      if (type == 'getSupplyRequestReviews') {
        final rows = await service.getSupplyRequestReviews(
          adminId: session.adminId,
          requestId: id as String?,
        );
        await sendJson(request, 200, {'success': true, 'data': rows});
      } else {
        if (data['decision'] is! String || data['note'] is! String) {
          throw InventoryException('decision、note 必須為字串', 400);
        }
        final result = await service.reviewSupplyRequest(
          adminId: session.adminId,
          requestId: id as String,
          decision: data['decision'] as String,
          note: data['note'] as String,
        );
        await sendJson(request, 200, {
          'success': true,
          'message': '審核處理完成',
          'data': result,
        });
      }
      return;
    }
    final ids = data['requestIds'];
    if (ids is! List || ids.any((id) => id is! String)) {
      throw InventoryException('requestIds 必須為字串陣列', 400);
    }
    final action = type == 'batchReserveSupplyRequests'
        ? 'reserve'
        : type == 'batchDispatchSupplyRequests'
        ? 'dispatch'
        : 'complete';
    final result = await service.batchSupplyRequests(
      adminId: session.adminId,
      action: action,
      requestIds: List<String>.from(ids),
    );
    await sendJson(request, 200, {
      'success': result['failed'] == 0,
      'message': '批次處理完成，請逐筆確認 results',
      'data': result,
    });
  } catch (e) {
    await sendJson(request, e is InventoryException ? e.statusCode : 409, {
      'success': false,
      'message': e.toString(),
      if (e is SupplyReviewRequired) 'anomalyReasons': e.reasons,
    });
  }
}

Future<void> handleAdminSupplyDelivery(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  final session = adminSessions.authenticate(
    request.headers.value(HttpHeaders.authorizationHeader),
  );
  if (session == null) {
    await sendJson(request, 401, {
      'success': false,
      'message': '需要有效的管理員 Bearer Token，請重新登入',
    });
    return;
  }
  final admins = await DatabaseService.instance.select(
    'SELECT id FROM admins WHERE id = ?',
    [session.adminId],
  );
  if (admins.isEmpty) {
    await sendJson(request, 403, {'success': false, 'message': '管理員帳號已不存在'});
    return;
  }
  final requestId = data['requestId'];
  if (requestId is! String ||
      requestId.trim().isEmpty ||
      (data.containsKey('stationId') && data['stationId'] != 'OFFICE001')) {
    await sendJson(request, 400, {
      'success': false,
      'message': 'requestId 必須為非空字串；stationId 僅支援 OFFICE001',
    });
    return;
  }
  try {
    final service = SupplyRequestService(DatabaseService.instance);
    final dispatch = data['type'] == 'adminDispatchSupplyRequest';
    final result = dispatch
        ? await service.adminDispatchSupplyRequest(
            requestId: requestId,
            adminId: session.adminId,
          )
        : await service.adminCompleteSupplyRequest(
            requestId: requestId,
            adminId: session.adminId,
          );
    await sendJson(request, 200, {
      'success': true,
      'message': dispatch ? '出庫成功' : '配送完成',
      'data': result,
    });
  } catch (e) {
    await sendJson(request, e is InventoryException ? e.statusCode : 409, {
      'success': false,
      'message': e.toString(),
    });
  }
}

Future<void> handleAssignSupplyRequestVolunteer(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  final session = adminSessions.authenticate(
    request.headers.value(HttpHeaders.authorizationHeader),
  );
  if (session == null) {
    await sendJson(request, 401, {
      'success': false,
      'message': '需要有效的管理員 Bearer Token，請重新登入',
    });
    return;
  }
  final admins = await DatabaseService.instance.select(
    'SELECT id FROM admins WHERE id = ?',
    [session.adminId],
  );
  if (admins.isEmpty) {
    await sendJson(request, 403, {'success': false, 'message': '管理員帳號已不存在'});
    return;
  }
  final requestId = data['requestId'];
  final volunteerId = data['volunteerId'];
  if (requestId is! String ||
      requestId.trim().isEmpty ||
      volunteerId is! String ||
      volunteerId.trim().isEmpty ||
      (data.containsKey('stationId') && data['stationId'] != 'OFFICE001')) {
    await sendJson(request, 400, {
      'success': false,
      'message': 'requestId、volunteerId 必須為非空字串；stationId 僅支援 OFFICE001',
    });
    return;
  }
  try {
    final result = await SupplyRequestService(DatabaseService.instance)
        .assignSupplyRequestVolunteer(
          requestId: requestId,
          volunteerId: volunteerId,
          adminId: session.adminId,
        );
    await sendJson(request, 200, {
      'success': true,
      'message': '義工指派成功',
      'data': result,
    });
  } catch (e) {
    await sendJson(request, 409, {'success': false, 'message': e.toString()});
  }
}

Future<void> handleGetPendingSupplyRequests(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    final stationId = jsonData['stationId'];

    if (stationId == null || stationId.toString().isEmpty) {
      sendJson(request, 400, {
        "success": false,

        "message": "missing stationId",
      });

      return;
    }

    final service = SupplyRequestService(DatabaseService.instance);

    final result = await service.getPendingSupplyRequests(
      stationId: stationId.toString(),
    );

    sendJson(request, 200, {"success": true, "data": result});
  } catch (e) {
    sendJson(request, 500, {"success": false, "message": e.toString()});
  }
}

Future<void> handleGetVolunteerClaims(
  Map<String, dynamic> jsonData,
  HttpRequest request,
) async {
  try {
    final volunteerId = jsonData['volunteerId']?.toString();
    final stationId = jsonData['stationId']?.toString();
    if (volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, 400, {
        'success': false,
        'message': 'volunteerId、stationId 為必填',
      });
      return;
    }
    final service = SupplyRequestService(DatabaseService.instance);
    final result = await service.getVolunteerClaims(
      volunteerId: volunteerId,
      stationId: stationId,
    );
    sendJson(request, 200, {'success': true, 'data': result});
  } catch (e) {
    sendJson(request, 400, {'success': false, 'message': e.toString()});
  }
}

/// 刪除物資

/// 若仍有「待認領/已認領的物資需求」或「已預留的分配」使用這項物資，就拒絕刪除，避免資料對不起來

Future<void> handleDeleteInventory(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    final itemId = jsonData['itemId'];

    if (itemId == null) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,

        'message': 'itemId 為必填',
      });

      return;
    }

    final db = DatabaseService.instance;

    final item = await db.select('SELECT * FROM inventory WHERE id = ?', [
      itemId,
    ]);

    if (item.isEmpty) {
      throw Exception('找不到這項物資');
    }

    final inUseRequests = await db.select(
      "SELECT COUNT(*) AS c FROM supply_requests WHERE itemId = ? AND status IN ('pending', 'claimed')",

      [itemId],
    );

    final inUseAllocations = await db.select(
      "SELECT COUNT(*) AS c FROM allocations WHERE itemId = ? AND status = 'reserved'",

      [itemId],
    );

    final reqCount = inUseRequests.first['c'] as int;

    final allocCount = inUseAllocations.first['c'] as int;

    if (reqCount > 0 || allocCount > 0) {
      throw Exception('此物資仍有 $reqCount 筆物資需求、$allocCount 筆預留分配使用中，無法刪除');
    }

    await db.execute('DELETE FROM inventory WHERE id = ?', [itemId]);

    sendJson(request, HttpStatus.ok, {'success': true, 'message': '刪除成功'});
  } catch (e) {
    sendJson(request, HttpStatus.badRequest, {
      'success': false,

      'message': e.toString().replaceFirst('Exception: ', ''),
    });
  }
}

/// 取消分配：把預留數量還回庫存

Future<void> handleCancelAllocation(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    final allocationId = jsonData['allocationId'];

    if (allocationId == null) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,

        'message': 'allocationId 為必填',
      });

      return;
    }

    final db = DatabaseService.instance;

    await db.transaction(() async {
      final result = await db.select('SELECT * FROM allocations WHERE id = ?', [
        allocationId,
      ]);

      if (result.isEmpty) {
        throw Exception('找不到這筆分配');
      }

      final allocation = result.first;

      if (allocation['status'] != 'reserved') {
        throw Exception('只有「已預留」的分配可以取消');
      }

      await db.execute(
        'UPDATE inventory SET reservedQty = MAX(reservedQty - ?, 0), updatedAt = ? WHERE id = ?',

        [
          allocation['quantity'],
          DateTime.now().toIso8601String(),
          allocation['itemId'],
        ],
      );

      await db.execute(
        "UPDATE allocations SET status = 'cancelled' WHERE id = ?",

        [allocationId],
      );
    });

    sendJson(request, HttpStatus.ok, {'success': true, 'message': '已取消分配'});
  } catch (e) {
    sendJson(request, HttpStatus.badRequest, {
      'success': false,

      'message': e.toString().replaceFirst('Exception: ', ''),
    });
  }
}

Future<void> handleCancelSupplyRequestClaim(
  HttpRequest request,
  Map<String, dynamic> data,
) async {
  try {
    final requestId = data['requestId']?.toString();
    final volunteerId = data['volunteerId']?.toString();
    final stationId = data['stationId']?.toString();

    if (requestId == null ||
        requestId.isEmpty ||
        volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,
        'message': 'requestId、volunteerId 和 stationId 為必填',
      });
      return;
    }

    final service = SupplyRequestService(DatabaseService.instance);

    await service.cancelClaim(
      requestId: requestId,
      volunteerId: volunteerId,
      stationId: stationId,
    );

    sendJson(request, HttpStatus.ok, {
      'success': true,
      'message': '取消配送成功',
      'requestId': requestId,
    });
  } catch (e) {
    sendJson(request, HttpStatus.badRequest, {
      'success': false,
      'message': e.toString(),
    });
  }
}

Future<void> handleReserveSupplyRequest(
  HttpRequest request,

  Map<String, dynamic> data,
) async {
  try {
    final requestId = data['requestId']?.toString();

    if (requestId == null || requestId.isEmpty) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,

        'message': 'requestId 為必填',
      });

      return;
    }

    final service = SupplyRequestService(DatabaseService.instance);

    await service.reserveSupplyRequest(requestId: requestId);

    sendJson(request, HttpStatus.ok, {
      'success': true,

      'message': '物資預留成功',

      'requestId': requestId,
    });
  } catch (e) {
    sendJson(request, HttpStatus.badRequest, {
      'success': false,

      'message': e.toString(),
    });
  }
}

Future<void> handleCompleteSupplyRequest(
  Map<String, dynamic> jsonData,
  HttpRequest request,
) async {
  try {
    final requestId = jsonData['requestId']?.toString();
    final volunteerId = jsonData['volunteerId']?.toString();
    final stationId = jsonData['stationId']?.toString();
    if (requestId == null ||
        requestId.isEmpty ||
        volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, 400, {
        'success': false,
        'message': 'requestId、volunteerId、stationId 為必填',
      });
      return;
    }
    final service = SupplyRequestService(DatabaseService.instance);
    final result = await service.completeSupplyRequest(
      requestId: requestId,
      volunteerId: volunteerId,
      stationId: stationId,
    );
    sendJson(request, 200, {
      'success': true,
      'message': '配送完成',
      'data': result,
    });
  } catch (e) {
    sendJson(request, 400, {'success': false, 'message': e.toString()});
  }
}

Future<void> handleAutoAssignSupplyRequest(
  Map<String, dynamic> jsonData,

  HttpRequest request,
) async {
  try {
    final requestId = jsonData['requestId'];

    if (requestId == null || requestId.toString().isEmpty) {
      sendJson(request, 400, {
        "success": false,

        "message": "missing requestId",
      });

      return;
    }

    final service = SupplyRequestService(DatabaseService.instance);

    final result = await service.autoAssignSupplyRequest(
      requestId: requestId.toString(),
    );

    sendJson(request, 200, {
      "success": true,

      "message": "supply request automatically assigned",

      "data": result,
    });
  } catch (e) {
    sendJson(request, 500, {"success": false, "message": e.toString()});
  }
}

Future<void> handleGetVolunteerHistory(
  Map<String, dynamic> jsonData,
  HttpRequest request,
) async {
  try {
    final volunteerId = jsonData['volunteerId']?.toString();
    final stationId = jsonData['stationId']?.toString();

    if (volunteerId == null ||
        volunteerId.isEmpty ||
        stationId == null ||
        stationId.isEmpty) {
      sendJson(request, HttpStatus.badRequest, {
        'success': false,
        'message': 'volunteerId、stationId 為必填',
      });
      return;
    }

    final service = SupplyRequestService(DatabaseService.instance);

    final history = await service.getVolunteerHistory(
      volunteerId: volunteerId,
      stationId: stationId,
    );

    sendJson(request, HttpStatus.ok, {'success': true, 'data': history});
  } catch (e) {
    sendJson(request, HttpStatus.internalServerError, {
      'success': false,
      'message': e.toString(),
    });
  }
}

Future<void> handleReverseGeocode(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  try {
    final session = adminSessions.authenticate(
      request.headers.value(HttpHeaders.authorizationHeader),
    );
    if (session == null) {
      throw const ReverseGeocodingException(
        401,
        'ADMIN_SESSION_REQUIRED',
        '請重新登入管理員帳號',
      );
    }
    if ((await DatabaseService.instance.select(
      'SELECT id FROM admins WHERE id=?',
      [session.adminId],
    )).isEmpty) {
      throw const ReverseGeocodingException(403, 'ADMIN_DISABLED', '管理員已無有效權限');
    }
    final service = reverseGeocodingService;
    if (service == null) {
      throw const ReverseGeocodingException(
        503,
        'GEOCODING_DEMO_DISABLED',
        '尚未啟用測試座標限定的 DEMO 地址服務',
      );
    }
    final result = await service.reverse(data['latitude'], data['longitude']);
    await sendJson(request, 200, {'success': true, 'data': result});
  } on ReverseGeocodingException catch (e) {
    if (e.retryAfterSeconds != null)
      request.response.headers.set('Retry-After', '${e.retryAfterSeconds}');
    await sendJson(request, e.statusCode, {
      'success': false,
      'status': 'unavailable',
      'code': e.code,
      'message': e.message,
      if (e.retryAfterSeconds != null) 'retryAfterSeconds': e.retryAfterSeconds,
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'status': 'unavailable',
      'code': 'GEOCODING_UNAVAILABLE',
      'message': '地址無法取得',
    });
  }
}

Future<Object> authenticateFirebaseUsersAdmin(HttpRequest request) async {
  if (configuredAdminAuthMode == 'firebase') {
    final auth = firebaseAdminAuth;
    if (auth == null)
      throw const FirebaseAdminException(503, 'FIREBASE_ADMIN_DISABLED');
    return auth.authenticate(
      request.headers.value(HttpHeaders.authorizationHeader),
    );
  }
  final session = adminSessions.authenticate(
    request.headers.value(HttpHeaders.authorizationHeader),
  );
  if (session == null) {
    throw const FirebaseUsersException(
      401,
      'ADMIN_SESSION_REQUIRED',
      'A valid administrator session is required',
    );
  }
  final rows = await DatabaseService.instance.select(
    'SELECT id FROM admins WHERE id=?',
    [session.adminId],
  );
  if (rows.isEmpty) {
    throw const FirebaseUsersException(
      403,
      'ADMIN_DISABLED',
      'Administrator account is no longer available',
    );
  }
  return session.adminId;
}

Future<void> handleFirebaseUsers(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  try {
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    final adminId = await authenticateFirebaseUsersAdmin(request);
    final service = firebaseUsersService;
    if (service == null) {
      throw const FirebaseUsersException(
        503,
        'FIREBASE_USERS_DISABLED',
        'Firebase user queries are disabled or not configured',
      );
    }
    final result = data['type'] == 'getFirebaseUsers'
        ? await service.list(adminId, data)
        : data['type'] == 'searchFirebaseUsers'
        ? await service.search(adminId, data)
        : await service.get(adminId, data);
    // Session expiry or account deletion during a slow read must not release PII.
    final checked = await authenticateFirebaseUsersAdmin(request);
    service.policy.authorize(checked);
    if (checked is FirebaseAdminPrincipal &&
        !checked.permissions.contains('users.contact.read')) {
      result.remove('email');
      result.remove('phone');
    }
    await sendJson(request, 200, {
      'success': true,
      'source': 'firestore',
      'data': result,
    });
  } on FirebaseAdminException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'code': error.code,
    });
  } on FirebaseUsersException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': error.message,
    });
  } on FirebaseConnectionException catch (error) {
    await sendJson(request, error.code == 'NETWORK_TIMEOUT' ? 504 : 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIRESTORE_${error.code}',
      'message': 'Firestore user query could not be completed',
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIREBASE_USERS_UNAVAILABLE',
      'message': 'User query unavailable',
    });
  }
}

/// Firebase-mode compatibility adapters. Never forward UIDs to SQLite handlers.
Future<void> handleFirebaseBusiness(
  Map<String, dynamic> input,
  HttpRequest request,
) async {
  request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
  try {
    final auth = firebaseAdminAuth;
    if (auth == null)
      throw const FirebaseAdminException(503, 'FIREBASE_ADMIN_DISABLED');
    if (input['type'] == 'login') {
      await sendJson(request, 200, await auth.login(input));
      return;
    }
    final bearer = request.headers.value(HttpHeaders.authorizationHeader);
    if (input['type'] == 'getFirestoreDashboard') {
      final sos = sosEventService;
      if (sos == null) throw const SosException(503, 'SOS_DISABLED');
      final result = await firestoreDashboardPage(
        auth,
        sos,
        bearer,
        input,
        overview: CommunityOverview(
          auth.roles,
          'projects/${auth.project}/databases/${auth.database}',
        ),
      );
      await sendJson(request, 200, {
        'success': true,
        'source': 'firestore',
        'data': result,
      });
      return;
    }
    final principal = await auth.authenticate(bearer);
    final users = firebaseUsersService;
    Map<String, Object?> result;
    Object? data;
    String permission;
    if (const [
      'getHealthReportsByAdmin',
      'getAllReports',
      'getReports',
      'searchReports',
    ].contains(input['type'])) {
      permission = 'health.read';
      if (firebaseReportsReader == null)
        throw const FirebaseAdminException(503, 'FIREBASE_REPORTS_DISABLED');
      final query = {...input}..remove('receiverAdminId');
      result = await firebaseReportsReader!.list(
        principal,
        query,
        sosOnly: false,
      );
      data = result['reports'];
    } else {
      permission = 'users.read';
      if (users == null)
        throw const FirebaseAdminException(503, 'FIREBASE_USERS_DISABLED');
      if (input['type'] == 'getUser') {
        if (input.keys.any((k) => !{'type', 'id'}.contains(k)))
          throw const FirebaseAdminException(400, 'INVALID_ARGUMENT');
        result = await users.get(principal, {
          'type': 'getFirebaseUserById',
          'uid': input['id'],
        });
        data = {...result, 'id': result['uid']};
      } else {
        result = input['type'] == 'searchUsers'
            ? await users.search(principal, input)
            : await users.list(principal, input);
        data = [
          for (final raw in result['users'] as List)
            {...raw as Map, 'id': raw['uid']},
        ];
      }
    }
    final checked = await auth.authenticate(bearer, permission: permission);
    if (data is Map && !checked.permissions.contains('users.contact.read')) {
      data.remove('email');
      data.remove('phone');
    }
    await sendJson(request, 200, {
      'success': true,
      'source': 'firestore',
      'data': data,
      'nextPageToken': result['nextPageToken'],
      for (final field in [
        'searchScope',
        'searchMode',
        'searchField',
        'caseSensitive',
        'readTime',
        'filterScope',
      ])
        if (result.containsKey(field)) field: result[field],
    });
  } on FirebaseAdminException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
    });
  } on FirebaseUsersException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
    });
  } on FirebaseReportsException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
    });
  } on SosException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
    });
  } on FirebaseConnectionException catch (error) {
    await sendJson(request, error.code == 'NETWORK_TIMEOUT' ? 504 : 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIRESTORE_${error.code}',
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIREBASE_UNAVAILABLE',
    });
  }
}

Future<void> handleFirebaseReports(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  try {
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    // Reuse the existing Session/account existence check without changing it.
    final adminId = await authenticateFirebaseUsersAdmin(request);
    final reader = firebaseReportsReader;
    if (reader == null) {
      throw const FirebaseReportsException(
        503,
        'FIREBASE_REPORTS_DISABLED',
        'Firebase report queries are disabled or not configured',
      );
    }
    final result = data['type'] == 'getFirebaseHealthReportById'
        ? await reader.get(adminId, data)
        : await reader.list(
            adminId,
            data,
            sosOnly: data['type'] == 'getFirebaseSosReports',
          );
    reader.authorize(await authenticateFirebaseUsersAdmin(request));
    await sendJson(request, 200, {
      'success': true,
      'source': 'firestore',
      'collection': 'health_reports',
      'data': result,
    });
  } on FirebaseAdminException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'code': error.code,
    });
  } on FirebaseUsersException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': error.message,
    });
  } on FirebaseReportsException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': error.message,
    });
  } on FirebaseConnectionException catch (error) {
    await sendJson(request, error.code == 'NETWORK_TIMEOUT' ? 504 : 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIRESTORE_${error.code}',
      'message': 'Firestore report query could not be completed',
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'source': 'firestore',
      'code': 'FIREBASE_REPORTS_UNAVAILABLE',
      'message': 'Report query unavailable',
    });
  }
}

Future<void> handleSosEventTransition(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
  final reading = const [
    'getSosEvents',
    'getSosEventById',
    'getSosEventActions',
  ].contains(data['type']);
  try {
    await authenticateFirebaseUsersAdmin(request);
    final service = sosEventService;
    if (service == null) throw const SosException(503, 'SOS_DISABLED');
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final result = reading
        ? await service.read(authorization, data)
        : await service.transition(authorization, data);
    await sendJson(request, 200, {
      'success': true,
      'source': 'firestore',
      'data': result,
    });
  } on FirebaseUsersException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': error.message,
    });
  } on FirebaseAdminException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'code': error.code,
    });
  } on SosException catch (error) {
    await sendJson(request, error.statusCode, {
      'success': false,
      'source': 'firestore',
      'code': error.code,
      'message': reading
          ? 'SOS query failed; check the error code. No substitute data was returned'
          : 'SOS operation was not confirmed; check the code and retry with the same clientRequestId when appropriate',
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'source': 'firestore',
      'code': 'SOS_UNAVAILABLE',
      'message': 'SOS operation unavailable',
    });
  }
}

Future<void> handleWeatherData(
  Map<String, dynamic> data,
  HttpRequest request,
) async {
  try {
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    Future<void> authenticate() async {
      if (configuredAdminAuthMode == 'firebase') {
        final auth = firebaseAdminAuth;
        if (auth == null)
          throw const FirebaseAdminException(503, 'FIREBASE_AUTH_DISABLED');
        await auth.authenticate(header, permission: 'dashboard.read');
      } else {
        final session = adminSessions.authenticate(header);
        if (session == null)
          throw const WeatherException(401, 'ADMIN_SESSION_REQUIRED');
        if ((await DatabaseService.instance.select(
          'SELECT id FROM admins WHERE id=?',
          [session.adminId],
        )).isEmpty)
          throw const WeatherException(403, 'ADMIN_DISABLED');
      }
    }

    await authenticate();
    if (data.keys.any((k) => !{'type', 'dataset'}.contains(k)) ||
        data['dataset'] is! String)
      throw const WeatherException(400, 'WEATHER_ARGUMENT_INVALID');
    final service = weatherProxy;
    if (service == null)
      throw const WeatherException(503, 'WEATHER_NOT_CONFIGURED');
    final result = await service.get(data['dataset']);
    await authenticate();
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    await sendJson(request, 200, {'success': true, 'data': result});
  } on FirebaseAdminException catch (e) {
    await sendJson(request, e.statusCode, {'success': false, 'code': e.code});
  } on WeatherException catch (e) {
    await sendJson(request, e.status, {
      'success': false,
      'code': e.code,
      'message': e.code == 'WEATHER_NOT_CONFIGURED' ? '氣象服務尚未設定' : '氣象資料暫時無法取得',
    });
  } catch (_) {
    await sendJson(request, 503, {
      'success': false,
      'code': 'WEATHER_UNAVAILABLE',
    });
  }
}
