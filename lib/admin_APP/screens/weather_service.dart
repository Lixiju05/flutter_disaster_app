import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';

// ══════════════════════════════════════════════════════════
// DATA MODELS
// ══════════════════════════════════════════════════════════

enum DisasterType {
  earthquake,
  typhoon,
  rain,
  flood,
  wind,
  wave,
  other,
}

class DisasterAlert {
  final String id;
  final DisasterType type;
  final String title;
  final String description;
  final String location;
  final DateTime time;
  final String severity;
  final Map<String, dynamic> raw;

  const DisasterAlert({
    required this.id,
    required this.type,
    required this.title,
    required this.description,
    required this.location,
    required this.time,
    required this.severity,
    required this.raw,
  });
}

// ══════════════════════════════════════════════════════════
// WEATHER SERVICE
// ══════════════════════════════════════════════════════════

class WeatherService {
  static Future<Map<String, dynamic>> _dataset(String dataset) async {
    final response = await AdminApiClient.shared
        .post({'type': 'getWeatherData', 'dataset': dataset});
    final data = response['data'];
    if (data is! Map || data['records'] is! Map)
      throw const FormatException('WEATHER_RESPONSE_INVALID');
    return Map<String, dynamic>.from(data);
  }

  static Future<List<DisasterAlert>> fetchAllAlerts() async {
    try {
      final results = await Future.wait([
        fetchEarthquakes(),
        fetchHeavyRain(),
        fetchTyphoons(),
      ]);

      final all = results.expand((e) => e).toList();
      all.sort((a, b) => b.time.compareTo(a.time));

      return all;
    } catch (e) {
      debugPrint('[WeatherService] fetchAllAlerts error: $e');
      rethrow;
    }
  }

  static Future<List<DisasterAlert>> fetchEarthquakes() async {
    try {
      final data = await _dataset('E-A0015-001');
      final records = data['records']?['Earthquake'] as List<dynamic>? ?? [];

      return records.map<DisasterAlert>((e) {
        final info = e['EarthquakeInfo'] ?? {};
        final epicenter = info['Epicenter'] ?? {};
        final mag = info['EarthquakeMagnitude']?['MagnitudeValue'];
        final depth = info['FocalDepth'];
        final loc = epicenter['Location']?.toString() ?? '未知地點';

        DateTime time;
        try {
          time = _cwaTime(info['OriginTime']);
        } catch (_) {
          throw const FormatException('WEATHER_TIME_INVALID');
        }

        final magVal = _toDouble(mag);

        String severity = '輕度';
        if (magVal >= 6.0) {
          severity = '重度';
        } else if (magVal >= 5.0) {
          severity = '中度';
        }

        return DisasterAlert(
          id: e['EarthquakeNo']?.toString() ??
              'EQ_${time.millisecondsSinceEpoch}',
          type: DisasterType.earthquake,
          title: '地震速報 M${magVal.toStringAsFixed(1)}',
          description: '震源深度 ${depth ?? '--'} km，$loc',
          location: loc,
          time: time,
          severity: severity,
          raw: Map<String, dynamic>.from(e),
        );
      }).toList();
    } catch (e) {
      debugPrint('[WeatherService] 地震 error: $e');
      rethrow;
    }
  }

