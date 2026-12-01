import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'firebase_admin_auth.dart';
import 'staging_acceptance.dart';
import 'staging_ui_acceptance.dart';

/// Separate loopback-only composition; no production or Emulator fallback.
class StagingUiConfig {
  final Map<String, String> environment;
  final bool writes;
  StagingUiConfig(Map<String, String> env)
    : environment = Map.unmodifiable(env),
      writes = env['STAGING_UI_ALLOW_WRITES'] == 'true' {
    if (env['STAGING_UI_ENABLED'] != 'true' ||
        env['STAGING_APPROVED_PROJECT'] != StagingConfig.project ||
        env['STAGING_DATABASE_ID'] != StagingConfig.database ||
        (env['STAGING_AUTH_API_KEY'] ?? '').isEmpty ||
        !{
          'true',
          'false',
        }.contains(env['STAGING_UI_ALLOW_WRITES'] ?? 'false') ||
        (env['FIREBASE_READ_ONLY'] ?? 'true') != 'true' ||
        [
          'NOTIFICATIONS_ENABLED',
          'SOS_WRITES_ENABLED',
          'SUPPLY_WRITES_ENABLED',
          'FIRESTORE_WRITER_ENABLED',
        ].any((k) => (env[k] ?? 'false') != 'false') ||
        env.containsKey('FIREBASE_AUTH_EMULATOR_HOST') ||
        env.containsKey('FIRESTORE_EMULATOR_HOST') ||
        [
          'FIREBASE_PROJECT_ID',
          'FIRESTORE_PROJECT_ID',
          'FIREBASE_ADMIN_PROJECT_ID',
          'SOS_FIREBASE_PROJECT_ID',
        ].any((k) => env.containsKey(k) && env[k] != StagingConfig.project) ||
        [
          'FIREBASE_DATABASE_ID',
          'FIRESTORE_DATABASE_ID',
          'SOS_FIREBASE_DATABASE_ID',
        ].any((k) => env.containsKey(k) && env[k] != StagingConfig.database) ||
        (writes && (env['STAGING_UI_WRITE_MANIFEST'] ?? '').isEmpty)) {
      throw const StagingFailure('STAGING_UI_CONFIGURATION_REJECTED');
    }
  }
  Map<String, dynamic>? loadAcceptanceManifest() {
    if (!writes || environment['STAGING_UI_ACCEPTANCE_RUN'] == null)
      return null;
    return StagingUiAcceptance.read(
      File(environment['STAGING_UI_WRITE_MANIFEST']!),
      environment['STAGING_UI_ACCEPTANCE_RUN']!,
    );
  }

  StagingManifest? loadWriteManifest() {
    if (!writes || environment['STAGING_UI_ACCEPTANCE_RUN'] != null)
      return null;
    try {
      final file = File(environment['STAGING_UI_WRITE_MANIFEST']!);
      if (!file.isAbsolute || file.lengthSync() > 65536)
        throw const FormatException();
      final m = StagingManifest.fromJson(
        jsonDecode(file.readAsStringSync()) as Map,
      );
      if (m.state == 'cleaned') throw const FormatException();
      return m;
    } catch (_) {
      throw const StagingFailure('STAGING_UI_MANIFEST_REJECTED');
    }
  }
}

/// Auth proxy retains refresh material only in request/response memory. All new
/// ID tokens must pass the existing signature/account/admin-role checks.
class StagingAuthGateway {
  final FirebaseAdminAuth auth;
  final http.Client client;
  StagingAuthGateway(this.auth, this.client) {
    if (auth.project != StagingConfig.project ||
        auth.database != StagingConfig.database ||
        auth.emulator != null ||
        auth.roleCollection != 'admin_roles') {
      throw const StagingFailure('STAGING_AUTH_SCOPE_REJECTED');
    }
  }
  Future<Map<String, dynamic>> execute(Map<String, dynamic> input) async {
    if (input.keys.any((k) => !{'type', 'operation', 'data'}.contains(k)) ||
        input['data'] is! Map) {
      throw const FirebaseAdminException(400, 'STAGING_AUTH_ARGUMENT');
    }
    final data = Map<String, dynamic>.from(input['data'] as Map);
    final refresh = input['operation'] == 'refresh';
    if ((refresh &&
            (data.keys.toSet().difference({
                  'grant_type',
                  'refresh_token',
                }).isNotEmpty ||
                data['grant_type'] != 'refresh_token' ||
                data['refresh_token'] is! String)) ||
        (!refresh &&
            (input['operation'] != 'signInWithPassword' ||
                data.keys.toSet().difference({
                  'email',
                  'password',
                  'returnSecureToken',
                }).isNotEmpty ||
                data['email'] is! String ||
                data['password'] is! String ||
                data['returnSecureToken'] != true))) {
      throw const FirebaseAdminException(400, 'STAGING_AUTH_ARGUMENT');
    }
    final uri = Uri.https(
      refresh ? 'securetoken.googleapis.com' : 'identitytoolkit.googleapis.com',
      refresh ? '/v1/token' : '/v1/accounts:signInWithPassword',
      {'key': auth.apiKey},
    );
    final request = http.Request('POST', uri)..followRedirects = false;
    if (refresh) {
      request.bodyFields = data.cast<String, String>();
    } else {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(data);
    }
    final r = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode == 429 || r.statusCode >= 500) {
      throw const FirebaseAdminException(
        503,
        'STAGING_AUTH_TEMPORARILY_UNAVAILABLE',
      );
    }
    if (r.statusCode != 200) {
      throw const FirebaseAdminException(401, 'STAGING_AUTH_REJECTED');
    }
    final response = jsonDecode(r.body) as Map<String, dynamic>;
    final token = response[refresh ? 'id_token' : 'idToken'];
    if (token is! String)
      throw const FirebaseAdminException(503, 'STAGING_AUTH_RESPONSE_INVALID');
    final principal = await auth.authenticate('Bearer $token');
    if (response[refresh ? 'user_id' : 'localId'] != principal.uid) {
      throw const FirebaseAdminException(401, 'STAGING_AUTH_IDENTITY_MISMATCH');
    }
    final refreshToken = response[refresh ? 'refresh_token' : 'refreshToken'];
    if (refreshToken is! String)
      throw const FirebaseAdminException(503, 'STAGING_AUTH_RESPONSE_INVALID');
    return refresh
        ? {
            'id_token': token,
            'refresh_token': refreshToken,
            'user_id': principal.uid,
            'expires_in': response['expires_in'],
          }
        : {
            'idToken': token,
            'refreshToken': refreshToken,
            'localId': principal.uid,
            'expiresIn': response['expiresIn'],
          };
  }
}

/// Bounded staging intake, consumed before an error reply (no cancellation in fold).
Future<Map<String, dynamic>> readStagingInput(
  Stream<List<int>> input, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final bytes = <int>[];
  var oversized = false;
  await for (final chunk in input.timeout(timeout)) {
    if (bytes.length + chunk.length > 65536) {
      oversized = true;
    } else if (!oversized) {
      bytes.addAll(chunk);
    }
  }
  if (oversized) throw const FormatException();
  final value = jsonDecode(utf8.decode(bytes));
  if (value is! Map<String, dynamic> || value['type'] is! String)
    throw const FormatException();
  return value;
}
