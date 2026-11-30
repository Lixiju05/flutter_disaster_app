import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

void main() {
  test(
      'read-only Notice permits only POST runQuery, never DELETE/PATCH lookalikes',
      () async {
    var calls = 0;
    final repo = NoticeRepository(
        live: true,
        tokenProvider: () => 'synthetic-token',
        client: MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }));
    for (final method in ['DELETE', 'PATCH', 'PUT']) {
      await expectLater(
          repo.request(method, '/synthetic:runQuery'), throwsA(anything));
    }
    expect(calls, 0);
    repo.client.close();
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'staging login/refresh/logout use only 8088, never Emulator or production',
      () async {
    if (!ApiConfig.staging) return;
    var clock = DateTime.utc(2026, 11, 26);
    var refresh = false;
    final transport = MockClient((r) async {
      expect(r.url.toString(), 'http://127.0.0.1:8088');
      final b = jsonDecode(r.body);
      if (b['type'] == 'stagingAuth') {
        refresh = b['operation'] == 'refresh';
        return http.Response(
            jsonEncode({
              'success': true,
              'data': refresh
                  ? {
                      'id_token': 'new-synthetic-token',
                      'refresh_token': 'synthetic-refresh',
                      'user_id': 'synthetic-admin',
                      'expires_in': '3600'
                    }
                  : {
                      'idToken': 'synthetic-token',
                      'refreshToken': 'synthetic-refresh',
                      'localId': 'synthetic-admin',
                      'expiresIn': '3600'
                    }
            }),
            200);
      }
      return http.Response(
          jsonEncode({
            'success': true,
            'authSource': 'firebase',
            'adminUid': 'synthetic-admin',
            'token': 'synthetic-token',
            'permissions': ['sos.read', 'sos.write']
          }),
          200);
    });
    final s = AdminSession(client: transport, clock: () => clock);
    final api = AdminApiClient(client: transport, session: s);
    await s.login('synthetic@example.invalid', 'unit-input', api: api);
    expect(s.permits('sos.write'), true);
    await expectLater(
        api.post({'type': 'startSosEventProcessing'}),
        throwsA(isA<AdminApiError>().having(
            (e) => e.code, 'code', 'STAGING_WRITE_SCOPE_APPROVAL_REQUIRED')));
    clock = clock.add(const Duration(minutes: 59));
    expect(await s.token(), 'new-synthetic-token');
    expect(refresh, true);
    await s.logout();
    expect(s.signedIn, false);
    transport.close();
    s.dispose();
  }, skip: !ApiConfig.staging);
  test(
      'staging Notice targets only staging and cannot publish before Rules approval',
      () async {
    var calls = 0;
    final repo = NoticeRepository(
        tokenProvider: () => 'synthetic-token',
        client: MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }));
    expect(repo.base,
        'https://firestore.googleapis.com/v1/projects/hucares-staging/databases/(default)/documents');
    await expectLater(repo.request('POST', ':commit', body: {'writes': []}),
        throwsA(anything));
    expect(calls, 0);
    repo.client.close();
  }, skip: !ApiConfig.staging);
}
