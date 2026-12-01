import '../firebase/local_demo_scope.dart';
import 'package:http/http.dart' as http;
import '../firebase/firebase_admin_auth.dart';
import '../firebase/firebase_admin_bootstrap.dart';
import '../firebase/firebase_config.dart';
import 'firestore_supply_store.dart';
import 'supply_service.dart';
import 'supply_store.dart';

Future<FirestoreSupplyService?> createFirestoreSupplyService(
  Map<String, String> env,
  FirebaseAdminAuth? auth, {
  Future<http.Client> Function()? readerFactory,
  Future<http.Client> Function()? emulatorWriterFactory,
}) async {
  bool flag(String name) {
    final value = env[name] ?? 'false';
    if (!{'true', 'false'}.contains(value)) {
      throw const SupplyException(503, 'SUPPLY_CONFIGURATION');
    }
    return value == 'true';
  }

  final enabled = flag('SUPPLY_ENABLED'),
      reads = flag('SUPPLY_READS_ENABLED'),
      writes = flag('SUPPLY_WRITES_ENABLED');
  if (!enabled) {
    if (reads || writes) {
      throw const SupplyException(503, 'SUPPLY_CONFIGURATION');
    }
    return null;
  }
  final config = FirebaseConfig.fromEnvironment(env);
  if (auth == null ||
      adminAuthMode(env) != 'firebase' ||
      !config.enabled ||
      !config.readOnly ||
      config.notificationsEnabled ||
      (!reads && !writes) ||
      env['SUPPLY_SCOPE'] != 'project' ||
      auth.project != config.projectId ||
      auth.database != config.databaseId) {
    throw const SupplyException(503, 'SUPPLY_CONFIGURATION');
  }
  final local = env['FIREBASE_ADMIN_ENV'] == 'emulator';
  // Phase 6 explicitly does NOT approve any real cloud stock write.
  if (writes && !local) {
    throw const SupplyException(503, 'SUPPLY_LIVE_WRITES_NOT_APPROVED');
  }
  if (local &&
      (!config.projectId!.startsWith('demo-') ||
          !approvedEmulatorDatabase(
            env,
            config.projectId!,
            config.databaseId,
          ) ||
          env['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099' ||
          env['FIREBASE_AUTH_EMULATOR_HOST'] != '127.0.0.1:9098')) {
    throw const SupplyException(503, 'SUPPLY_EMULATOR_CONFIGURATION');
  }
  http.Client? reader, writer;
  try {
    reader = await (readerFactory ?? () => createFirebaseBusinessReader(env))();
    if (writes) {
      writer =
          await (emulatorWriterFactory ??
              () => createFirebaseBusinessReader(env))();
    }
    return FirestoreSupplyService(
      FirestoreSupplyStore(
        project: config.projectId!,
        databaseId: config.databaseId,
        reader: reader,
        writer: writer,
        emulator: local ? Uri.parse('http://127.0.0.1:9099') : null,
      ),
      auth,
      readsEnabled: reads,
      writesEnabled: writes,
      meshReadsEnabled: env['MESH_REPORTS_ENABLED'] == 'true',
      localMeshHandlingEnabled: local && flag('LOCAL_MESH_HANDLING_ENABLED'),
      requestIssueTracking: flag('SUPPLY_REQUEST_ISSUES_ENABLED'),
    );
  } catch (_) {
    reader?.close();
    if (!identical(reader, writer)) writer?.close();
    rethrow;
  }
}
