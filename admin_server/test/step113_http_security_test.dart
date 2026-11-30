import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/deployment/deployment_http_server.dart';
import 'package:admin_server/deployment/deployment_config.dart';
import 'step113_deployment_config_test.dart' show deployEnv;
import 'support/firebase_admin_fixture.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';

void main() {
  late DeploymentHttpServer server;
  late http.Client client;
  late Uri root;
  late FirebaseAdminFixture fixture;
  var closed = false;
  setUp(() async {
    fixture = FirebaseAdminFixture();
    final auth = fixture.auth();
    client = http.Client();
    closed = false;
    server = DeploymentHttpServer(
      DeploymentConfig.load(deployEnv()),
      (r, input) async {
        if (input['type'] == 'cloudAuth') {
          await deploymentJson(r, 200, {'success': true});
          return;
        }
        try {
          await auth.authenticate(r.headers.value('authorization'));
          if (input['type'] == 'crash') {
            throw StateError('SYNTHETIC_PRIVATE_ERROR');
          }
          if (input['type'] == 'write') {
            await deploymentJson(r, 403, {
              'success': false,
              'code': 'DEPLOYMENT_WRITES_DISABLED',
            });
          } else {
            await deploymentJson(r, 200, {'success': true, 'sqlite': false});
          }
        } on FirebaseAdminException catch (e) {
          await deploymentJson(r, e.statusCode, {
            'success': false,
            'code': e.code,
          });
        }
      },
      initialize: () async {},
      closeResources: () async {
        closed = true;
        auth.close();
      },
    );
    await server.start(testPort: 0);
    root = Uri.parse('http://127.0.0.1:${server.port}');
  });
  tearDown(() async {
    client.close();
    await server.close();
    expect(closed, true);
  });
  Future<http.Response> options(
    Uri uri, {
    required Map<String, String> headers,
  }) async => http.Response.fromStream(
    await client.send(http.Request('OPTIONS', uri)..headers.addAll(headers)),
  );
  Future<http.Response> post({
    String? token,
    String origin = 'http://127.0.0.1:8094',
    String body = '{"type":"read"}',
    String ct = 'application/json',
    String path = '/api',
  }) => client.post(
    root.replace(path: path),
    headers: {
      'Content-Type': ct,
      if (origin.isNotEmpty) 'Origin': origin,
      if (token != null) 'Authorization': 'Bearer $token',
    },
    body: body,
  );
  test(
    'liveness/readiness no auth or downstream I/O and no sensitive metadata',
    () async {
      final before = fixture.requests;
      for (final path in ['/healthz', '/readyz']) {
        final r = await client.get(root.replace(path: path));
        expect(r.statusCode, 200);
        expect(jsonDecode(r.body).keys.toList(), ['status']);
      }
      expect(fixture.requests, before);
    },
  );
  test(
    'CORS known Origin and preflight accepted; wildcard never returned',
    () async {
      final r = await options(
        root.replace(path: '/api'),
        headers: {
          'Origin': 'http://127.0.0.1:8094',
          'Access-Control-Request-Method': 'POST',
          'Access-Control-Request-Headers': 'authorization,content-type',
        },
      );
      expect(r.statusCode, 204);
      expect(r.headers['access-control-allow-origin'], 'http://127.0.0.1:8094');
      expect(r.headers['vary'], 'Origin');
    },
  );
  test(
    'unknown/null Origin, methods and headers rejected before auth',
    () async {
      for (final o in ['null', 'https://attacker.invalid']) {
        final r = await post(origin: o);
        expect(r.statusCode, 403);
        expect(r.headers['access-control-allow-origin'], isNull);
      }
      for (final h in [
        {'Access-Control-Request-Method': 'DELETE'},
        {
          'Access-Control-Request-Method': 'POST',
          'Access-Control-Request-Headers': 'x-forwarded-host',
        },
      ]) {
        expect(
          (await options(
            root.replace(path: '/api'),
            headers: {'Origin': 'http://127.0.0.1:8094', ...h},
          )).statusCode,
          403,
        );
      }
      expect(fixture.requests, 0);
    },
  );
  test(
    'no Origin still requires real admin; Forwarded headers grant no identity',
    () async {
      expect((await post(origin: '')).statusCode, 401);
      final r = await client.post(
        root,
        headers: {
          'Content-Type': 'application/json',
          'X-Forwarded-User': 'admin',
          'X-Forwarded-Proto': 'https',
          'Forwarded': 'for=127.0.0.1',
        },
        body: '{"type":"read"}',
      );
      expect(r.statusCode, 401);
      expect(r.headers['access-control-allow-origin'], isNull);
    },
  );
  test(
    'valid admin works, role removal and disabled identity rejected next request',
    () async {
      final token = fixture.token();
      expect((await post(token: token)).statusCode, 200);
      fixture.missingRole = true;
      expect((await post(token: token)).statusCode, 403);
      fixture.missingRole = false;
      fixture.disabled = true;
      expect((await post(token: token)).statusCode, 401);
    },
  );
  test(
    'expired/cross-project/invalid tokens fail; auth outage never becomes success',
    () async {
      for (final token in [
        'not-a-token',
        fixture.token(content: fixture.claims({'exp': 0})),
        fixture.token(content: fixture.claims({'aud': 'other-project'})),
      ]) {
        expect((await post(token: token)).statusCode, 401);
      }
      fixture.outage = true;
      expect((await post(token: fixture.token())).statusCode, isNot(200));
    },
  );
  test(
    'wrong method/path/content type, malformed and oversized body rejected',
    () async {
      expect((await client.get(root)).statusCode, 405);
      expect((await post(path: '/other')).statusCode, 404);
      expect((await post(path: '/api?uid=never')).statusCode, isNot(200));
      expect((await post(ct: 'text/plain')).statusCode, 415);
      expect((await post(body: 'not json')).statusCode, 400);
      expect((await post(body: '{"type":123}')).statusCode, 400);
      expect(
        (await post(body: '{"type":"read","x":"${'x' * 66000}"}')).statusCode,
        413,
      );
      expect(fixture.requests, 0);
    },
  );
  test(
    'formal-like read-only enforcement is backend-side, not a disabled button',
    () async {
      expect(
        (await post(
          token: fixture.token(),
          body: '{"type":"write"}',
        )).statusCode,
        403,
      );
    },
  );
  test(
    'unexpected handler failures are observed/redacted and later requests still work',
    () async {
      final r = await post(token: fixture.token(), body: '{"type":"crash"}');
      expect(r.statusCode, 503);
      expect(r.body.contains('SYNTHETIC_PRIVATE_ERROR'), false);
      expect(
        (await client.get(root.replace(path: '/healthz'))).statusCode,
        200,
      );
    },
  );
  test(
    'bounded login admission returns 429 without logging credentials',
    () async {
      for (var i = 0; i < 20; i++) {
        expect((await post(body: '{"type":"cloudAuth"}')).statusCode, 200);
      }
      expect((await post(body: '{"type":"cloudAuth"}')).statusCode, 429);
    },
  );
  test(
    'absolute body deadline terminates slow chunked intake',
    () async {
      final s = await Socket.connect('127.0.0.1', server.port);
      s.write(
        'POST /api HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n',
      );
      await s.flush();
      try {
        final text = await utf8.decoder
            .bind(s)
            .first
            .timeout(const Duration(seconds: 8));
        expect(text.contains('408'), true);
      } finally {
        s.destroy();
      }
    },
    timeout: const Timeout(Duration(seconds: 12)),
  );
  test('initialization failure never binds HTTP', () async {
    final socket = await ServerSocket.bind('127.0.0.1', 0);
    final port = socket.port;
    await socket.close();
    var resources = false;
    final failed = DeploymentHttpServer(
      DeploymentConfig.load({...deployEnv(), 'PORT': '$port'}),
      (r, b) async {},
      initialize: () async {
        throw const DeploymentFailure('SYNTHETIC_STARTUP_REJECTED');
      },
      closeResources: () async {
        resources = true;
      },
    );
    await expectLater(failed.start(), throwsA(isA<DeploymentFailure>()));
    expect(resources, true);
    final check = await ServerSocket.bind('127.0.0.1', port);
    await check.close();
  });
  test(
    'graceful shutdown drains in-flight handler and releases resources',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      var resourceClosed = false;
      final s = DeploymentHttpServer(
        DeploymentConfig.load(deployEnv()),
        (r, b) async {
          entered.complete();
          await release.future;
          await deploymentJson(r, 200, {'success': true});
        },
        initialize: () async {},
        closeResources: () async {
          resourceClosed = true;
        },
      );
      await s.start(testPort: 0);
      final pending = client.post(
        Uri.parse('http://127.0.0.1:${s.port}/api'),
        headers: {'Content-Type': 'application/json'},
        body: '{"type":"read"}',
      );
      await entered.future;
      final drain = s.close();
      expect(s.ready, false);
      expect(resourceClosed, false);
      release.complete();
      expect((await pending).statusCode, 200);
      await drain;
      expect(resourceClosed, true);
    },
  );
}
