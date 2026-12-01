import 'dart:io';
import '../../bin/admin_server.dart' as backend;
import 'package:admin_server/services/supply_firestore/supply_service.dart';

/// Test-owned ephemeral loopback server. Uses only synthetic (default) Emulator
/// fixtures, never the running puli-demo 8086 backend or any SQLite/ADC.
Future<void> main() async {
  final env = <String, String>{
    'ADMIN_AUTH_MODE': 'firebase',
    'FIREBASE_ADMIN_ENABLED': 'true',
    'FIREBASE_ADMIN_ENV': 'emulator',
    'FIREBASE_ENABLED': 'true',
    'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
    'FIREBASE_ADMIN_PROJECT_ID': 'demo-hucares-sos',
    'FIREBASE_DATABASE_ID': '(default)',
    'FIREBASE_READ_ONLY': 'true',
    'NOTIFICATIONS_ENABLED': 'false',
    'FIRESTORE_WRITER_ENABLED': 'false',
    'FIREBASE_AUTH_API_KEY': 'synthetic-local-only',
    'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:9098',
    'FIRESTORE_EMULATOR_HOST': '127.0.0.1:9099',
    'FIREBASE_USERS_ENABLED': 'true',
    'FIREBASE_USERS_SCOPE': 'project',
    'FIREBASE_REPORTS_ENABLED': 'true',
    'FIREBASE_REPORTS_SCOPE': 'project',
    'SOS_ENABLED': 'true',
    'SOS_READS_ENABLED': 'true',
    'SOS_WRITES_ENABLED': 'true',
    'SOS_FIREBASE_PROJECT_ID': 'demo-hucares-sos',
    'SOS_FIREBASE_DATABASE_ID': '(default)',
    'SOS_SCOPE': 'project',
    'SUPPLY_ENABLED': 'true',
    'SUPPLY_READS_ENABLED': 'true',
    'SUPPLY_WRITES_ENABLED': 'true',
    'SUPPLY_SCOPE': 'project',
    'SUPPLY_REQUEST_ISSUES_ENABLED': 'true',
  };
  await backend.initializeFirebaseBusinessServices(env);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  stdout.writeln('TEST_READY_PORT=${server.port}');
  await backend.serveRequests(
    server,
    allowedTypes: {
      ...supplyApiTypes,
      'login',
      'getFirebaseUsers',
      'searchFirebaseUsers',
      'getFirebaseUserById',
      'getSosEvents',
      'getSosEventById',
      'getSosEventActions',
      'startSosEventProcessing',
      'completeSosEventProcessing',
      'getFirestoreDashboard',
      'allocate',
    },
  );
}
