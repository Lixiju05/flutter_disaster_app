import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/core/hosted_admin_config.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'hosted sign-in/refresh/logout use approved HTTPS gateway; write stays disabled',
      () async {
    var now = DateTime.utc(2026, 11, 28), failure = false, revoked = false;
    final calls = <Map>[];
    final c = MockClient((r) async {
      expect(r.url.origin, HostedAdminConfig.apiOrigin);
      final b = jsonDecode(r.body) as Map;
      calls.add(b);
      if (b['type'] == 'cloudAuth') {
        if (b['operation'] == 'refresh') {
          if (revoked)
            return http.Response('{"success":false,"code":"REVOKED"}', 401);
          if (failure)
            return http.Response('{"success":false,"code":"AUTH_OUTAGE"}', 503);
          return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id_token': 'synthetic-new',
                  'refresh_token': 'synthetic-refresh',
                  'user_id': 'synthetic-admin',
                  'expires_in': '3600'
                }
              }),
              200);
        }
        return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'idToken': 'synthetic-old',
                'refreshToken': 'synthetic-refresh',
                'localId': 'synthetic-admin',
                'expiresIn': '3600'
              }
            }),
            200);
      }
      if (b['type'] == 'login')
        return http.Response(
            jsonEncode({
              'success': true,
              'authSource': 'firebase',
              'token': 'synthetic-old',
              'adminUid': 'synthetic-admin',
              'permissions': ['users.read']
            }),
            200);
      expect(r.headers['Authorization'], 'Bearer synthetic-new');
      return http.Response('{"success":true,"data":{}}', 200);
    });
    final session = AdminSession(client: c, clock: () => now);
    final actualApi = AdminApiClient(client: c, session: session);
    addTearDown(c.close);
    await session.login('synthetic@example.invalid', 'public-unit-input',
        api: actualApi);
    expect(session.signedIn, true);
    expect(calls.map((x) => x['type']), ['cloudAuth', 'login']);
    expect(ApiConfig.businessWritesDisabled, true);
    expect(ApiConfig.noticeWritesDisabled, true);
    await expectLater(actualApi.post({'type': 'issueInventory'}),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 403)));
    now = now.add(const Duration(minutes: 59));
    failure = true;
    await expectLater(session.token(),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 503)));
    expect(session.signedIn, true);
    failure = false;
    await actualApi.post({'type': 'getFirebaseUsers'});
    now = now.add(const Duration(minutes: 59));
    revoked = true;
    await expectLater(session.token(),
        throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 401)));
    expect(session.signedIn, false);
    // Endpoint override is rejected before transport regardless of credentials.
    await expectLater(
        AdminApiClient(
                client: c, session: session, baseUrl: 'http://127.0.0.1:8086')
            .post({'type': 'login'}, authenticated: false),
        throwsA(isA<AdminApiError>()));
  }, skip: !HostedAdminConfig.enabled);
  test('hosted notice uses fixed cloud database and never SA/write transport',
      () async {
    var calls = 0;
    final c = MockClient((r) async {
      calls++;
      return http.Response('{}', 200);
    });
    addTearDown(c.close);
    final repo =
        NoticeRepository(client: c, tokenProvider: () => 'synthetic-id-token');
    expect(repo.database,
        'projects/${HostedAdminConfig.project}/databases/${HostedAdminConfig.database}');
    await expectLater(repo.request('POST', ':commit', body: {'writes': []}),
        throwsA(anything));
    expect(calls, 0);
  }, skip: !HostedAdminConfig.enabled);
}
