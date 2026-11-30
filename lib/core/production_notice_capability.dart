import 'hosted_admin_config.dart';

/// Memory-only UI affordance; Firestore Rules independently recheck the notice gate.
class ProductionNoticeCapability {
  static const requested = bool.fromEnvironment('ADMIN_PRODUCTION_NOTICE');
  static bool get profile =>
      requested &&
      HostedAdminConfig.enabled &&
      {'production-readonly', 'production-readwrite'}
          .contains(HostedAdminConfig.mode) &&
      HostedAdminConfig.project == 'bitchat-android-disaster-app' &&
      HostedAdminConfig.database == '(default)';
  static Map<String, dynamic>? _value;
  static void clear() => _value = null;
  static bool get active =>
      profile &&
      _value != null &&
      DateTime.now().toUtc().isBefore(DateTime.parse(_value!['expiresAt']));
  static void install(Map<String, dynamic> data, String uid) {
    clear();
    if (!profile || data['enabled'] != true) return;
    final expiry = DateTime.tryParse('${data['expiresAt']}');
    if (data['authority'] != 'production-notice-v1' ||
        data['projectId'] != HostedAdminConfig.project ||
        data['databaseId'] != '(default)' ||
        data['adminUid'] != uid ||
        uid.isEmpty ||
        data['transport'] != 'firebase-user-rules' ||
        data['keyId'] != 1 ||
        data['maxMessages'] != 2 ||
        data['maxDevicesPerMessage'] != 5 ||
        !RegExp(r'^prod-notice-[a-z0-9-]{8,64}$')
            .hasMatch('${data['approvalId']}') ||
        expiry == null ||
        !expiry.isUtc ||
        !DateTime.now().toUtc().isBefore(expiry) ||
        expiry.difference(DateTime.now().toUtc()) > const Duration(days: 7)) {
      throw const FormatException('PRODUCTION_NOTICE_CAPABILITY_REJECTED');
    }
    _value = Map.unmodifiable(data);
  }
}
