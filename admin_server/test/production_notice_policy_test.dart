import 'dart:convert';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/deployment/production_notice_policy.dart';
import 'step113_deployment_config_test.dart' as deployment;
import 'package:admin_server/deployment/deployment_config.dart';

final now = DateTime.utc(2026, 12, 1);
Map<String, String> env() => {
  ...deployment.cloudEnv(),
  'DEPLOYMENT_PRODUCTION_NOTICE_ENABLED': 'true',
  'DEPLOYMENT_NOTICE_APPROVAL': 'prod-notice-localtest',
  'DEPLOYMENT_NOTICE_UNTIL': now
      .add(const Duration(hours: 1))
      .toIso8601String(),
};
void main() {
  for (final field in [
    'FIREBASE_PROJECT_ID',
    'FIREBASE_DATABASE_ID',
    'FIREBASE_ADMIN_ROLE_COLLECTION',
    'DEPLOYMENT_CREDENTIAL_MODE',
    'DEPLOYMENT_PRODUCTION_NOTICE_ENABLED',
  ]) {
    test('reject wrong $field', () {
      expect(
        () => ProductionNoticePolicy.load({
          ...env(),
          field: 'wrong',
        }, clock: () => now),
        throwsFormatException,
      );
    });
  }
  test('notice configuration is independent of business Writer', () {
    final e = env();
    e['DEPLOYMENT_NOTICE_UNTIL'] = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 1))
        .toIso8601String();
    final c = DeploymentConfig.load(e);
    expect(c.writes, false);
    expect(c.noticePolicy, isNotNull);
    expect(c.productionPolicy, isNull);
  });
  for (final condition in [
    'enabled',
    'disabled',
    'expired',
    'wrong-approval',
    'missing',
    'unavailable',
  ]) {
    test('gate $condition read only and fail closed', () async {
      final p = ProductionNoticePolicy.load(env(), clock: () => now);
      final client = MockClient((r) async {
        expect(r.method, 'GET');
        expect(
          r.url.toString(),
          'https://firestore.googleapis.com/v1/${ProductionNoticePolicy.gate}',
        );
        if (condition == 'missing') return http.Response('{}', 404);
        if (condition == 'unavailable') throw http.ClientException('synthetic');
        return http.Response(
          jsonEncode({
            'name': ProductionNoticePolicy.gate,
            'fields': {
              'enabled': {'booleanValue': condition != 'disabled'},
              'schemaVersion': {'integerValue': '1'},
              'approvalId': {
                'stringValue': condition == 'wrong-approval'
                    ? 'prod-notice-other'
                    : 'prod-notice-localtest',
              },
              'expiresAt': {
                'timestampValue':
                    (condition == 'expired'
                            ? now.subtract(const Duration(seconds: 1))
                            : now.add(const Duration(hours: 1)))
                        .toIso8601String(),
              },
            },
          }),
          200,
        );
      });
      final cap = await p.capability(client, 'admin');
      expect(cap['enabled'], condition == 'enabled');
      expect(cap['transport'], 'firebase-user-rules');
      expect(cap['adminUid'], 'admin');
      client.close();
    });
  }

  test(
    'expired notice configuration disables notices without taking Reader/business startup down',
    () async {
      final e = {
        ...env(),
        'DEPLOYMENT_NOTICE_UNTIL': DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 1))
            .toIso8601String(),
      };
      final c = DeploymentConfig.load(e);
      expect(c.writes, false);
      expect(c.noticePolicy, isNotNull);
      final reader = MockClient(
        (_) async =>
            throw StateError('expired approval must not read or write'),
      );
      expect(
        (await c.noticePolicy!.capability(reader, 'admin'))['enabled'],
        false,
      );
      reader.close();
    },
  );
}
