import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../services/isolated_request_pool.dart';
import 'deployment_config.dart';

typedef DeploymentHandler =
    Future<void> Function(HttpRequest, Map<String, dynamic>);
Future<void> deploymentJson(
  HttpRequest r,
  int status,
  Map<String, dynamic> value,
) async {
  r.response.statusCode = status;
  r.response.headers.contentType = ContentType.json;
  r.response.write(jsonEncode(value));
  await r.response.close();
}

/// Fixed routing, bounded intake and per-instance admission. Auth remains required
/// by every business handler even for clients that omit Origin.
class DeploymentHttpServer {
  final DeploymentConfig config;
  final DeploymentHandler handler;
  final Future<void> Function() closeResources;
  final IsolatedRequestPool pool;
  final Future<void> Function() initialize;
  HttpServer? _server;
  bool ready = false, _closing = false;
  final DateTime Function() clock;
  DateTime? _window;
  int _authRequests = 0;
  DeploymentHttpServer(
    this.config,
    this.handler, {
    required this.initialize,
    required this.closeResources,
    DateTime Function()? clock,
    int maxConcurrent = 12,
  }) : pool = IsolatedRequestPool(maxConcurrent: maxConcurrent),
       clock = clock ?? DateTime.now;
  int get port => _server!.port;
  Future<void> start({int? testPort}) async {
    if (_server != null || _closing) {
      throw const DeploymentFailure('DEPLOYMENT_ALREADY_STARTED');
    }
    try {
      await initialize();
      _server = await HttpServer.bind(config.address, testPort ?? config.port);
      ready = true;
      _server!.listen(
        (r) {
          pool.dispatch(
            () => _handle(r),
            onUnavailable: (_) => deploymentJson(r, 429, {
              'success': false,
              'code': 'DEPLOYMENT_BUSY',
            }),
            onFailure: () => deploymentJson(r, 503, {
              'success': false,
              'code': 'DEPLOYMENT_REQUEST_FAILED',
            }),
          );
        },
        onError: (_) {
          ready = false;
        },
      );
    } catch (_) {
      ready = false;
      await closeResources();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _input(HttpRequest r) async {
    final done = Completer<Map<String, dynamic>>();
    final bytes = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? sub;
    void fail(Object e) {
      if (!done.isCompleted) done.completeError(e);
      // Cancelling an unfinished HttpRequest closes its socket before a 408/413
      // can be flushed. Pause intake, flush the bounded error, then release it.
      sub?.pause();
      unawaited(
        r.response.done.then<void>(
          (_) async {
            await sub?.cancel();
          },
          onError: (Object _, StackTrace __) async {
            await sub?.cancel();
          },
        ),
      );
    }

    final timer = Timer(
      const Duration(seconds: 5),
      () => fail(const DeploymentFailure('DEPLOYMENT_BODY_TIMEOUT')),
    );
    sub = r.listen(
      (chunk) {
        if (bytes.length + chunk.length > 65536) {
          fail(const DeploymentFailure('DEPLOYMENT_BODY_TOO_LARGE'));
        } else {
          bytes.add(chunk);
        }
      },
      onError: (Object _) => fail(const FormatException()),
      onDone: () {
        if (done.isCompleted) return;
        try {
          final m = jsonDecode(utf8.decode(bytes.takeBytes()));
          if (m is! Map<String, dynamic> ||
              m['type'] is! String ||
              !RegExp(r'^[A-Za-z][A-Za-z0-9]{0,79}$').hasMatch(m['type'])) {
            throw const FormatException();
          }
          done.complete(m);
        } catch (_) {
          fail(const FormatException());
        }
      },
    );
    try {
      return await done.future;
    } finally {
      timer.cancel();
      // A failed intake is released after its error response has been flushed.
    }
  }

  Future<void> _handle(HttpRequest r) async {
    try {
      r.response.headers.set('Cache-Control', 'no-store');
      r.response.headers.set('X-Content-Type-Options', 'nosniff');
      r.response.headers.set('Vary', 'Origin');
      final origin = r.headers.value('origin');
      if (origin != null) {
        if (!config.origins.contains(origin)) {
          await deploymentJson(r, 403, {
            'success': false,
            'code': 'DEPLOYMENT_ORIGIN_REJECTED',
          });
          return;
        }
        r.response.headers.set('Access-Control-Allow-Origin', origin);
      }
      // TLS terminates at the approved edge; Forwarded headers are never auth/host evidence.
      if (r.uri.hasQuery ||
          r.uri.pathSegments.any((s) => s.contains('/') || s == '..')) {
        await deploymentJson(r, 400, {
          'success': false,
          'code': 'DEPLOYMENT_PATH_REJECTED',
        });
        return;
      }
      if (r.method == 'GET' && {'/healthz', '/readyz'}.contains(r.uri.path)) {
        await deploymentJson(r, r.uri.path == '/readyz' && !ready ? 503 : 200, {
          'status': r.uri.path == '/healthz'
              ? 'alive'
              : ready
              ? 'ready'
              : 'not_ready',
        });
        return;
      }
      if (!{'/', '/api', '/api/'}.contains(r.uri.path)) {
        await deploymentJson(r, 404, {
          'success': false,
          'code': 'DEPLOYMENT_NOT_FOUND',
        });
        return;
      }
      if (r.method == 'OPTIONS') {
        final method = r.headers.value('access-control-request-method');
        final headers =
            (r.headers.value('access-control-request-headers') ?? '')
                .toLowerCase()
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty);
        if (origin == null ||
            method != 'POST' ||
            headers.any(
              (s) => !{
                'authorization',
                'content-type',
                if (config.controlled != null) 'x-hucares-capability',
              }.contains(s),
            )) {
          await deploymentJson(r, 403, {
            'success': false,
            'code': 'DEPLOYMENT_PREFLIGHT_REJECTED',
          });
          return;
        }
        r.response.headers.set('Access-Control-Allow-Methods', 'POST');
        r.response.headers.set(
          'Access-Control-Allow-Headers',
          'Authorization, Content-Type${config.controlled != null ? ', X-HuCARES-Capability' : ''}',
        );
        r.response.statusCode = 204;
        await r.response.close();
        return;
      }
      if (r.method != 'POST') {
        r.response.headers.set('Allow', 'POST, OPTIONS');
        await deploymentJson(r, 405, {
          'success': false,
          'code': 'DEPLOYMENT_POST_REQUIRED',
        });
        return;
      }
      if (!ready) {
        await deploymentJson(r, 503, {
          'success': false,
          'code': 'DEPLOYMENT_NOT_READY',
        });
        return;
      }
      final ct = r.headers.contentType;
      if (ct?.mimeType != 'application/json' ||
          ct?.charset != null && ct!.charset!.toLowerCase() != 'utf-8' ||
          r.headers.value('content-encoding') != null) {
        r.response.persistentConnection = false;
        await deploymentJson(r, 415, {
          'success': false,
          'code': 'DEPLOYMENT_JSON_REQUIRED',
        });
        return;
      }
      if (r.contentLength > 65536) {
        r.response.persistentConnection = false;
        await deploymentJson(r, 413, {
          'success': false,
          'code': 'DEPLOYMENT_BODY_TOO_LARGE',
        });
        return;
      }
      final input = await _input(r);
      if ({'cloudAuth', 'login'}.contains(input['type'])) {
        final now = clock();
        if (_window == null ||
            now.difference(_window!) >= const Duration(minutes: 1)) {
          _window = now;
          _authRequests = 0;
        }
        if (++_authRequests > 20) {
          r.response.headers.set('Retry-After', '60');
          await deploymentJson(r, 429, {
            'success': false,
            'code': 'DEPLOYMENT_AUTH_RATE_LIMITED',
          });
          return;
        }
      }
      await handler(r, input);
    } on DeploymentFailure catch (e) {
      r.response.persistentConnection = false;
      await deploymentJson(
        r,
        e.code == 'DEPLOYMENT_BODY_TOO_LARGE' ? 413 : 408,
        {'success': false, 'code': e.code},
      );
    } on FormatException {
      await deploymentJson(r, 400, {
        'success': false,
        'code': 'DEPLOYMENT_INVALID_JSON',
      });
    }
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    ready = false;
    final server = _server;
    if (server != null) {
      unawaited(server.close());
    }
    try {
      await pool.close().timeout(const Duration(seconds: 6));
    } on TimeoutException {
      /* bounded shutdown; closing resources aborts transport */
    } finally {
      await server?.close(force: true);
      await closeResources();
    }
  }
}
