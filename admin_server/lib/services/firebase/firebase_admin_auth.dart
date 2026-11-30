import '../../deployment/production_write_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';
import '../../core/models/firebase_user.dart';
import 'firestore_readonly_reader.dart';

class FirebaseAdminException implements Exception {
  final int statusCode;
  final String code;
  const FirebaseAdminException(this.statusCode, this.code);
  @override
  String toString() => code;
}

class FirebaseAdminPrincipal {
  final bool fullBusinessAccess;
  final String uid;
  final Set<String> permissions;
  const FirebaseAdminPrincipal._(
    this.uid,
    this.permissions, [
    this.fullBusinessAccess = false,
  ]);
  void require(String permission) {
    if (!permissions.contains(permission)) {
      throw const FirebaseAdminException(403, 'ADMIN_PERMISSION_DENIED');
    }
  }
}

/// No SQLite fallback, no local password database, no role inference from users.
class FirebaseAdminAuth {
  static const permissions = {
    'users.read',
    'users.contact.read',
    'health.read',
    'health.write',
    'sos.read',
    'sos.write',
    'dashboard.read',
    'supply.read',
    'supply.requests.write',
    'inventory.write',
    'notifications.read',
    'notifications.send',
    'notifications.broadcast',
  };
  final ProductionWritePolicy? productionWritePolicy;
  final bool singleCenterAdmins;
  final bool readOnly;
  final String roleCollection;
  final String project, database, apiKey;
  final Uri? emulator;
  final http.Client client;
  final FirestoreReadonlyReader roles;
  final DateTime Function() clock;
  final Duration timeout;
  Map<String, dynamic> _keys = {};
  DateTime _keysUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _loadingKeys;
  int _keysMaxAge = 0;

