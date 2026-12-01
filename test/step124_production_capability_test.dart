import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_disaster_app/core/hosted_capability.dart';
import 'package:flutter_disaster_app/core/hosted_admin_config.dart';

Map<String, dynamic> capability() => {
      'authority': 'production-business-v1',
      'projectId': 'bitchat-android-disaster-app',
      'databaseId': '(default)',
      'adminUid': 'admin',
      'readOnly': false,
      'noticePublishing': false,
      'approvalId': 'prod-reviewed-policy',
      'expiresAt': DateTime.now()
          .toUtc()
          .add(const Duration(hours: 1))
          .toIso8601String(),
      'modules': ['sos', 'health', 'supply', 'mesh']
    };
void main() {
  tearDown(HostedCapability.clear);
  if (HostedAdminConfig.mode != 'production-readwrite') {
    test('Reader does not install a production write capability', () {
      expect(HostedCapability.productionProfile, false);
      expect(() => HostedCapability.install(capability(), 'admin'),
          throwsFormatException);
    });
    return;
  }
  test('production grant is not a staging slot manifest', () {
    HostedCapability.install(capability(), 'admin');
    expect(HostedCapability.active, true);
    expect(HostedCapability.module('notice'), false);
    final op = {
      'type': 'issueInventory',
      'clientRequestId': 'stable-retry-id',
      'itemId': 'item'
    };
    expect(HostedCapability.operation(op), op);
    expect(HostedCapability.operation(op), op);
  });
  for (final e in {
    'projectId': 'hucares-staging',
    'databaseId': 'other',
    'adminUid': 'resident',
    'authority': 'staging',
    'noticePublishing': true,
    'expiresAt': '2000-01-01T00:00:00Z'
  }.entries) {
    test('reject mismatched ${e.key}', () {
      expect(
          () => HostedCapability.install(
              {...capability(), e.key: e.value}, 'admin'),
          throwsFormatException);
      expect(HostedCapability.active, false);
    });
  }
  test('clear after logout disables capability', () {
    HostedCapability.install(capability(), 'admin');
    HostedCapability.clear();
    expect(HostedCapability.active, false);
  });
}
