import 'dart:convert';
import 'package:http/http.dart' as http;

class GovShelterService {
  static const Map<String, String> urls = {
    // 先放一個測試，之後再補政府 JSON URL
    // '南投縣': '這裡放政府開放資料 JSON URL',
  };

  static Map<String, dynamic> normalize(Map<String, dynamic> raw) {
    double? coordinate(Object? v) => v is num
        ? v.toDouble()
        : v is String
            ? double.tryParse(v)
            : null;
    final lat = coordinate(raw['緯度'] ?? raw['latitude'] ?? raw['lat']);
    final lng = coordinate(raw['經度'] ?? raw['longitude'] ?? raw['lng']);
    final valid = lat != null &&
        lng != null &&
        lat.isFinite &&
        lng.isFinite &&
        lat.abs() <= 90 &&
        lng.abs() <= 180 &&
        !(lat == 0 && lng == 0);
    return {
      ...raw,
      'name':
          raw['建築物名稱'] ?? raw['名稱'] ?? raw['場所名稱'] ?? raw['name'] ?? '名稱未提供',
      'latitude': valid ? lat : null,
      'longitude': valid ? lng : null,
      'source': 'configured_government_data',
      'locationStatus': valid ? 'valid' : 'unknown'
    };
  }

  static Future<List<Map<String, dynamic>>> fetchShelters(String area) async {
    final url = urls[area];

    if (url == null) {
      return [];
    }

    final response =
        await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) {
      throw Exception('政府防空避難資料讀取失敗');
    }

    final decoded = jsonDecode(response.body);

    if (decoded is List) {
      return decoded.whereType<Map<String, dynamic>>().map(normalize).toList();
    }

    if (decoded is Map && decoded['data'] is List) {
      return (decoded['data'] as List)
          .whereType<Map<String, dynamic>>()
          .toList();
    }

    if (decoded is Map && decoded['result'] is List) {
      return (decoded['result'] as List)
          .whereType<Map<String, dynamic>>()
          .toList();
    }

    return [];
  }
}
