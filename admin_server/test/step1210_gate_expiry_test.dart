import 'package:test/test.dart';
import 'package:admin_server/deployment/production_write_policy.dart';
import 'production_write_policy_test.dart' show config;

void main() {
  final until = DateTime.parse('2026-12-02T15:59:59Z');
  Map<String, dynamic> gate() => {
    'name': ProductionWritePolicy.gate,
    'fields': {
      'schemaVersion': {'integerValue': '1'},
      'enabled': {'booleanValue': true},
      'approvalId': {'stringValue': 'prod-20261201-evening'},
      'expiresAt': {'timestampValue': until.toIso8601String()},
      'writerServiceAccount': {'stringValue': ProductionWritePolicy.writer},
      'runtimeServiceAccount': {'stringValue': ProductionWritePolicy.runtime},
    },
  };
  test('approved Taipei deadline is exactly the UTC gate instant', () {
    expect(DateTime.parse('2026-12-02T23:59:59+08:00'), until);
  });
  test(
    'gate rejects at the exact expiry and never enters a write action',
    () async {
      var clock = until.subtract(const Duration(seconds: 1));
      final policy = ProductionWritePolicy.load({
        ...config(),
        'DEPLOYMENT_PRODUCTION_APPROVAL': 'prod-20261201-evening',
        'DEPLOYMENT_PRODUCTION_UNTIL': until.toIso8601String(),
      }, clock: () => clock);
      policy.validateGate(gate());
      clock = until;
      expect(
        () => policy.validateGate(gate()),
        throwsA(isA<ProductionWriteRejected>()),
      );
      var entered = false;
      expect(
        () => policy.run(
          'admin',
          {
            'type': 'issueInventory',
            'itemId': 'not-used',
            'clientRequestId': 'not-used',
          },
          () async {
            entered = true;
          },
        ),
        throwsA(isA<ProductionWriteRejected>()),
      );
      expect(entered, false);
      expect(
        () => policy.validateCommit({'writes': []}),
        throwsA(isA<ProductionWriteRejected>()),
      );
    },
  );
  test(
    'a grant beyond seven days cannot be silently extended for final review',
    () {
      expect(
        () => ProductionWritePolicy.load({
          ...config(),
          'DEPLOYMENT_PRODUCTION_APPROVAL': 'prod-20261201-evening',
          'DEPLOYMENT_PRODUCTION_UNTIL': '2026-12-09T15:59:59Z',
        }, clock: () => DateTime.utc(2026, 12, 1)),
        throwsA(isA<ProductionWriteRejected>()),
      );
    },
  );
}
