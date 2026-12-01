import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

class WeatherException implements Exception {
  final int status;
  final String code;
  const WeatherException(this.status, this.code);
  @override
  String toString() => code;
}

/// Fixed public weather feeds only. No user locations or configurable URLs.
class WeatherProxy {
  static const datasets = {'E-A0015-001', 'W-C0033-001', 'W-C0034-005'};
  final bool enabled;
  final String? _key;
  final http.Client _client;
  final DateTime Function() now;
  final Duration timeout;
  final _cache = <String, ({DateTime until, Map<String, Object?> value})>{};
  final _inflight = <String, Future<Map<String, Object?>>>{};
  final _failed = <String, DateTime>{};
  WeatherProxy({
    required this.enabled,
    String? key,
    http.Client? client,
    DateTime Function()? clock,
    this.timeout = const Duration(seconds: 8),
  }) : _key = key,
       _client = client ?? http.Client(),
       now = clock ?? DateTime.now;
  factory WeatherProxy.fromEnvironment(Map<String, String> env) => WeatherProxy(
    enabled: env['CWA_WEATHER_ENABLED'] == 'true',
    key: env['CWA_API_KEY'],
  );
  Future<Map<String, Object?>> get(String dataset) async {
    if (!datasets.contains(dataset))
      throw const WeatherException(400, 'WEATHER_DATASET_INVALID');
    if (!enabled || _key == null || _key.trim().isEmpty)
      throw const WeatherException(503, 'WEATHER_NOT_CONFIGURED');
    final c = _cache[dataset];
    if (c != null && now().isBefore(c.until)) return c.value;
    if (_inflight.containsKey(dataset)) return _inflight[dataset]!;
    if (_failed[dataset] != null && now().isBefore(_failed[dataset]!))
      throw const WeatherException(503, 'WEATHER_COOLDOWN');
    final task = _fetch(dataset);
    _inflight[dataset] = task;
    try {
      final value = await task;
      _cache[dataset] = (
        until: now().add(const Duration(minutes: 2)),
        value: value,
      );
      return value;
    } catch (_) {
      _failed[dataset] = now().add(const Duration(seconds: 15));
      rethrow;
    } finally {
      _inflight.remove(dataset);
    }
  }

  Future<Map<String, Object?>> _fetch(String dataset) async {
    try {
      final uri = Uri.https(
        'opendata.cwa.gov.tw',
        '/api/v1/rest/datastore/$dataset',
        {'format': 'JSON', if (dataset == 'E-A0015-001') 'limit': '5'},
      );
      final req = http.Request('GET', uri)..followRedirects = false;
      req.headers['Authorization'] = _key!;
      final response = await _client.send(req).timeout(timeout);
      if (response.statusCode != 200)
        throw const WeatherException(502, 'WEATHER_UPSTREAM_REJECTED');
      final bytes = BytesBuilder();
      await for (final b in response.stream.timeout(timeout)) {
        bytes.add(b);
        if (bytes.length > 2 * 1024 * 1024)
          throw const WeatherException(502, 'WEATHER_RESPONSE_TOO_LARGE');
      }
      final data = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (data is! Map ||
          data['records'] is! Map ||
          !['true', true].contains(data['success']))
        throw const WeatherException(502, 'WEATHER_RESPONSE_INVALID');
      return {
        'dataset': dataset,
        'source': 'cwa',
        'records': _safe(data['records']),
        'fetchedAt': now().toUtc().toIso8601String(),
      };
    } on WeatherException {
      rethrow;
    } on TimeoutException {
      throw const WeatherException(504, 'WEATHER_TIMEOUT');
    } catch (_) {
      throw const WeatherException(503, 'WEATHER_UNAVAILABLE');
    }
  }

  Object? _safe(Object? v) {
    if (v is Map)
      return {
        for (final e in v.entries)
          if (!{
            'authorization',
            'apikey',
            'api_key',
            'token',
            'access_token',
            'private_key',
          }.contains('${e.key}'.toLowerCase()))
            '${e.key}': _safe(e.value),
      };
    if (v is List) return v.map(_safe).toList();
    if (v is String) return v.replaceAll(_key!, '[redacted]');
    return v;
  }

  void close() => _client.close();
}
