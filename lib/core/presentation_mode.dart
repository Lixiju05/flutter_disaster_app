import 'package:flutter/foundation.dart';
import 'api_config.dart';
import 'hosted_admin_config.dart';

/// Presentation only. Never changes persistent IDs, packets, state, or security checks.
class PresentationMode {
  static const requested =
      bool.fromEnvironment('ADMIN_PRESENTATION', defaultValue: false);
  static bool permits(
          {required bool requested,
          required Uri page,
          required Uri api,
          required String project,
          bool cloud = false}) =>
      requested &&
      !cloud &&
      project == 'demo-hucares-sos' &&
      page.scheme == 'http' &&
      page.host == '127.0.0.1' &&
      page.port == 8094 &&
      api.scheme == 'http' &&
      api.host == '127.0.0.1' &&
      api.port == 8089 &&
      api.path.isEmpty &&
      !api.hasQuery &&
      !api.hasFragment;
  static bool get enabled =>
      kIsWeb &&
      permits(
          requested: requested,
          page: Uri.base,
          api: Uri.parse(ApiConfig.baseUrl),
          project: const String.fromEnvironment('ADMIN_FIREBASE_PROJECT',
              defaultValue: 'demo-hucares-sos'),
          cloud: HostedAdminConfig.enabled ||
              ApiConfig.staging ||
              ApiConfig.liveReadonly);
  static String display(Object? value) =>
      enabled ? noticeLabel(value?.toString() ?? '') : value?.toString() ?? '';

  /// Hide known fixture captions only; original signed content remains inspectable.
  static String noticeLabel(String value) {
    final text = label(value)
        .replaceFirst(RegExp(r'^(?:埔里)?總審合成(?:到期通知|公告|更正|個別通知|展示)：\s*'), '')
        .replaceFirst(RegExp(r'^(?:僅用於顯示過期狀態。|此紀錄用於撤回示範。)$'), '')
        .trim();
    return text.isEmpty && value.isNotEmpty ? '通知內容' : text;
  }

  static String label(String value) => value
      .replaceAll(RegExp(r'[（(](合成|測試|示意)[）)]'), '')
      .replaceFirst(RegExp(r'^(合成示例：|本機合成案例，|本機合成驗收：|總審瀏覽器合成展示：|合成緊急聯絡人$)'),
          value == '合成緊急聯絡人' ? '緊急聯絡人' : '')
      .replaceFirst(RegExp(r'^展示(?=飲水$)'), '')
      .replaceFirst(RegExp(r'^離線展示居民$'), '離線居民')
      .replaceFirst(RegExp(r'^總審(?=健康居民$|求救居民$)'), '')
      .trim();
  static const _labels = {
    'name',
    'userName',
    'displayName',
    'itemName',
    'phone',
    'address',
    'area',
    'emergencyContactName',
    'emergencyContactPhone',
    'emergencyContactRelation',
    'medicalInfo',
    'description',
    'note',
    'notes'
  };
  static const _opaque = {
    'raw',
    'wire',
    'packet',
    'proof',
    'encoded',
    'payload',
    'signedPayload',
    'packetBytes',
    'content',
    'body',
    'title'
  };
  static final Map<String, Set<String>> _names = {};
  static void reset() => _names.clear();

  /// Translate only a unique, previously read source name, never guess among users.
  static Map<String, dynamic> request(Map<String, dynamic> body,
      {required bool enabled}) {
    if (!enabled ||
        body['type'] != 'searchFirebaseUsers' ||
        body['searchField'] != 'name') return body;
    final names = _names[body['keyword']];
    return names?.length == 1 ? {...body, 'keyword': names!.single} : body;
  }

  static Object? response(Object? value, {required bool enabled}) {
    if (!enabled) return value;
    if (value is List)
      return value.map((v) => response(v, enabled: true)).toList();
    if (value is Map) {
      if (value['uid'] is String &&
          value['name'] is String &&
          _names.length < 2000) {
        final raw = value['name'] as String;
        (_names[label(raw)] ??= <String>{}).add(raw);
      }
      return <String, dynamic>{
        for (final e in value.entries)
          e.key as String: _opaque.contains(e.key)
              ? e.value
              : _labels.contains(e.key) && e.value is String
                  ? label(e.value as String)
                  : response(e.value, enabled: true)
      };
    }
    return value;
  }
}
