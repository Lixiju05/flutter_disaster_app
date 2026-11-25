import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/api_config.dart';
import 'reverse_geocoding_client.dart' show AdminApiSession;

class AdminApiError implements Exception {
  final int status;
  final String code;
  const AdminApiError(this.status, this.code);
  @override
  String toString() => switch (status) {
        401 => '登入已失效，請重新登入（$code）',
        403 => '沒有此操作權限（$code）',
        409 when code == 'SUPPLY_REQUEST_NOT_FULLY_ISSUED' =>
          '尚有剩餘需求，請先確認實際出庫後再完成',
        409 => '資料已變更或此流程不可用，請重新整理（$code）',
        404 => '找不到指定資料或目前功能不可用，請重新整理（$code）',
        503 => '服務尚未啟用或暫時無法使用（$code）',
        _ => '操作未確認（$code）',
      };
}

/// Backend verifies every ID token/account/role; never stores passwords or logs bodies.
/// This integration is explicitly local Auth Emulator only; no live Auth fallback.
class AdminSession extends ChangeNotifier {
  static final instance = AdminSession();
  final http.Client transport;
  final DateTime Function() now;
  String? _refresh;
  DateTime? _expires;
  String? authNotice;
  String? uid;
  Set<String> permissions = {};
  Future<void>? _refreshing;
  int generation = 0;
  AdminSession({http.Client? client, DateTime Function()? clock})
      : transport = client ?? http.Client(),
        now = clock ?? DateTime.now;
  bool get signedIn => AdminApiSession.token != null;
  bool permits(String permission) => permissions.contains(permission);
  Future<Map<String, dynamic>> _auth(
      String operation, Map<String, dynamic> body,
      {bool refresh = false}) async {
    const project = String.fromEnvironment('ADMIN_FIREBASE_PROJECT',
        defaultValue: 'demo-hucares-sos');
    if (project != 'demo-hucares-sos')
      throw const AdminApiError(503, 'LOCAL_AUTH_CONFIGURATION_REQUIRED');
    final uri = Uri.parse(
        'http://127.0.0.1:9098/${refresh ? 'securetoken' : 'identitytoolkit'}.googleapis.com/v1/${refresh ? 'token' : 'accounts:$operation'}?key=synthetic-local-only');
    final response = await transport
        .post(uri,
            headers: {
              'Content-Type': refresh
                  ? 'application/x-www-form-urlencoded'
                  : 'application/json'
            },
            body: refresh ? body : jsonEncode(body))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200)
      throw const AdminApiError(401, 'AUTH_SIGN_IN_OR_REFRESH_REJECTED');
    return Map<String, dynamic>.from(
        jsonDecode(utf8.decode(response.bodyBytes)) as Map);
  }

  Future<void> login(String email, String password,
      {AdminApiClient? api}) async {
    await logout();
    final epoch = generation;
    try {
      final auth = await _auth('signInWithPassword',
          {'email': email, 'password': password, 'returnSecureToken': true});
      final token = auth['idToken'];
      if (token is! String || auth['refreshToken'] is! String)
        throw const AdminApiError(401, 'AUTH_RESPONSE_INVALID');
      final result = await (api ?? AdminApiClient(session: this))
          .post({'type': 'login', 'idToken': token}, authenticated: false);
      if (epoch != generation ||
          result['authSource'] != 'firebase' ||
          result['adminUid'] != auth['localId']) {
        throw const AdminApiError(401, 'ADMIN_IDENTITY_CHANGED');
      }
      AdminApiSession.token = result['token'] as String;
      uid = result['adminUid'] as String;
      permissions = (result['permissions'] as List).cast<String>().toSet();
      _refresh = auth['refreshToken'] as String;
      _expires = now()
          .add(Duration(seconds: int.tryParse('${auth['expiresIn']}') ?? 3600));
      notifyListeners();
    } catch (_) {
      await logout();
      rethrow;
    }
  }

  Future<String> token() async {
    if (!signedIn) throw const AdminApiError(401, 'ADMIN_SESSION_REQUIRED');
    if (_expires != null &&
        now().isAfter(_expires!.subtract(const Duration(minutes: 2)))) {
      await (_refreshing ??= _update().whenComplete(() => _refreshing = null));
    }
    if (!signedIn) throw const AdminApiError(401, 'ADMIN_SESSION_REQUIRED');
    return AdminApiSession.token!;
  }

  Future<void> _update() async {
    final epoch = generation, previousUid = uid;
    try {
      if (_refresh == null)
        throw const AdminApiError(401, 'AUTH_REFRESH_REQUIRED');
      final result = await _auth(
          '', {'grant_type': 'refresh_token', 'refresh_token': _refresh!},
          refresh: true);
      if (epoch != generation ||
          result['user_id'] != previousUid ||
          result['id_token'] is! String) {
        throw const AdminApiError(401, 'ADMIN_IDENTITY_CHANGED');
      }
      // The next backend API rechecks account and role; refresh grants no new rights.
      AdminApiSession.token = result['id_token'] as String;
      _refresh = result['refresh_token'] as String? ?? _refresh;
      _expires = now().add(
          Duration(seconds: int.tryParse('${result['expires_in']}') ?? 3600));
    } catch (_) {
      if (epoch == generation) await logout(notice: '登入憑證已失效，請重新登入。');
      rethrow;
    }
  }

  Future<void> logout({String? notice}) async {
    authNotice = notice;
    generation++;
    AdminApiSession.token = null;
    uid = null;
    _refresh = null;
    _expires = null;
    permissions = {};
    final prefs = await SharedPreferences.getInstance();
    for (final key in ['adminId', 'adminToken', 'adminArea']) {
      await prefs.remove(key);
    }
    notifyListeners();
  }
}

