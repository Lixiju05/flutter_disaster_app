import 'local_demo_scope.dart';
import 'package:http/http.dart' as http;
import 'firebase_admin_auth.dart';
import 'firebase_config.dart';
import 'firestore_client_factory.dart';
import 'firestore_readonly_reader.dart';

String adminAuthMode(Map<String, String> env) {
  final mode = env['ADMIN_AUTH_MODE'] ?? 'sqlite';
  if (!{'sqlite', 'firebase'}.contains(mode) ||
      !{'false', 'true'}.contains(env['FIREBASE_ADMIN_ENABLED'] ?? 'false') ||
      (mode == 'firebase') != (env['FIREBASE_ADMIN_ENABLED'] == 'true')) {
    throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
  }
  return mode;
}

/// Defaults to no clients or credential discovery. No global ADC mutation.
Future<FirebaseAdminAuth?> createFirebaseAdminAuth(
  Map<String, String> env, {
  Future<http.Client> Function()? readerFactory,
  http.Client? authClient,
}) async {
  if (adminAuthMode(env) == 'sqlite') return null;
  final config = FirebaseConfig.fromEnvironment(env);
  final kind = env['FIREBASE_ADMIN_ENV'];
  final project = env['FIREBASE_ADMIN_PROJECT_ID'];
  if (!config.enabled ||
      !config.readOnly ||
      config.notificationsEnabled ||
      project != config.projectId ||
      !{'live', 'emulator'}.contains(kind) ||
      (env['FIREBASE_AUTH_API_KEY'] ?? '').isEmpty ||
      (kind == 'live' &&
          (env.containsKey('FIREBASE_AUTH_EMULATOR_HOST') ||
              env.containsKey('FIRESTORE_EMULATOR_HOST'))) ||
      (kind == 'emulator' &&
          (!project!.startsWith('demo-') ||
              !approvedEmulatorDatabase(
                env,
                project,
                config.databaseId,
              ) ||
              env['FIREBASE_AUTH_EMULATOR_HOST'] != '127.0.0.1:9098' ||
              env['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099'))) {
    throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
  }
  final emulator = kind == 'emulator';
  final client =
      await (readerFactory ??
          (emulator
              ? () async => http.Client()
              : FirestoreClientFactory(
                  environment: env,
                  projectId: project!,
                  databaseId: config.databaseId,
                ).createReader))();
  try {
    return FirebaseAdminAuth(
      project: project!,
      database: config.databaseId,
      apiKey: env['FIREBASE_AUTH_API_KEY']!,
      client: authClient ?? http.Client(),
      roles: FirestoreReadonlyReader(
        client,
        emulator: emulator ? Uri.parse('http://127.0.0.1:9099') : null,
      ),
      emulator: emulator ? Uri.parse('http://127.0.0.1:9098') : null,
    );
  } catch (_) {
    client.close();
    rethrow;
  }
}

/// Separate clients per owner; no writer credentials or ADC in Emulator mode.
Future<http.Client> createFirebaseBusinessReader(
  Map<String, String> env,
) async {
  if (adminAuthMode(env) != 'firebase') {
    throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
  }
  final config = FirebaseConfig.fromEnvironment(env);
  final project = env['FIREBASE_ADMIN_PROJECT_ID'];
  final kind = env['FIREBASE_ADMIN_ENV'];
  if (!config.enabled ||
      !config.readOnly ||
      config.notificationsEnabled ||
      project == null ||
      project != config.projectId ||
      !{'live', 'emulator'}.contains(kind) ||
      (kind == 'live' &&
          (env.containsKey('FIREBASE_AUTH_EMULATOR_HOST') ||
              env.containsKey('FIRESTORE_EMULATOR_HOST')))) {
    throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
  }
  if (env['FIREBASE_ADMIN_ENV'] == 'emulator') {
    if (!project.startsWith('demo-') ||
        !approvedEmulatorDatabase(env, project, config.databaseId) ||
        env['FIREBASE_AUTH_EMULATOR_HOST'] != '127.0.0.1:9098' ||
        env['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099') {
      throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
    }
    return _EmulatorTransport(project, config.databaseId);
  }
  return FirestoreClientFactory(
    environment: env,
    projectId: project,
    databaseId: env['FIREBASE_DATABASE_ID'] ?? '(default)',
  ).createReader();
}

class _EmulatorTransport extends http.BaseClient {
  final String project, database;
  final http.Client inner = http.Client();
  _EmulatorTransport(this.project, this.database);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final uri = request.url;
    final prefix = '/v1/projects/$project/databases/$database';
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        uri.port != 9099 ||
        !(uri.path == prefix || uri.path.startsWith('$prefix/')) ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.pathSegments.any(
          (s) => s == '.' || s == '..' || s.contains('/') || s.contains(r'\'),
        ) ||
        request.headers.keys.any((k) => k.toLowerCase() == 'authorization')) {
      throw const FirebaseAdminException(503, 'EMULATOR_SCOPE_REJECTED');
    }
    request.followRedirects = false;
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}
