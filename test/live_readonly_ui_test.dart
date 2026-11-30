import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  test(
      'build-selected Auth route stays isolated; readonly never acquires Emulator token or write permission',
      () async {
    var authCalls = 0;
    final authTransport = MockClient((r) async {
      authCalls++;
      expect(ApiConfig.liveReadonly, false);
      expect(r.url.host, '127.0.0.1');
      expect(r.url.port, 9098);
      return http.Response(
          jsonEncode({
            'idToken': 'synthetic-auth-token',
            'refreshToken': 'synthetic-refresh',
            'localId': 'synthetic',
            'expiresIn': '3600'
          }),
          200);
    });
    addTearDown(authTransport.close);
    final calls = <Map>[];
    final session = AdminSession(client: authTransport);
    final api = AdminApiClient(
        session: session,
        baseUrl: 'http://127.0.0.1:8087',
        client: MockClient((r) async {
          expect(r.url.host, '127.0.0.1');
          expect(r.url.port, 8087);
          final body = jsonDecode(r.body) as Map;
          calls.add(body);
          return http.Response(
              jsonEncode({
                'success': true,
                'authSource': 'firebase',
                'readOnly': true,
                'adminUid': 'synthetic',
                'token': 'synthetic-test-token',
                'permissions': ['health.read', 'inventory.write'],
                'expiresAt': DateTime.now()
                    .toUtc()
                    .add(const Duration(minutes: 20))
                    .toIso8601String()
              }),
              200);
        }));
    await session.login(
        'synthetic@example.invalid', 'synthetic-unit-test-password',
        api: api);
    expect(calls.single['type'], 'login');
    expect(calls.single.containsKey('idToken'), !ApiConfig.liveReadonly);
    expect(authCalls, ApiConfig.liveReadonly ? 0 : 1);
    expect(session.permits('health.read'), true);
    expect(session.permits('inventory.write'), !ApiConfig.liveReadonly);
    if (ApiConfig.liveReadonly) {
      await expectLater(api.post({'type': 'issueInventory'}),
          throwsA(isA<AdminApiError>().having((e) => e.status, 'status', 403)));
    }
    expect(calls.length, 1);
    await session.logout();
    expect(AdminApiSession.token, null);
  });
}
