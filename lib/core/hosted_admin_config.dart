/// Explicit hosted build profile. No Auth Emulator or localhost fallback.
class HostedAdminConfig {
  static const mode =
      String.fromEnvironment('ADMIN_DEPLOYMENT_MODE', defaultValue: '');
  static const enabled = mode != '';
  static const project =
      String.fromEnvironment('ADMIN_FIREBASE_PROJECT', defaultValue: '');
  static const database =
      String.fromEnvironment('ADMIN_FIREBASE_DATABASE', defaultValue: '');
  static const apiOrigin =
      String.fromEnvironment('ADMIN_API_ORIGIN', defaultValue: '');
  static const webOrigin =
      String.fromEnvironment('ADMIN_WEB_ORIGIN', defaultValue: '');
  static void validate(String base, {Uri? location}) {
    const legacyStage = bool.fromEnvironment('ADMIN_STAGING');
    const legacyLive = bool.fromEnvironment('ADMIN_LIVE_READONLY');
    const legacyWrites = bool.fromEnvironment('ADMIN_STAGING_WRITES');
    const legacyRun = String.fromEnvironment('ADMIN_STAGING_ACCEPTANCE_RUN');
    if ((legacyStage && mode != 'staging') ||
        (legacyLive && mode != 'production-readonly') ||
        legacyWrites ||
        legacyRun.isNotEmpty) {
      throw const FormatException('DEPLOYMENT_LEGACY_PROFILE_CONFLICT');
    }
    validateValues(
        mode: mode,
        project: project,
        database: database,
        base: base,
        apiOrigin: apiOrigin,
        webOrigin: webOrigin,
        location: location ?? Uri.base);
  }

  static void validateValues(
      {required String mode,
      required String project,
      required String database,
      required String base,
      required String apiOrigin,
      required String webOrigin,
      required Uri location}) {
    bool origin(String value) {
      final u = Uri.tryParse(value);
      return u != null &&
          u.scheme == 'https' &&
          u.userInfo.isEmpty &&
          !u.hasQuery &&
          !u.hasFragment &&
          u.path.isEmpty &&
          u.host.contains('.') &&
          !RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(u.host) &&
          !{'localhost', '127.0.0.1', '0.0.0.0'}.contains(u.host) &&
          u.origin == value;
    }

    if (!{'staging', 'production-readonly', 'production-readwrite'}
            .contains(mode) ||
        project !=
            (mode == 'staging'
                ? 'hucares-staging'
                : 'bitchat-android-disaster-app') ||
        database != '(default)' ||
        !origin(apiOrigin) ||
        !origin(webOrigin))
      throw const FormatException('DEPLOYMENT_WEB_CONFIGURATION_REQUIRED');
    if (base == '/api') {
      if (apiOrigin != webOrigin ||
          location.scheme != 'https' ||
          location.origin != webOrigin)
        throw const FormatException('DEPLOYMENT_WEB_ORIGIN_REJECTED');
    } else {
      final u = Uri.tryParse(base);
      if (u == null ||
          u.scheme != 'https' ||
          u.origin != apiOrigin ||
          u.userInfo.isNotEmpty ||
          u.hasQuery ||
          u.hasFragment ||
          !{'', '/', '/api', '/api/'}.contains(u.path))
        throw const FormatException('DEPLOYMENT_API_ENDPOINT_REJECTED');
    }
  }
}
