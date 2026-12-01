import 'production_notice_capability.dart';
import 'hosted_capability.dart';
import 'hosted_admin_config.dart';

/// 後端 API 網址統一在這裡管理
///
/// ngrok 網址換了只要改這一行。
/// 也可以不改程式碼，啟動時用參數指定，例如連本機後端：
///   flutter run -d chrome --dart-define=API_BASE_URL=http://localhost:8080
class ApiConfig {
  static const staging =
      bool.fromEnvironment('ADMIN_STAGING', defaultValue: false) ||
          HostedAdminConfig.mode == 'staging';

  // Independent capability; setting it never grants backend/cloud permission.
  static const stagingNoticePublicKey = String.fromEnvironment(
      'ADMIN_STAGING_NOTICE_PUBLIC_KEY',
      defaultValue: '');
  static const stagingAcceptanceRun =
      String.fromEnvironment('ADMIN_STAGING_ACCEPTANCE_RUN', defaultValue: '');
  static final stagingNoticeAcceptance = staging &&
      stagingBusinessWrites &&
      RegExp(r'^stg112d-[0-9]{8}-[a-f0-9]{10}$').hasMatch(stagingAcceptanceRun);
  static bool get noticeWritesDisabled => (HostedAdminConfig.enabled
      ? !(HostedCapability.module('notice') ||
          ProductionNoticeCapability.active)
      : liveReadonly || (staging && !stagingNoticeAcceptance));
  static const stagingBusinessWrites =
      bool.fromEnvironment('ADMIN_STAGING_WRITES', defaultValue: false);
  static bool get businessWritesDisabled => HostedAdminConfig.enabled
      ? !HostedCapability.active
      : liveReadonly || (staging && !stagingBusinessWrites);

  // Source selection is independent of whether management writes are authorized.
  static bool get productionSources =>
      liveReadonly ||
      (HostedAdminConfig.enabled &&
          HostedAdminConfig.mode.startsWith('production-'));

  static const liveReadonly =
      bool.fromEnvironment('ADMIN_LIVE_READONLY', defaultValue: false) ||
          HostedAdminConfig.mode == 'production-readonly';

  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8086',
  );
}
