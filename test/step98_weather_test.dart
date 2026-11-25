import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_disaster_app/admin_APP/screens/weather_service.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/weather_viewmodel.dart';

void main() {
  test(
      'all feeds use authenticated backend; empty success is valid and no direct provider URL',
      () async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    final requests = <Map>[];
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      expect(r.url.host, '127.0.0.1');
      expect(r.headers['Authorization'], 'Bearer synthetic');
      requests.add(jsonDecode(r.body));
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {'records': {}}
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    try {
      expect(await WeatherService.fetchAllAlerts(), isEmpty);
      expect(requests.length, 3);
      expect(
          requests.every(
              (r) => r['type'] == 'getWeatherData' && !r.containsKey('apiKey')),
          true);
    } finally {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    }
  });
  test('missing configuration surfaces error, never fake safety or weather',
      () async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((_) async => http.Response(
            '{"success":false,"code":"WEATHER_NOT_CONFIGURED"}', 503,
            headers: {'content-type': 'application/json'})));
    final vm = WeatherViewModel();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(vm.errorMessage, contains('WEATHER_NOT_CONFIGURED'));
    expect(vm.alerts, isEmpty);
    expect(vm.hasRealData, false);
    vm.dispose();
    AdminApiClient.shared = old;
    AdminApiSession.token = null;
  });
}
