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
  for (final uppercase in [true, false]) {
    test(
        'cyclone analysis parses official casing $uppercase without claiming active warning',
        () async {
      final old = AdminApiClient.shared;
      AdminApiSession.token = 'synthetic';
      final fixes = [
        {uppercase ? 'DateTime' : 'fixTime': '2026-11-11T14:00:00+08:00'},
        {uppercase ? 'DateTime' : 'fixTime': '2026-11-10T08:00:00+08:00'},
      ];
      AdminApiClient.shared = AdminApiClient(
          client: MockClient((r) async => http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'records': {
                    uppercase ? 'TropicalCyclones' : 'tropicalCyclones': {
                      uppercase ? 'TropicalCyclone' : 'tropicalCyclone': [
                        {
                          uppercase ? 'CwaTyphoonName' : 'cwaTyphoonName':
                              '合成氣旋',
                          uppercase ? 'AnalysisData' : 'analysisData': {
                            uppercase ? 'Fix' : 'fix': fixes
                          },
                          'ForecastData': {
                            'Fix': [
                              {'DateTime': '2026-11-15T00:00:00+08:00'}
                            ]
                          }
                        }
                      ]
                    }
                  }
                }
              }),
              200,
              headers: {'content-type': 'application/json'})));
      try {
        final alerts = await WeatherService.fetchTyphoons();
        expect(alerts, hasLength(1));
        expect(alerts.single.time.toUtc(), DateTime.utc(2026, 11, 11, 6));
        expect(alerts.single.title, '合成氣旋 熱帶氣旋資料');
        expect(alerts.single.severity, '資料');
        expect(alerts.single.description, contains('不等同已發布颱風警報'));
      } finally {
        AdminApiClient.shared = old;
        AdminApiSession.token = null;
      }
    });
  }
  test(
      'cyclone missing analysis time surfaces error rather than false empty success',
      () async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(
        client: MockClient((_) async => http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'records': {
                  'TropicalCyclones': {
                    'TropicalCyclone': [
                      {'CwaTyphoonName': '合成氣旋'}
                    ]
                  }
                }
              }
            }),
            200,
            headers: {'content-type': 'application/json'})));
    try {
      await expectLater(WeatherService.fetchTyphoons(), throwsFormatException);
    } finally {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    }
  });
  test(
      'unqualified CWA earthquake and warning times use Taiwan rather than browser locale',
      () async {
    final old = AdminApiClient.shared;
    AdminApiSession.token = 'synthetic';
    AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
      final dataset = jsonDecode(r.body)['dataset'];
      return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'records': dataset == 'E-A0015-001'
                  ? {
                      'Earthquake': [
                        {
                          'EarthquakeInfo': {
                            'OriginTime': '2026-11-29 16:25:00',
                            'EarthquakeMagnitude': {'MagnitudeValue': 4.0}
                          }
                        }
                      ]
                    }
                  : {
                      'location': [
                        {
                          'locationName': '合成地區',
                          'hazardConditions': {
                            'hazards': [
                              {
                                'info': {
                                  'phenomena': '大雨',
                                  'significance': '特報'
                                },
                                'validTime': {
                                  'startTime': '2026-11-29 16:25:00'
                                }
                              }
                            ]
                          }
                        }
                      ]
                    }
            }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    try {
      expect((await WeatherService.fetchEarthquakes()).single.time,
          DateTime.utc(2026, 11, 29, 8, 25));
      expect((await WeatherService.fetchHeavyRain()).single.time,
          DateTime.utc(2026, 11, 29, 8, 25));
    } finally {
      AdminApiClient.shared = old;
      AdminApiSession.token = null;
    }
  });
}
