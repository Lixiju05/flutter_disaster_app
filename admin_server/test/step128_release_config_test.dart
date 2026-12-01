import 'package:test/test.dart';
import 'package:admin_server/deployment/deployment_config.dart';
import 'step113_deployment_config_test.dart' show cloudEnv;
import 'production_write_policy_test.dart' show config;

void main() {
  test(
    'canonical SOS writes may stay disabled while Android health/Mesh modules remain configured',
    () {
      final c = DeploymentConfig.load({
        ...cloudEnv(),
        ...config(),
        'DEPLOYMENT_PRODUCTION_UNTIL': DateTime.now()
            .toUtc()
            .add(const Duration(hours: 1))
            .toIso8601String(),
        'DEPLOYMENT_SOS_WRITES': 'false',
        'DEPLOYMENT_HEALTH_WRITES': 'true',
        'DEPLOYMENT_SUPPLY_WRITES': 'true',
        'DEPLOYMENT_PRODUCTION_NOTICE_ENABLED': 'false',
      });
      expect(c.production, true);
      expect(c.sosWrites, false);
      expect(c.healthWrites, true);
      expect(c.supplyWrites, true);
      expect(c.noticePolicy, null);
      expect(c.project, 'bitchat-android-disaster-app');
      expect(c.database, '(default)');
    },
  );
}
