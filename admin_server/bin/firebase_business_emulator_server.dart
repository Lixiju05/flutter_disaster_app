import 'package:admin_server/services/notifications/notification_bootstrap.dart';
import 'package:admin_server/services/notifications/notification_store.dart';
import 'package:admin_server/services/firebase/local_demo_scope.dart';
import 'dart:io';
import 'package:admin_server/services/weather_proxy.dart';
import 'admin_server.dart' as backend;
import 'package:admin_server/services/supply_firestore/supply_service.dart';

/// Opt-in LOCAL ONLY. Never initializes SQLite, ADC or live Auth. Notifications require a separate local opt-in.
Future<void> main() async {
  final env = Platform.environment;
  if (env['FIREBASE_BUSINESS_EMULATOR_SERVER'] != 'true' ||
      env['ADMIN_AUTH_MODE'] != 'firebase' ||
      env['FIREBASE_ADMIN_ENABLED'] != 'true' ||
      env['FIREBASE_ADMIN_ENV'] != 'emulator' ||
      env['FIREBASE_PROJECT_ID'] != 'demo-hucares-sos' ||
      env['FIREBASE_ADMIN_PROJECT_ID'] != 'demo-hucares-sos' ||
      env['FIREBASE_ENABLED'] != 'true' ||
      env['FIREBASE_READ_ONLY'] != 'true' ||
      !approvedEmulatorDatabase(
        env,
        'demo-hucares-sos',
        env['FIREBASE_DATABASE_ID'] ?? '',
      ) ||
      env['NOTIFICATIONS_ENABLED'] != 'false' ||
      env['FIRESTORE_WRITER_ENABLED'] != 'false' ||
      env['FIREBASE_AUTH_EMULATOR_HOST'] != '127.0.0.1:9098' ||
      env['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099') {
    stderr.writeln(
      'EMULATOR_CONFIGURATION_REQUIRED: only local demo-hucares-sos is allowed',
    );
    exitCode = 64;
    return;
  }
  final port = int.tryParse(env['LOCAL_EMULATOR_HTTP_PORT'] ?? '8086');
  if (!{8086, 8089}.contains(port)) {
    stderr.writeln('EMULATOR_PORT_REJECTED');
    exitCode = 64;
    return;
  }
  HttpServer? server;
  try {
    await backend.initializeFirebaseBusinessServices(env);
    backend.weatherProxy = WeatherProxy.fromEnvironment(env);
    backend.notificationService = await createLocalNotificationService(env);
    backend.localDemoArea =
        env['LOCAL_DEMO_DATASET'] == 'puli' &&
            env['FIREBASE_DATABASE_ID'] == 'puli-demo'
        ? '南投縣埔里鎮'
        : null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port!);
    final signal = ProcessSignal.sigint.watch().listen((_) {
      server?.close(force: true);
    });
    try {
      stdout.writeln(
        'READY emulator-only http://127.0.0.1:$port sqlite=not_initialized',
      );
      await backend.serveRequests(
        server,
        allowedTypes: {
          ...supplyApiTypes,
          'getHealthReportHandling',
          'getHealthReportActions',
          'startHealthReportProcessing',
          'completeHealthReportProcessing',
          'getRescueUsers',
          'getServiceStatus',
          'getWeatherData',
          'getNotificationRecipients',
          'sendNotification',
          'getSentNotifications',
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
        },
      );
    } finally {
      await signal.cancel();
    }
  } catch (_) {
    stderr.writeln(
      'EMULATOR_STARTUP_FAILED: no live fallback or SQLite initialization',
    );
    exitCode = 1;
  } finally {
    await server?.close(force: true);
    await backend.weatherRequests.close();
    backend.weatherProxy?.close();
    await backend.notificationRequests.close();
    final notices = backend.notificationService?.store;
    if (notices is FirestoreNotificationStore) notices.client.close();
    await backend.firebaseUsersRequests.close();
    await backend.firebaseReportsRequests.close();
    await backend.sosRequests.close();
    await backend.firestoreSupplyRequests.close();
    backend.firestoreSupplyService?.close();
    backend.firebaseAdminAuth?.close();
    backend.firebaseUsersService?.close();
    backend.firebaseReportsReader?.close();
    backend.sosEventService?.close();
  }
}
