import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'temporary staging refresh failure preserves identity but does not return stale token',
      () async {
    if (!ApiConfig.staging) return;
    var now = DateTime.utc(2026, 11, 27), failure = true, invalid = false;
    var refreshCalls = 0;
    final c = MockClient((r) async {
      final b = jsonDecode(r.body);
      if (b['type'] == 'stagingAuth') {
        if (b['operation'] == 'refresh') {
          refreshCalls++;
          if (invalid)
            return http.Response(
                '{"success":false,"code":"STAGING_AUTH_REJECTED"}', 401);
          if (failure)
            return http.Response(
                '{"success":false,"code":"STAGING_AUTH_TEMPORARILY_UNAVAILABLE"}',
                503);
          return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id_token': 'new-synthetic',
                  'refresh_token': 'synthetic-refresh',
                  'user_id': 'test-admin',
                  'expires_in': '3600'
                }
              }),
              200);
        }
        return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'idToken': 'old-synthetic',
                'refreshToken': 'synthetic-refresh',
                'localId': 'test-admin',
                'expiresIn': '3600'
              }
            }),
            200);
      }
      return http.Response(
          jsonEncode({
            'success': true,
            'authSource': 'firebase',
            'adminUid': 'test-admin',
            'token': 'old-synthetic',
            'permissions': ['health.read']
          }),
          200);
    });
    final s = AdminSession(client: c, clock: () => now);
    addTearDown(c.close);
    await s.login('synthetic@example.invalid', 'public-unit-only',
        api: AdminApiClient(client: c, session: s));
    now = now.add(const Duration(minutes: 59));
    await expectLater(s.token(),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 503)));
    expect(s.signedIn, true);
    expect(s.uid, 'test-admin');
    failure = false;
    expect(await s.token(), 'new-synthetic');
    expect(refreshCalls, 2);
    now = now.add(const Duration(minutes: 59));
    invalid = true;
    await expectLater(s.token(),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 401)));
    expect(s.signedIn, false);
    expect(s.permissions, isEmpty);
  }, skip: !ApiConfig.staging);
}
