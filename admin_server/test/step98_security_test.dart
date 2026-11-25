import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/weather_proxy.dart';
import 'package:admin_server/database/database_service.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import '../bin/admin_server.dart' as api;
import 'support/firebase_admin_fixture.dart';

void main() {
  test(
    'SQLite missing bootstrap credentials creates no account; explicit synthetic credential then existing account untouched',
    () async {
      final dir = Directory.systemTemp.createTempSync(
        'hucares_step98_synthetic_',
      );
      final path = '${dir.path}/synthetic.sqlite';
      await expectLater(
        DatabaseService.init(
          databasePath: path,
          seedDemo: false,
          environment: {},
        ),
        throwsStateError,
      );
      final db = sqlite3.open(path, mode: OpenMode.readOnly);
      expect(db.select('SELECT id FROM admins'), isEmpty);
      db.dispose();
      final password = AdminSessionStore.generateToken();
      await DatabaseService.init(
        databasePath: path,
        seedDemo: false,
        environment: {
          'SQLITE_BOOTSTRAP_ADMIN_USERNAME': 'synthetic_admin',
          'SQLITE_BOOTSTRAP_ADMIN_PASSWORD': password,
        },
      );
      expect(
        await DatabaseService.instance.checkLogin('synthetic_admin', password),
        true,
      );
      DatabaseService.instance.close();
      await DatabaseService.init(
        databasePath: path,
        seedDemo: false,
        environment: {},
      );
      expect(
        await DatabaseService.instance.checkLogin('synthetic_admin', password),
        true,
      );
      expect(
        (await DatabaseService.instance.select('SELECT id FROM admins')).length,
        1,
      );
      DatabaseService.instance.close();
    },
  );
  test(
    'disabled or missing weather configuration makes zero connections',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      });
      for (final enabled in [false, true]) {
        final s = WeatherProxy(enabled: enabled, client: client);
        await expectLater(
          s.get('E-A0015-001'),
          throwsA(
            isA<WeatherException>().having(
              (e) => e.code,
              'code',
              'WEATHER_NOT_CONFIGURED',
            ),
          ),
        );
      }
      expect(calls, 0);
      client.close();
    },
  );
  test(
    'fixed HTTPS allowlist, header auth, merged request, cache and no key reflection',
    () async {
      var calls = 0;
      final gate = Completer<void>();
      final secret = 'synthetic-weather-only';
      final s = WeatherProxy(
        enabled: true,
        key: secret,
        client: MockClient((r) async {
          calls++;
          expect(r.url.host, 'opendata.cwa.gov.tw');
          expect(r.url.scheme, 'https');
          expect(r.url.queryParameters.containsKey('Authorization'), false);
          expect(r.headers['Authorization'], secret);
          await gate.future;
          return http.Response(
            jsonEncode({
              'success': 'true',
              'records': {
                'Earthquake': [],
                'Authorization': secret,
                'debug': secret,
              },
            }),
            200,
          );
        }),
      );
      final a = s.get('E-A0015-001'), b = s.get('E-A0015-001');
      gate.complete();
      final values = await Future.wait([a, b]);
      expect(calls, 1);
      expect(jsonEncode(values), isNot(contains(secret)));
      await s.get('E-A0015-001');
      expect(calls, 1);
      await expectLater(
        s.get('https://untrusted.invalid'),
        throwsA(isA<WeatherException>().having((e) => e.status, 'status', 400)),
      );
      expect(calls, 1);
      s.close();
    },
  );
  test(
    'timeout is sanitized and failure cools down instead of repeated requests',
    () async {
      var calls = 0;
      final s = WeatherProxy(
        enabled: true,
        key: 'synthetic-only',
        timeout: const Duration(milliseconds: 10),
        client: MockClient((_) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 80));
          return http.Response('{}', 200);
        }),
      );
      await expectLater(
        s.get('E-A0015-001'),
        throwsA(
          isA<WeatherException>().having(
            (e) => e.code,
            'code',
            'WEATHER_TIMEOUT',
          ),
        ),
      );
      await expectLater(
        s.get('E-A0015-001'),
        throwsA(
          isA<WeatherException>().having(
            (e) => e.code,
            'code',
            'WEATHER_COOLDOWN',
          ),
        ),
      );
      expect(calls, 1);
      s.close();
    },
  );
  test(
    'upstream errors never expose reflected credential or response body',
    () async {
      final s = WeatherProxy(
        enabled: true,
        key: 'synthetic-secret',
        client: MockClient(
          (_) async => http.Response('sensitive-upstream-reflection', 403),
        ),
      );
      await expectLater(
        s.get('E-A0015-001'),
        throwsA(
          isA<WeatherException>().having(
            (e) => e.toString(),
            'safe error',
            'WEATHER_UPSTREAM_REJECTED',
          ),
        ),
      );
      s.close();
    },
  );
  test(
    'HTTP requires admin role, missing config is 503 and delayed feed does not block other requests',
    () async {
      final f = FirebaseAdminFixture();
      api.configuredAdminAuthMode = 'firebase';
      api.firebaseAdminAuth = f.auth(singleCenterAdmins: true);
      api.weatherRequests = IsolatedRequestPool(maxConcurrent: 3);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final loop = api.serveRequests(
        server,
        allowedTypes: {'getWeatherData', 'getServiceStatus'},
      );
      final client = http.Client();
      Future<http.Response> post(Map body, {bool auth = true}) => client.post(
        Uri.parse('http://127.0.0.1:${server.port}'),
        headers: {
          'content-type': 'application/json',
          if (auth) 'Authorization': f.bearer,
        },
        body: jsonEncode(body),
      );
      try {
        expect(
          (await post({
            'type': 'getWeatherData',
            'dataset': 'E-A0015-001',
          }, auth: false)).statusCode,
          401,
        );
        f.role = 'resident';
        expect(
          (await post({
            'type': 'getWeatherData',
            'dataset': 'E-A0015-001',
          })).statusCode,
          403,
        );
        f.role = 'admin';
        api.weatherProxy = WeatherProxy(enabled: false);
        expect(
          (await post({
            'type': 'getWeatherData',
            'dataset': 'E-A0015-001',
          })).statusCode,
          503,
        );
        api.weatherProxy!.close();
        final gate = Completer<void>(), started = Completer<void>();
        api.weatherProxy = WeatherProxy(
          enabled: true,
          key: 'synthetic-only',
          client: MockClient((_) async {
            started.complete();
            await gate.future;
            return http.Response('{"success":"true","records":{}}', 200);
          }),
        );
        final slow = post({'type': 'getWeatherData', 'dataset': 'E-A0015-001'});
        await started.future;
        final quick = await post({
          'type': 'getServiceStatus',
        }).timeout(const Duration(seconds: 2));
        expect(quick.statusCode, 200);
        gate.complete();
        expect((await slow).statusCode, 200);
        expect(
          (await post({
            'type': 'getWeatherData',
            'dataset': 'E-A0015-001',
            'apiKey': 'not-accepted',
          })).statusCode,
          400,
        );
      } finally {
        await server.close(force: true);
        await loop;
        await api.weatherRequests.close();
        api.weatherProxy?.close();
        api.weatherProxy = null;
        api.firebaseAdminAuth?.close();
        api.firebaseAdminAuth = null;
        api.configuredAdminAuthMode = 'sqlite';
        client.close();
      }
    },
  );
}
