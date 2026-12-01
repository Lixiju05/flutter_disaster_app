import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart'
    show NoticeError, noticeEd, noticeId, NoticeSigningKey, newNoticeId;
import 'dart:convert';
import 'dart:io';
import 'step112c_notice_rules_test.dart' as local;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/production_notice_capability.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/core/hosted_capability.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';

Map<String, dynamic> cap() => {
      'authority': 'production-notice-v1',
      'projectId': 'bitchat-android-disaster-app',
      'databaseId': '(default)',
      'adminUid': 'admin',
      'enabled': true,
      'approvalId': 'prod-notice-localtest',
      'expiresAt': DateTime.now()
          .toUtc()
          .add(const Duration(hours: 1))
          .toIso8601String(),
      'transport': 'firebase-user-rules',
      'keyId': 1,
      'maxMessages': 2,
      'maxDevicesPerMessage': 5
    };

class HostedLocalNoticeRepo extends NoticeRepository {
  final String demo, public;
  HostedLocalNoticeRepo(this.demo, this.public)
      : super(
            live: true,
            verifyAdmin: () async {},
            uidProvider: () => 'admin',
            tokenProvider: () => local.userToken(demo, 'admin'),
            productionCapabilityProvider: () async => cap());
  @override
  String get database => 'projects/$demo/databases/(default)';
  @override
  String get base => 'http://127.0.0.1:9099/v1/$database/documents';
  @override
  Map<int, String> get publicKeys => {1: public};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(ProductionNoticeCapability.clear);
  if (!ProductionNoticeCapability.profile) {
    test('notice is disabled in normal Reader build', () {
      expect(ProductionNoticeCapability.active, false);
    });
    return;
  }
  test('notice enabled while business Writer remains disabled', () {
    HostedCapability.clear();
    ProductionNoticeCapability.install(cap(), 'admin');
    expect(ApiConfig.noticeWritesDisabled, false);
    expect(ApiConfig.businessWritesDisabled, true);
    ProductionNoticeCapability.clear();
    expect(ApiConfig.noticeWritesDisabled, true);
  });
  for (final key in [
    'authority',
    'projectId',
    'databaseId',
    'adminUid',
    'transport',
    'keyId',
    'maxMessages',
    'maxDevicesPerMessage',
    'approvalId',
    'expiresAt'
  ]) {
    test('reject foreign or malformed $key', () {
      expect(
          () => ProductionNoticeCapability.install(
              {...cap(), key: 'invalid'}, 'admin'),
          throwsFormatException);
      expect(ProductionNoticeCapability.active, false);
    });
  }
  test(
      'commit uses user Token directly; fresh disabled gate prevents another send',
      () async {
    var enabled = true, sent = 0;
    final repo = NoticeRepository(
        live: true,
        uidProvider: () => 'admin',
        tokenProvider: () => 'synthetic-firebase-id-token',
        productionCapabilityProvider: () async =>
            {...cap(), 'enabled': enabled},
        client: MockClient((r) async {
          sent++;
          expect(r.url.host, 'firestore.googleapis.com');
          expect(r.url.path,
              '/v1/projects/bitchat-android-disaster-app/databases/(default)/documents:commit');
          expect(
              r.headers['Authorization'], 'Bearer synthetic-firebase-id-token');
          expect(jsonDecode(r.body), {'writes': []});
          return http.Response('{"writeResults":[]}', 200);
        }));
    await repo.request('POST', ':commit', body: {'writes': []});
    expect(sent, 1);
    enabled = false;
    await expectLater(repo.request('POST', ':commit', body: {'writes': []}),
        throwsA(isA<NoticeError>()));
    expect(sent, 1);
    expect(ProductionNoticeCapability.active, false);
    repo.close();
  });
  test('capability outage clears cached approval', () async {
    ProductionNoticeCapability.install(cap(), 'admin');
    final repo = NoticeRepository(
        uidProvider: () => 'admin',
        productionCapabilityProvider: () async =>
            throw StateError('local synthetic outage'),
        client: MockClient((_) async => throw StateError('must not send')));
    await expectLater(
        repo.refreshProductionNoticeCapability(), throwsStateError);
    expect(ProductionNoticeCapability.active, false);
    repo.close();
  });

  test('disabled notice gate does not block history/admin authorization',
      () async {
    final repo = NoticeRepository(
        live: true,
        uidProvider: () => 'admin',
        tokenProvider: () => 'synthetic-user-token',
        verifyAdmin: () async {},
        productionCapabilityProvider: () async => {...cap(), 'enabled': false},
        client: MockClient((r) async {
          expect(r.method, 'GET');
          return http.Response('{"fields":{}}', 200);
        }));
    await repo.authorize();
    expect(ProductionNoticeCapability.active, false);
    repo.close();
  });
  test('Rules denial after capability refresh clears the cached notice grant',
      () async {
    final repo = NoticeRepository(
        live: true,
        uidProvider: () => 'admin',
        tokenProvider: () => 'synthetic-user-token',
        productionCapabilityProvider: () async => cap(),
        client: MockClient((_) async =>
            http.Response('{"error":{"status":"PERMISSION_DENIED"}}', 403)));
    await expectLater(repo.request('POST', ':commit', body: {'writes': []}),
        throwsA(isA<NoticeError>()));
    expect(ProductionNoticeCapability.active, false);
    repo.close();
  });

