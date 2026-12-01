import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/core/hosted_capability.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart'
    show AdminApiSession;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

Map<String, dynamic> capability() => {
      'projectId': 'hucares-staging',
      'databaseId': '(default)',
      'runId': HostedCapability.approvedRun,
      'adminUid': 'synthetic-admin',
      'expiresAt': DateTime.now()
          .toUtc()
          .add(const Duration(hours: 1))
          .toIso8601String(),
      'modules': ['sos', 'health', 'supply', 'mesh', 'notice'],
      'noticeIds': ['abc0123456789def', 'def0123456789abc'],
      'slots': [
        for (final id in [
          '12345678-1234-4321-8765-123456789abc',
          '12345678-1234-4321-8765-123456789abd'
        ])
          {
            'id': id,
            'type': 'issueInventory',
            'target': {'itemId': 'synthetic-item'}
          }
      ]
    };
void main() {
  group('controlled Hosted profile', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      HostedCapability.clear();
      AdminApiSession.token = null;
    });
    test('Hosted starts closed; backend capability and exact identity required',
        () {
      expect(ApiConfig.businessWritesDisabled, true);
      expect(ApiConfig.noticeWritesDisabled, true);
      expect(() => HostedCapability.install(capability(), 'wrong'),
          throwsFormatException);
      HostedCapability.install(capability(), 'synthetic-admin');
      expect(ApiConfig.businessWritesDisabled, false);
      expect(ApiConfig.noticeWritesDisabled, false);
    });
    test('exact target, finite slots and idempotency mapping', () {
      HostedCapability.install(capability(), 'synthetic-admin');
      final input = {
        'type': 'issueInventory',
        'itemId': 'synthetic-item',
        'clientRequestId': 'ui-nonce-1'
      };
      final first = HostedCapability.operation(input);
      expect(HostedCapability.operation(input), first);
      expect(
          () => HostedCapability.operation(
              {...input, 'itemId': 'unapproved', 'clientRequestId': 'other'}),
          throwsFormatException);
      expect(
          HostedCapability.operation(
              {...input, 'clientRequestId': 'ui-nonce-2'})['clientRequestId'],
          isNot(first['clientRequestId']));
      expect(
          () => HostedCapability.operation(
              {...input, 'clientRequestId': 'ui-nonce-3'}),
          throwsFormatException);
    });
    test('expired capability disables both transports', () {
      final c = capability()
        ..['expiresAt'] = DateTime.now()
            .toUtc()
            .subtract(const Duration(seconds: 1))
            .toIso8601String();
      expect(() => HostedCapability.install(c, 'synthetic-admin'),
          throwsFormatException);
      expect(ApiConfig.businessWritesDisabled, true);
      expect(ApiConfig.noticeWritesDisabled, true);
    });
    test('business request carries user bearer, approved slot and scope header',
        () async {
      HostedCapability.install(capability(), 'synthetic-admin');
      AdminApiSession.token = 'synthetic-user-id-token';
      final session = AdminSession(
          client: MockClient((_) async => http.Response('{}', 500)))
        ..uid = 'synthetic-admin';
      final api = AdminApiClient(
          session: session,
          client: MockClient((r) async {
            expect(
                r.headers['Authorization'], 'Bearer synthetic-user-id-token');
            expect(r.headers['X-HuCARES-Capability'],
                HostedCapability.approvedRun);
            expect(jsonDecode(r.body)['clientRequestId'],
                '12345678-1234-4321-8765-123456789abc');
            return http.Response('{"success":true,"data":{}}', 200);
          }));
      await api.post({
        'type': 'issueInventory',
        'itemId': 'synthetic-item',
        'clientRequestId': 'ui-operation',
        'qty': 1
      });
      await session.logout();
      expect(HostedCapability.active, false);
    });
    test(
        'Hosted Notice forwards only public signed commit via original user session',
        () async {
      HostedCapability.install(capability(), 'synthetic-admin');
      AdminApiSession.token = 'synthetic-user-id-token';
      var sent = 0;
      final old = AdminApiClient.shared;
      AdminApiClient.shared = AdminApiClient(client: MockClient((r) async {
        sent++;
        expect(jsonDecode(r.body)['type'], 'commitHostedNotice');
        expect(r.headers['Authorization'], 'Bearer synthetic-user-id-token');
        return http.Response(
            '{"success":true,"data":{"commitTime":"synthetic"}}', 200);
      }));
      try {
        final result = await NoticeRepository()
            .request('POST', ':commit', body: {'writes': []});
        expect(result['commitTime'], 'synthetic');
        expect(sent, 1);
      } finally {
        AdminApiClient.shared = old;
      }
    });
    test(
        'revoked capability closes subsequent writes while preserving authenticated reads',
        () async {
      HostedCapability.install(capability(), 'synthetic-admin');
      AdminApiSession.token = 'synthetic-user-id-token';
      var mutations = 0;
      final api = AdminApiClient(client: MockClient((r) async {
        if (jsonDecode(r.body)['type'] == 'getFirebaseUsers')
          return http.Response('{"success":true,"data":[]}', 200);
        mutations++;
        return http.Response(
            '{"success":false,"code":"STAGING_CAPABILITY_REVOKED"}', 403);
      }));
      final command = {
        'type': 'issueInventory',
        'itemId': 'synthetic-item',
        'clientRequestId': 'revocation-test',
        'qty': 1
      };
      await expectLater(api.post(command), throwsA(isA<AdminApiError>()));
      expect(HostedCapability.active, false);
      await expectLater(api.post({...command, 'clientRequestId': 'another'}),
          throwsA(isA<AdminApiError>()));
      expect(mutations, 1);
      expect(
          (await api.post({'type': 'getFirebaseUsers', 'limit': 1}))['success'],
          true);
    });
    test(
        'Notice message IDs are finite; batch identifiers need no extra capability',
        () {
      HostedCapability.install(capability(), 'synthetic-admin');
      expect(HostedCapability.noticeId(), 'abc0123456789def');
      expect(HostedCapability.noticeId(), 'def0123456789abc');
      expect(() => HostedCapability.noticeId(), throwsFormatException);
    });
  },
      skip: !HostedCapability.profile
          ? 'Requires explicit controlled Hosted profile; run the dedicated matrix.'
          : false);
}