  FirebaseAdminAuth({
    this.productionWritePolicy,
    this.singleCenterAdmins = true,
    this.readOnly = false,
    this.roleCollection = 'admin_roles',
    required this.project,
    required this.database,
    required this.apiKey,
    required this.client,
    required this.roles,
    this.emulator,
    DateTime Function()? clock,
    this.timeout = const Duration(seconds: 10),
  }) : clock = clock ?? DateTime.now {
    if ((!{'admin_roles', 'admins'}.contains(roleCollection)) ||
        (roleCollection == 'admins' &&
            !readOnly &&
            productionWritePolicy == null) ||
        (productionWritePolicy != null &&
            (project != ProductionWritePolicy.project ||
                database != '(default)' ||
                roleCollection != 'admins' ||
                readOnly ||
                emulator != null)) ||
        !RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(project) ||
        (database != '(default)' &&
            !RegExp(r'^[a-z][a-z0-9-]{2,61}[a-z0-9]$').hasMatch(database)) ||
        apiKey.isEmpty ||
        (emulator != null &&
            (!project.startsWith('demo-') ||
                emulator.toString() != 'http://127.0.0.1:9098'))) {
      throw const FirebaseAdminException(503, 'ADMIN_AUTH_CONFIGURATION');
    }
    productionWritePolicy?.active();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Uri uri, [
    Map<String, Object?>? body,
  ]) async {
    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        method,
        uri,
        abortTrigger: abort.future,
      )..followRedirects = false;
      request.headers['Content-Type'] = 'application/json';
      if (body != null) request.body = jsonEncode(body);
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      if (response.statusCode != 200) {
        throw FirebaseAdminException(
          response.statusCode >= 500 || response.statusCode == 429 ? 503 : 401,
          'FIREBASE_AUTH_REJECTED',
        );
      }
      if (method == 'GET' && uri.host == 'www.googleapis.com') {
        final age = RegExp(
          r'(?:^|,)\s*max-age=(\d+)',
        ).firstMatch(response.headers['cache-control'] ?? '');
        _keysMaxAge = age == null ? 0 : int.parse(age[1]!).clamp(0, 300);
      }
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data.containsKey('error')) {
        throw const FirebaseAdminException(
          503,
          'FIREBASE_AUTH_RESPONSE_INVALID',
        );
      }
      return data;
    } on FirebaseAdminException {
      rethrow;
    } on TimeoutException {
      throw const FirebaseAdminException(504, 'FIREBASE_AUTH_TIMEOUT');
    } catch (_) {
      throw const FirebaseAdminException(503, 'FIREBASE_AUTH_UNAVAILABLE');
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  Uri _authUri(String method) {
    final query = {
      'key': apiKey,
      'fields': method == 'lookup'
          ? 'users(localId,disabled,validSince)'
          : 'idToken',
    };
    return emulator == null
        ? Uri.https(
            'identitytoolkit.googleapis.com',
            '/v1/accounts:$method',
            query,
          )
        : emulator!.replace(
            path: '/identitytoolkit.googleapis.com/v1/accounts:$method',
            queryParameters: query,
          );
  }

  Future<void> _loadKeys() async {
    final data = await _request(
      'GET',
      Uri.parse(
        'https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com',
      ),
    );
    final list = data['keys'];
    if (list is! List || list.isEmpty || list.length > 20) {
      throw const FirebaseAdminException(503, 'FIREBASE_KEYS_INVALID');
    }
    _keys = {
      for (final key in list)
        if (key is Map && key['kid'] is String) key['kid'] as String: key,
    };
    _keysUntil = clock().toUtc().add(Duration(seconds: _keysMaxAge));
  }

  Future<Map<String, dynamic>> _claims(String token) async {
    try {
      if (token.length > 16384) throw const FormatException();
      final parts = token.split('.');
      if (parts.length != 3) throw const FormatException();
      final header = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
      );
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (header is! Map || claims is! Map<String, dynamic>) {
        throw const FormatException();
      }
      if (emulator != null) {
        if (header['alg'] != 'none' || parts[2].isNotEmpty) {
          throw const FormatException();
        }
      } else {
        if (header['alg'] != 'RS256' || header['kid'] is! String) {
          throw const FormatException();
        }
        if (!clock().toUtc().isBefore(_keysUntil)) {
          final pending = _loadingKeys ??= _loadKeys();
          try {
            await pending;
          } finally {
            if (identical(_loadingKeys, pending)) _loadingKeys = null;
          }
        }
        final key = _keys[header['kid']];
        if (key is! Map || key['kty'] != 'RSA' || key['alg'] != 'RS256') {
          throw const FormatException();
        }
        BigInt integer(String text) => BigInt.parse(
          base64Url
              .decode(base64Url.normalize(text))
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(),
          radix: 16,
        );
        final modulus = integer(key['n'] as String),
            exponent = integer(key['e'] as String);
        if (modulus.bitLength < 2048 || exponent < BigInt.from(3)) {
          throw const FormatException();
        }
        final verifier = RSASigner(SHA256Digest(), '0609608648016503040201')
          ..init(
            false,
            PublicKeyParameter<RSAPublicKey>(RSAPublicKey(modulus, exponent)),
          );
        if (!verifier.verifySignature(
          Uint8List.fromList(utf8.encode('${parts[0]}.${parts[1]}')),
          RSASignature(base64Url.decode(base64Url.normalize(parts[2]))),
        )) {
          throw const FormatException();
        }
      }
      final now = clock().toUtc().millisecondsSinceEpoch ~/ 1000;
      final exp = claims['exp'],
          issued = claims['iat'],
          authenticated = claims['auth_time'];
      if (claims['aud'] != project ||
          claims['iss'] != 'https://securetoken.google.com/$project' ||
          !FirebaseUser.validUid(claims['sub']) ||
          (claims.containsKey('user_id') &&
              claims['user_id'] != claims['sub']) ||
          exp is! int ||
          issued is! int ||
          authenticated is! int ||
          exp <= now ||
          issued > now ||
          authenticated > now ||
          exp <= issued ||
          authenticated > issued ||
          authenticated < 0) {
        throw const FormatException();
      }
      if (claims['firebase'] is Map &&
          (claims['firebase'] as Map)['tenant'] != null) {
        throw const FormatException();
      }
      return claims;
    } on FirebaseAdminException {
      rethrow;
    } catch (_) {
      throw const FirebaseAdminException(401, 'FIREBASE_ID_TOKEN_INVALID');
    }
  }

  Future<FirebaseAdminPrincipal> authenticate(
    String? authorization, {
    String? permission,
  }) async {
    if (authorization == null ||
        !authorization.startsWith('Bearer ') ||
        authorization.substring(7).contains(RegExp(r'\s'))) {
      throw const FirebaseAdminException(401, 'ADMIN_BEARER_REQUIRED');
    }
    final token = authorization.substring(7);
    final claims = await _claims(token);
    final uid = claims['sub'] as String;
    // Checked on EVERY request, including SOS transaction retries. Fail closed.
    final account = await _request('POST', _authUri('lookup'), {
      'idToken': token,
    });
    final users = account['users'];
    if (users is! List || users.length != 1 || users.single is! Map) {
      throw const FirebaseAdminException(401, 'FIREBASE_ACCOUNT_UNAVAILABLE');
    }
    final user = users.single as Map;
    final validSince = int.tryParse('${user['validSince']}');
    if (user['localId'] != uid ||
        user['disabled'] == true ||
        validSince == null ||
        (claims['auth_time'] as int) < validSince) {
      throw const FirebaseAdminException(
        401,
        'FIREBASE_ACCOUNT_DISABLED_OR_REVOKED',
      );
    }
    if (permission != null && !permission.endsWith('.read')) {
      productionWritePolicy?.active();
    }
    final path =
        'projects/$project/databases/$database/documents/$roleCollection/$uid';
    final document = await roles.get(
      path,
      'admin_role',
      query: {
        'mask.fieldPaths': ['schemaVersion', 'role', 'enabled', 'permissions'],
      },
      missingAllowed: true,
    );
    final fields =
        document?['fields'] ??
        (roleCollection == 'admins' ? <String, dynamic>{} : null);
    Object? field(String name, String type) =>
        fields is Map && fields[name] is Map
        ? (fields[name] as Map)[type]
        : null;
    if (document?['name'] != path ||
        fields is! Map ||
        (roleCollection == 'admin_roles' &&
            (field('schemaVersion', 'integerValue') != '1' ||
                field('role', 'stringValue') != 'admin' ||
                field('enabled', 'booleanValue') != true))) {
      throw const FirebaseAdminException(403, 'FIREBASE_ADMIN_REQUIRED');
    }
    // Single-center business policy: Auth + enabled admin role grants every
    // approved business capability, never secret/raw-document access.
    if (singleCenterAdmins || roleCollection == 'admins') {
      final principal = FirebaseAdminPrincipal._(
        uid,
        Set.unmodifiable(
          readOnly
              ? permissions.where((p) => p.endsWith('.read'))
              : productionWritePolicy != null
              ? permissions.where(
                  (p) => !p.startsWith('notifications.') || p.endsWith('.read'),
                )
              : permissions,
        ),
        true,
      );
      if (permission != null) principal.require(permission);
      return principal;
    }
    final raw = field('permissions', 'arrayValue');
    if (raw is! Map) {
      throw const FirebaseAdminException(403, 'ADMIN_ROLE_INVALID');
    }
    final values = raw['values'];
    if (values != null && values is! List) {
      throw const FirebaseAdminException(403, 'ADMIN_ROLE_INVALID');
    }
    final allowed = <String>{};
    for (final value in (values as List? ?? [])) {
      if (value is! Map ||
          value['stringValue'] is! String ||
          !permissions.contains(value['stringValue'])) {
        throw const FirebaseAdminException(403, 'ADMIN_ROLE_INVALID');
      }
      allowed.add(value['stringValue'] as String);
    }
    if (readOnly) allowed.removeWhere((p) => !p.endsWith('.read'));
    final principal = FirebaseAdminPrincipal._(uid, Set.unmodifiable(allowed));
    if (permission != null) principal.require(permission);
    return principal;
  }

  Future<Map<String, Object?>> login(Map<String, dynamic> input) async {
    if (input.keys.any(
      (k) => !{'type', 'idToken', 'username', 'password'}.contains(k),
    )) {
      throw const FirebaseAdminException(400, 'ADMIN_LOGIN_ARGUMENT');
    }
    String token;
    if (input['idToken'] is String &&
        !input.containsKey('password') &&
        !input.containsKey('username')) {
      token = input['idToken'] as String;
    } else {
      if (input.containsKey('idToken') ||
          input['username'] is! String ||
          input['password'] is! String ||
          (input['username'] as String).isEmpty ||
          (input['password'] as String).isEmpty) {
        throw const FirebaseAdminException(400, 'ADMIN_LOGIN_ARGUMENT');
      }
      final result = await _request('POST', _authUri('signInWithPassword'), {
        'email': input['username'],
        'password': input['password'],
        'returnSecureToken': true,
      });
      if (result['idToken'] is! String) {
        throw const FirebaseAdminException(
          503,
          'FIREBASE_AUTH_RESPONSE_INVALID',
        );
      }
      token = result['idToken'] as String;
    }
    final principal = await authenticate('Bearer $token');
    return {
      'success': true,
      'token': token,
      'username': principal.uid,
      'zoneId': null,
      'authSource': 'firebase',
      'adminUid': principal.uid,
      'permissions': principal.permissions.toList(),
      'tokenType': 'firebase_id_token',
    };
  }

  void close() {
    client.close();
    roles.client.close();
  }
}