  if (HostedCapability.productionProfile) {
    test(
        'revoked business gate does not prevent authenticated notice login; logout clears notice',
        () async {
      final client = MockClient((r) async {
        final b = jsonDecode(r.body);
        if (b['type'] == 'cloudAuth')
          return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'idToken': 'synthetic-id-token',
                  'refreshToken': 'synthetic-refresh',
                  'localId': 'admin',
                  'expiresIn': '3600'
                }
              }),
              200);
        if (b['type'] == 'login')
          return http.Response(
              jsonEncode({
                'success': true,
                'authSource': 'firebase',
                'token': 'synthetic-id-token',
                'adminUid': 'admin',
                'permissions': ['health.read']
              }),
              200);
        if (b['type'] == 'getDeploymentCapabilities')
          return http.Response(
              '{"success":false,"code":"PRODUCTION_WRITE_REVOKED"}', 403);
        if (b['type'] == 'getProductionNoticeCapability')
          return http.Response(
              jsonEncode({'success': true, 'data': cap()}), 200);
        throw StateError('Unexpected synthetic request');
      });
      final session = AdminSession(client: client);
      await session.login('synthetic@example.invalid', 'synthetic-test-only',
          api: AdminApiClient(client: client, session: session));
      expect(session.signedIn, true);
      expect(ApiConfig.businessWritesDisabled, true);
      expect(ApiConfig.noticeWritesDisabled, false);
      await session.logout();
      expect(ProductionNoticeCapability.active, false);
      client.close();
    });
  }

  test(
      'Hosted production path publishes synthetic pair through local user Rules; stale capability cannot bypass gate',
      () async {
    HttpOverrides.global = null;
    final demo = 'demo-hosted-${newNoticeId()}';
    final root = 'projects/$demo/databases/(default)/documents';
    final client = http.Client();
    final seed = List<int>.filled(32, 7);
    final public = noticeId(
        (await (await noticeEd.newKeyPairFromSeed(seed)).extractPublicKey())
            .bytes);
    final repo = HostedLocalNoticeRepo(demo, public);
    final key = await NoticeSigningKey.load(noticeId(seed), 1, {1: public});
    try {
      final load = await client.put(
          Uri.parse(
              'http://127.0.0.1:9099/emulator/v1/projects/$demo:securityRules'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'rules': {
              'files': [
                {
                  'name': 'firestore.rules',
                  'content': File(
                          'admin_server/docs/drafts/step126_notice.rules.candidate')
                      .readAsStringSync()
                }
              ]
            }
          }));
      expect(load.statusCode, 200);
      Map gate(bool enabled) => {
            'update': {
              'name': '$root/admin_deployment_policies/production-notice',
              'fields': {
                'enabled': {'booleanValue': enabled},
                'schemaVersion': {'integerValue': '1'},
                'approvalId': {'stringValue': 'prod-notice-localtest'},
                'expiresAt': {
                  'timestampValue': DateTime.now()
                      .toUtc()
                      .add(const Duration(hours: 2))
                      .toIso8601String()
                }
              }
            }
          };
      Future<int> owner(List<Map> writes) async =>
          (await client.post(Uri.parse('${repo.base}:commit'),
                  headers: {
                    'content-type': 'application/json',
                    'Authorization': 'Bearer owner'
                  },
                  body: jsonEncode({'writes': writes})))
              .statusCode;
      expect(
          await owner([
            {
              'update': {'name': '$root/admins/admin', 'fields': {}}
            },
            gate(true)
          ]),
          200);
      Future<List<Map<String, dynamic>>> make(String text) => composeNotices(
          repo: repo,
          key: key,
          level: 1,
          content: text,
          expiry: DateTime.now().toUtc().add(const Duration(hours: 1)),
          targeted: false,
          devices: [],
          uids: [],
          handles: [],
          publicKeys: repo.publicKeys);
      final first = await make('本機Hosted合成公告');
      await repo.publish(first);
      await repo.publish(first);
      final saved = await repo.request(
          'GET', '/admin_notice_records/${first.single['id']}');
      expect(saved, isNotNull);
      expect(await owner([gate(false)]), 200);
      final blocked = await make('本機Gate關閉拒絕');
      await expectLater(repo.publish(blocked), throwsA(isA<NoticeError>()));
      expect(
          await repo.request('GET', '/admin_notices/${blocked.single['id']}',
              missing: true),
          null);
      expect(
          await repo.request(
              'GET', '/admin_notice_records/${blocked.single['id']}',
              missing: true),
          null);
    } finally {
      key.clear();
      repo.close();
      client.close();
    }
  },
      skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
          ? 'Explicit local Emulator required'
          : false);
}