  static Future<List<DisasterAlert>> fetchHeavyRain() async {
    try {
      final data = await _dataset('W-C0033-001');
      final records = data['records'];

      final List<dynamic> locations =
          records?['location'] ?? records?['Location'] ?? [];

      final List<DisasterAlert> alerts = [];

      for (final loc in locations) {
        final locationName = loc['locationName']?.toString() ??
            loc['LocationName']?.toString() ??
            '未知地區';

        final hazardsRaw = loc['hazardConditions']?['hazards'] ??
            loc['hazardConditions']?['hazard'] ??
            loc['HazardConditions']?['Hazards'];

        final List<dynamic> hazards = [];

        if (hazardsRaw is List) {
          hazards.addAll(hazardsRaw);
        } else if (hazardsRaw is Map) {
          final h = hazardsRaw['hazard'];
          if (h is List) {
            hazards.addAll(h);
          } else if (h != null) {
            hazards.add(h);
          }
        }

        for (final h in hazards) {
          final info = h['info'] ?? h['hazard']?['info'] ?? {};
          final phenomena = info['phenomena']?.toString() ?? '';
          final significance = info['significance']?.toString() ?? '';

          if (phenomena.isEmpty && significance.isEmpty) continue;

          DateTime time;
          try {
            time = _cwaTime(
              h['validTime']?['startTime']?.toString() ??
                  h['validTime']?['startCondition']?['startTime']?.toString() ??
                  '',
            );
          } catch (_) {
            throw const FormatException('WEATHER_TIME_INVALID');
          }

          final title = '$phenomena $significance'.trim();

          alerts.add(
            DisasterAlert(
              id: 'RAIN_${locationName}_${title}_${time.millisecondsSinceEpoch}',
              type: DisasterType.rain,
              title: title.isEmpty ? '豪大雨特報' : title,
              description: '$locationName 發布豪大雨相關特報',
              location: locationName,
              time: time,
              severity: _rainSeverity(title),
              raw: h is Map ? Map<String, dynamic>.from(h) : {},
            ),
          );
        }
      }

      return alerts;
    } catch (e) {
      debugPrint('[WeatherService] 豪雨 error: $e');
      rethrow;
    }
  }

  static Future<List<DisasterAlert>> fetchTyphoons() async {
    try {
      final data = await _dataset('W-C0034-005');

      final container = data['records']?['TropicalCyclones'] ??
          data['records']?['tropicalCyclones'];
      final records = (container?['TropicalCyclone'] ??
          container?['tropicalCyclone'] ??
          []) as List<dynamic>;

      return records.map<DisasterAlert>((t) {
        final name = t['CwaTyphoonName']?.toString() ??
            t['cwaTyphoonName']?.toString() ??
            t['TyphoonName']?.toString() ??
            t['typhoonName']?.toString() ??
            '熱帶氣旋';
        final fixes = (t['AnalysisData']?['Fix'] ??
            t['analysisData']?['fix'] ??
            t['fix'] ??
            []) as List<dynamic>;
        // Use observed analysis times, never future forecast positions.
        final times =
            fixes.map((f) => _cwaTime(f['DateTime'] ?? f['fixTime'])).toList();
        if (times.isEmpty) {
          throw const FormatException('WEATHER_TIME_INVALID');
        }
        final time = times.reduce((a, b) => a.isAfter(b) ? a : b);
        return DisasterAlert(
          id: '${t['Year'] ?? t['year'] ?? time.year}_${t['CwaTyNo'] ?? t['cwaTyNo'] ?? t['typhoonNo'] ?? name}',
          type: DisasterType.typhoon,
          title: '$name 熱帶氣旋資料',
          description: '氣象署來源分析資料，請核對資料時間；此資料不等同已發布颱風警報。',
          location: '西北太平洋及南海',
          time: time,
          severity: '資料',
          raw: Map<String, dynamic>.from(t),
        );
      }).toList();
    } catch (e) {
      debugPrint('[WeatherService] 颱風 error: $e');
      rethrow;
    }
  }

  // CWA unzoned civil times are Taiwan UTC+08:00, independent of browser locale.
  static DateTime _cwaTime(Object? value) {
    var text = value?.toString().trim() ?? '';
    if (text.isEmpty) throw const FormatException('WEATHER_TIME_INVALID');
    if (!RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false)
        .hasMatch(text)) {
      text += '+08:00';
    }
    return DateTime.tryParse(text)?.toUtc() ??
        (throw const FormatException('WEATHER_TIME_INVALID'));
  }

  static String _rainSeverity(String text) {
    if (text.contains('超大豪雨') || text.contains('大豪雨') || text.contains('豪雨')) {
      return '重度';
    }

    if (text.contains('大雨') || text.contains('強風')) {
      return '中度';
    }

    return '輕度';
  }

  static double _toDouble(dynamic v) {
    if (v == null) return 0.0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0.0;
  }
}
