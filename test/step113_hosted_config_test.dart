import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_disaster_app/core/hosted_admin_config.dart';

void main() {
  void validate(
          {String mode = 'production-readonly',
          String project = 'bitchat-android-disaster-app',
          String database = '(default)',
          String api = 'https://api.example.invalid',
          String web = 'https://admin.example.invalid',
          String base = 'https://api.example.invalid/api',
          String location = 'https://admin.example.invalid'}) =>
      HostedAdminConfig.validateValues(
          mode: mode,
          project: project,
          database: database,
          base: base,
          apiOrigin: api,
          webOrigin: web,
          location: Uri.parse(location));
  test('explicit HTTPS API and approved same-origin rewrite', () {
    validate();
    validate(api: 'https://admin.example.invalid', base: '/api');
    validate(mode: 'staging', project: 'hucares-staging');
  });
  test('no local endpoint or unknown/cross-project/profile fallback', () {
    for (final url in [
      'http://127.0.0.1:8086',
      'http://api.example.invalid',
      'https://evil.example.invalid',
      'https://api.example.invalid/other',
      'https://u:p@api.example.invalid/api',
      'https://api.example.invalid/api?q=x'
    ]) {
      expect(() => validate(base: url), throwsFormatException);
    }
    expect(() => validate(project: 'hucares-staging'), throwsFormatException);
    expect(() => validate(database: 'puli-demo'), throwsFormatException);
    expect(() => validate(mode: ''), throwsFormatException);
    expect(() => validate(api: 'https://127.0.0.1', base: 'https://127.0.0.1'),
        throwsFormatException);
  });
  test('relative API requires approved browser origin, never local preview',
      () {
    expect(() => validate(base: '/api'), throwsFormatException);
    expect(
        () => validate(
            base: '/api',
            api: 'https://admin.example.invalid',
            location: 'http://127.0.0.1:8094'),
        throwsFormatException);
  });
}
