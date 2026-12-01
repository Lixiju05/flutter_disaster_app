import '../../core/production_notice_capability.dart';
import '../../core/hosted_capability.dart';
import '../../core/presentation_mode.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/api_config.dart';
import '../../core/hosted_admin_config.dart';
import 'reverse_geocoding_client.dart' show AdminApiSession;

class AdminApiError implements Exception {
  final int status;
  final String code;
  const AdminApiError(this.status, this.code);
  @override
  String toString() => switch (status) {
        401 => '登入已失效，請重新登入（$code）',
        403 when code == 'LIVE_READONLY_OPERATION_DISABLED' => '正式唯讀環境尚未接入此功能',
        403 when code == 'LIVE_READONLY_WRITE_DISABLED' => '正式唯讀模式禁止資料異動',
        403 when code == 'STAGING_WRITE_SCOPE_APPROVAL_REQUIRED' =>
          'Staging 尚未核准此寫入範圍，請先完成測試設定。',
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
/// Explicit hosted/local/staging profiles keep separate guarded Auth endpoints.
/// Authentication failure never falls back to another profile or SQLite.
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
    if (HostedAdminConfig.enabled) {
      HostedAdminConfig.validate(ApiConfig.baseUrl);
      final result = await AdminApiClient(client: transport, session: this)
          .post({
        'type': 'cloudAuth',
        'operation': refresh ? 'refresh' : operation,
        'data': body
      }, authenticated: false);
      return Map<String, dynamic>.from(result['data'] as Map);
    }
    if (ApiConfig.staging) {
      if (ApiConfig.liveReadonly ||
          ApiConfig.baseUrl != 'http://127.0.0.1:8088') {
        throw const AdminApiError(503, 'STAGING_ENDPOINT_REQUIRED');
      }
      final result =
          await AdminApiClient(client: transport, session: this).post({
        'type': 'stagingAuth',
        'operation': refresh ? 'refresh' : operation,
        'data': body,
      }, authenticated: false);
      return Map<String, dynamic>.from(result['data'] as Map);
    }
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
      if (ApiConfig.liveReadonly && !HostedAdminConfig.enabled) {
        if ((api?.baseUrl ?? ApiConfig.baseUrl) != 'http://127.0.0.1:8087') {
          throw const AdminApiError(503, 'LIVE_READONLY_ENDPOINT_REQUIRED');
        }
        final result = await (api ?? AdminApiClient(session: this)).post(
            {'type': 'login', 'username': email, 'password': password},
            authenticated: false);
        if (epoch != generation ||
            result['authSource'] != 'firebase' ||
            result['readOnly'] != true ||
            result['token'] is! String ||
            result['adminUid'] is! String) {
          throw const AdminApiError(401, 'LIVE_READONLY_LOGIN_REJECTED');
        }
        AdminApiSession.token = result['token'];
        uid = result['adminUid'];
        permissions = (result['permissions'] as List)
            .cast<String>()
            .where((p) => p.endsWith('.read'))
            .toSet();
        _refresh = null;
        _expires = DateTime.tryParse('${result['expiresAt']}') ?? now();
        notifyListeners();
        return;
      }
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
      if (HostedCapability.enabled) {
        try {
          final cap = await (api ?? AdminApiClient(session: this))
              .post({'type': 'getDeploymentCapabilities'});
          HostedCapability.install(
              Map<String, dynamic>.from(cap['data'] as Map), uid!);
        } on AdminApiError catch (e) {
          if (!HostedCapability.productionProfile ||
              !{'PRODUCTION_WRITE_REVOKED', 'PRODUCTION_APPROVAL_REQUIRED'}
                  .contains(e.code)) rethrow;
          // Real Auth/admin role already succeeded. Keep read access; no fallback login.
          HostedCapability.clear();
        }
      }
      if (ProductionNoticeCapability.profile) {
        final cap = await (api ?? AdminApiClient(session: this))
            .post({'type': 'getProductionNoticeCapability'});
        ProductionNoticeCapability.install(
            Map<String, dynamic>.from(cap['data'] as Map), uid!);
      }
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
      if (ApiConfig.liveReadonly && !HostedAdminConfig.enabled) {
        await logout(notice: '正式唯讀登入已到期，請重新登入。');
        throw const AdminApiError(401, 'ADMIN_SESSION_EXPIRED');
      }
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
    } on AdminApiError catch (e) {
      // A temporary refresh outage does not revoke the existing identity.
      // token() still requires refresh and never returns an expired Token.
      if (epoch == generation && {401, 403}.contains(e.status)) {
        await logout(notice: '登入憑證已失效，請重新登入。');
      }
      rethrow;
    } catch (_) {
      // Preserve refresh material for a later retry; do not bypass auth.
      rethrow;
    }
  }

  Future<void> logout({String? notice}) async {
    authNotice = notice;
    generation++;
    PresentationMode.reset();
    HostedCapability.clear();
    ProductionNoticeCapability.clear();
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
  // Several visible rows read progress at once. Bound HTTP concurrency below
  // the backend's four-request business pool; never retry writes automatically.
  static final Map<String, _ApiSlots> _slots = {};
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
    if (ApiConfig.businessWritesDisabled &&
        authenticated &&
        !((body['type'] as String? ?? '').startsWith('get') ||
            (body['type'] as String? ?? '').startsWith('search'))) {
      throw AdminApiError(
          403,
          ApiConfig.staging
              ? 'STAGING_WRITE_SCOPE_APPROVAL_REQUIRED'
              : 'LIVE_READONLY_WRITE_DISABLED');
    }
    if (HostedAdminConfig.enabled) {
      try {
        HostedAdminConfig.validate(baseUrl);
      } on FormatException {
        throw const AdminApiError(503, 'DEPLOYMENT_WEB_CONFIGURATION_REQUIRED');
      }
    }
    final epoch = session.generation;
    final isWrite = authenticated &&
        !(('${body['type']}').startsWith('get') ||
            ('${body['type']}').startsWith('search'));
    if (HostedCapability.enabled &&
        isWrite &&
        body['type'] != 'commitHostedNotice') {
      try {
        body = HostedCapability.operation(body);
      } on FormatException catch (e) {
        throw AdminApiError(403, '${e.message}');
      }
    }
    try {
      final token = authenticated ? await session.token() : null;
      final response = await _slots.putIfAbsent(baseUrl, _ApiSlots.new).run(() {
        if (authenticated && epoch != session.generation) {
          throw const AdminApiError(401, 'ADMIN_IDENTITY_CHANGED');
        }
        return transport
            .post(Uri.parse(baseUrl),
                headers: {
                  'Content-Type': 'application/json',
                  if (token != null) 'Authorization': 'Bearer $token',
                  if (HostedCapability.profile && isWrite)
                    'X-HuCARES-Capability': HostedCapability.approvedRun
                },
                body: jsonEncode(PresentationMode.request(body,
                    enabled: PresentationMode.enabled)))
            .timeout(const Duration(seconds: 20));
      });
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
            response.statusCode == 403 &&
            {
              'STAGING_CAPABILITY_EXPIRED',
              'STAGING_CAPABILITY_REVOKED',
              'PRODUCTION_WRITE_REVOKED',
              'PRODUCTION_APPROVAL_REQUIRED',
              'DEPLOYMENT_WRITES_DISABLED'
            }.contains(result['code'])) {
          HostedCapability.clear();
        }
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
      return Map<String, dynamic>.from(
          PresentationMode.response(result, enabled: PresentationMode.enabled)
              as Map);
    } on AdminApiError {
      rethrow;
    } on TimeoutException {
      throw const AdminApiError(504, 'TIMEOUT_KEEP_OPERATION_ID');
    } catch (_) {
      throw const AdminApiError(503, 'NETWORK_UNAVAILABLE');
    }
  }
}

class _ApiSlots {
  int active = 0;
  final waiting = <Completer<void>>[];
  Future<T> run<T>(Future<T> Function() action) async {
    if (active >= 3) {
      if (waiting.length >= 100) throw const AdminApiError(429, 'CLIENT_BUSY');
      final ready = Completer<void>();
      waiting.add(ready);
      await ready.future;
    } else {
      active++;
    }
    try {
      return await action();
    } finally {
      if (waiting.isNotEmpty) {
        waiting.removeAt(0).complete();
      } else {
        active--;
      }
    }
  }
}
