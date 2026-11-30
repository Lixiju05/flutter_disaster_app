import 'hosted_admin_config.dart';

/// UI affordance only. The deployment independently authorizes every write.
/// Never persisted; logging out clears all capability/idempotency references.
class HostedCapability {
  static const requested = bool.fromEnvironment('ADMIN_CONTROLLED_STAGING');
  static const approvedRun = String.fromEnvironment('ADMIN_CONTROLLED_RUN');
  static bool get profile =>
      requested &&
      HostedAdminConfig.enabled &&
      HostedAdminConfig.mode == 'staging' &&
      HostedAdminConfig.project == 'hucares-staging' &&
      HostedAdminConfig.database == '(default)' &&
      RegExp(r'^stg115bp-\d{8}-[a-f0-9]{10}$').hasMatch(approvedRun);
  static bool get productionProfile =>
      HostedAdminConfig.enabled &&
      HostedAdminConfig.mode == 'production-readwrite' &&
      HostedAdminConfig.project == 'bitchat-android-disaster-app' &&
      HostedAdminConfig.database == '(default)' &&
      !requested;
  static bool get enabled => profile || productionProfile;
  static Map<String, dynamic>? _value;
  static final Map<String, String> _operations = {};
  static final Set<String> _taken = {};
  static final Set<String> _noticeTaken = {};
  static void clear() {
    _value = null;
    _operations.clear();
    _taken.clear();
    _noticeTaken.clear();
  }

  static bool get active =>
      enabled &&
      _value != null &&
      DateTime.now().toUtc().isBefore(
          DateTime.tryParse('${_value!['expiresAt']}') ?? DateTime(1970));
  static bool module(String name) =>
      active && (_value!['modules'] as List).contains(name);
  static void install(Map<String, dynamic> data, String uid) {
    clear();
    if (productionProfile) {
      final expiry = DateTime.tryParse('${data['expiresAt']}');
      final modules = data['modules'];
      if (data['authority'] != 'production-business-v1' ||
          data['projectId'] != HostedAdminConfig.project ||
          data['databaseId'] != HostedAdminConfig.database ||
          data['adminUid'] != uid ||
          data['readOnly'] != false ||
          data['noticePublishing'] != false ||
          expiry == null ||
          !DateTime.now().toUtc().isBefore(expiry) ||
          expiry.difference(DateTime.now().toUtc()) > const Duration(days: 7) ||
          !RegExp(r'^prod-[a-z0-9-]{8,64}$')
              .hasMatch('${data['approvalId']}') ||
          modules is! List ||
          modules.isEmpty ||
          modules
              .any((m) => !{'sos', 'health', 'supply', 'mesh'}.contains(m))) {
        throw const FormatException('HOSTED_PRODUCTION_CAPABILITY_INVALID');
      }
      _value =
          Map.unmodifiable({...data, 'modules': List.unmodifiable(modules)});
      return;
    }
    if (!profile ||
        data['projectId'] != 'hucares-staging' ||
        data['databaseId'] != '(default)' ||
        data['runId'] != approvedRun ||
        data['adminUid'] != uid ||
        data['slots'] is! List ||
        data['noticeIds'] is! List ||
        data['modules'] is! List ||
        (data['slots'] as List).length > 64 ||
        (data['noticeIds'] as List).length > 24 ||
        DateTime.tryParse('${data['expiresAt']}') == null)
      throw const FormatException('HOSTED_CAPABILITY_INVALID');
    _value = data;
    if (!active) {
      clear();
      throw const FormatException('HOSTED_CAPABILITY_EXPIRED');
    }
  }

  static Map<String, dynamic> operation(Map<String, dynamic> input) {
    if (!active) throw const FormatException('HOSTED_CAPABILITY_REQUIRED');
    final original = input['clientRequestId'];
    if (original is! String)
      throw const FormatException('HOSTED_OPERATION_ID_REQUIRED');
    if (productionProfile) {
      if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(original)) {
        throw const FormatException('HOSTED_OPERATION_ID_REQUIRED');
      }
      return Map<String, dynamic>.from(input);
    }
    final key = '${input['type']}:$original';
    var selected = _operations[key];
    if (selected == null) {
      final slots = (_value!['slots'] as List).cast<Map>();
      final available = slots.where((s) =>
          s['type'] == input['type'] &&
          !_taken.contains(s['id']) &&
          (s['target'] as Map).entries.every((e) => input[e.key] == e.value));
      if (available.isEmpty)
        throw const FormatException('HOSTED_OPERATION_SCOPE_EXHAUSTED');
      selected = available.first['id'] as String;
      _operations[key] = selected;
      _taken.add(selected);
    }
    return {...input, 'clientRequestId': selected};
  }

  static String noticeId() {
    if (!module('notice'))
      throw const FormatException('HOSTED_NOTICE_CAPABILITY_REQUIRED');
    final available = (_value!['noticeIds'] as List)
        .cast<String>()
        .where((id) => !_noticeTaken.contains(id));
    if (available.isEmpty)
      throw const FormatException('HOSTED_NOTICE_SCOPE_EXHAUSTED');
    final id = available.first;
    _noticeTaken.add(id);
    return id;
  }
}