class AdminApiClient {
  static AdminApiClient shared = AdminApiClient();
  final http.Client transport;
  final AdminSession session;
  final String baseUrl;
  AdminApiClient(
      {http.Client? client,
      AdminSession? session,
      this.baseUrl = ApiConfig.baseUrl})
      : transport = client ?? http.Client(),
        session = session ?? AdminSession.instance;
  Future<Map<String, dynamic>> post(Map<String, dynamic> body,
      {bool authenticated = true}) async {
    final epoch = session.generation;
    try {
      final token = authenticated ? await session.token() : null;
      final response = await transport
          .post(Uri.parse(baseUrl),
              headers: {
                'Content-Type': 'application/json',
                if (token != null) 'Authorization': 'Bearer $token'
              },
              body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      if (authenticated && epoch != session.generation)
        throw const AdminApiError(401, 'ADMIN_IDENTITY_CHANGED');
      Map<String, dynamic> result;
      try {
        result = Map<String, dynamic>.from(
            jsonDecode(utf8.decode(response.bodyBytes)) as Map);
      } catch (_) {
        throw const AdminApiError(503, 'INVALID_RESPONSE');
      }
      if (response.statusCode != 200 || result['success'] != true) {
        if (authenticated &&
            (response.statusCode == 401 ||
                (response.statusCode == 403 &&
                    ['FIREBASE_ADMIN_REQUIRED', 'ADMIN_ROLE_INVALID']
                        .contains(result['code']))))
          await session.logout(notice: '登入身分已失效或管理員角色已停用，請重新登入。');
        throw AdminApiError(
            response.statusCode,
            result['code'] is String
                ? result['code'] as String
                : 'API_REJECTED');
      }
      return result;
    } on AdminApiError {
      rethrow;
    } on TimeoutException {
      throw const AdminApiError(504, 'TIMEOUT_KEEP_OPERATION_ID');
    } catch (_) {
      throw const AdminApiError(503, 'NETWORK_UNAVAILABLE');
    }
  }
}
