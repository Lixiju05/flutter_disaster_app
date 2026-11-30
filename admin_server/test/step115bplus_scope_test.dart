import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/deployment/controlled_staging.dart';
import 'package:admin_server/deployment/deployment_config.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'step113_deployment_config_test.dart' show cloudEnv;

const run = 'stg115bp-20261130-1234567890',
    actor = 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1';
const op = '12345678-1234-4321-8765-123456789abc';
final instant = DateTime.utc(2026, 11, 30, 6);
Map<String, dynamic> scopeManifest() => {
  'schemaVersion': 1,
  'runId': run,
  'projectId': 'hucares-staging',
  'databaseId': '(default)',
  'adminUid': actor,
  'expiresAt': instant.add(const Duration(hours: 12)).toIso8601String(),
  'noticePublicKey':
      '10f835a2f82b877a2c1c705ef3c71d3640a40b4e39f6ca4197c17eaefb05a176',
  'noticeIds': ['abc0123456789def'],
  'slots': [
    {
      'id': op,
      'type': 'issueInventory',
      'target': {'itemId': '${run}_item'},
      'reads': ['supply_items/${run}_item', 'supply_operations/$op'],
      'writes': [
        {
          'path': 'supply_items/${run}_item',
          'fields': ['inventoryQty'],
          'mode': 'update',
        },
        {
          'path': 'supply_operations/$op',
          'fields': ['actorFirebaseUid', 'type', 'createdAt'],
          'mode': 'create',
        },
      ],
    },
  ],
};
Map<String, String> scopeEnv([Map<String, dynamic>? m]) {
  final b = utf8.encode(jsonEncode(m ?? scopeManifest()));
  return {
    'DEPLOYMENT_MODE': 'staging',
    'FIREBASE_PROJECT_ID': 'hucares-staging',
    'FIREBASE_DATABASE_ID': '(default)',
    'DEPLOYMENT_CONTAINER': 'true',
    'DEPLOYMENT_CREDENTIAL_MODE': 'metadata',
    'DEPLOYMENT_CONTROLLED_STAGING': 'true',
    'DEPLOYMENT_SCOPE_BASE64': base64Encode(b),
    'DEPLOYMENT_SCOPE_SHA256': sha256.convert(b).toString(),
  };
}

Map<String, dynamic> commit() => {
  'transaction': 'synthetic-tx',
  'writes': [
    {
      'update': {
        'name': '${ControlledStaging.root}/supply_items/${run}_item',
        'fields': encodeFirestoreFields({'inventoryQty': 9}),
      },
      'updateMask': {
        'fieldPaths': ['inventoryQty'],
      },
      'currentDocument': {'updateTime': '2026-11-30T05:00:00Z'},
    },
    {
      'update': {
        'name': '${ControlledStaging.root}/supply_operations/$op',
        'fields': encodeFirestoreFields({
          'actorFirebaseUid': actor,
          'type': 'issueInventory',
        }),
      },
      'currentDocument': {'exists': false},
      'updateTransforms': [
        {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'},
      ],
    },
  ],
};
void main() {
  late ControlledStaging scope;
  int committed = 0;
  bool enabled = true;
  late ControlledWriterClient client;
  setUp(() {
    committed = 0;
    enabled = true;
    scope = ControlledStaging.load(scopeEnv(), clock: () => instant);
    client = ControlledWriterClient(
      MockClient((r) async {
        if (r.url.path.endsWith(':beginTransaction'))
          return http.Response('{"transaction":"synthetic-tx"}', 200);
        if (r.url.path.endsWith(':batchGet'))
          return http.Response(
            jsonEncode([
              {
                'found': {
                  'name': scope.gate,
                  'fields': encodeFirestoreFields({
                    'runId': run,
                    'adminUid': actor,
                    'enabled': enabled,
                    'expiresAt': scope.expires,
                  }),
                },
              },
            ]),
            200,
          );
        if (r.url.path.endsWith(':commit')) {
          committed++;
          return http.Response(
            '{"commitTime":"2026-11-30T06:00:00Z","writeResults":[{},{}]}',
            200,
          );
        }
        return http.Response('{}', 200);
      }),
      scope,
    );
  });
  Future<void> send(Map<String, dynamic> body) =>
      scope.run(scope.slots.single, () async {
        final root = Uri.https(
          'firestore.googleapis.com',
          '/v1/${ControlledStaging.root}',
        );
        await client.post(Uri.parse('$root:beginTransaction'), body: '{}');
        await client.post(Uri.parse('$root:commit'), body: jsonEncode(body));
      });
  test('reviewed staging runtime only; production remains closed', () {
    final env = {
      ...cloudEnv(),
      ...scopeEnv(),
      'DEPLOYMENT_WRITER_ENABLED': 'true',
      'FIREBASE_ADMIN_ROLE_COLLECTION': 'admin_roles',
      'DEPLOYMENT_SUPPLY_WRITES': 'true',
      'FIRESTORE_READER_SERVICE_ACCOUNT':
          'hucares-test-reader@hucares-staging.iam.gserviceaccount.com',
      'FIRESTORE_WRITER_SERVICE_ACCOUNT':
          'hucares-test-writer@hucares-staging.iam.gserviceaccount.com',
    };
    expect(DeploymentConfig.load(env).controlled!.runId, run);
    expect(
      () => DeploymentConfig.load({
        ...env,
        'DEPLOYMENT_MODE': 'production-readwrite',
        'FIREBASE_PROJECT_ID': 'bitchat-android-disaster-app',
      }),
      throwsA(isA<Exception>()),
    );
  });
  test('actor, exact target, capability and finite slot required', () {
    final input = {
      'type': 'issueInventory',
      'itemId': '${run}_item',
      'clientRequestId': op,
    };
    expect(scope.slotFor(input, actor, run)['id'], op);
    for (final uid in ['', 'resident', 'other-admin'])
      expect(
        () => scope.slotFor(input, uid, run),
        throwsA(isA<ScopeRejected>()),
      );
    for (final change in [
      {'clientRequestId': 'arbitrary'},
      {'itemId': 'unapproved'},
      {'qty': 21},
    ])
      expect(
        () => scope.slotFor({...input, ...change}, actor, run),
        throwsA(isA<ScopeRejected>()),
      );
  });
  for (final field in [
    'DEPLOYMENT_MODE',
    'FIREBASE_PROJECT_ID',
    'FIREBASE_DATABASE_ID',
    'DEPLOYMENT_SCOPE_SHA256',
    'DEPLOYMENT_CONTAINER',
  ]) {
    test(
      'invalid $field blocked before IO',
      () => expect(
        () => ControlledStaging.load({
          ...scopeEnv(),
          field: 'wrong',
        }, clock: () => instant),
        throwsA(isA<ScopeRejected>()),
      ),
    );
  }
  test('expired or absent manifest rejected', () {
    expect(
      () => ControlledStaging.load(
        scopeEnv(),
        clock: () => instant.add(const Duration(days: 2)),
      ),
      throwsA(isA<ScopeRejected>()),
    );
    expect(() => ControlledStaging.load({}), throwsA(isA<ScopeRejected>()));
  });
  test('valid whole transaction reaches separate writer once', () async {
    await send(commit());
    expect(committed, 1);
  });
  test('revocation closes stale revision', () async {
    enabled = false;
    await expectLater(send(commit()), throwsA(isA<ScopeRejected>()));
    expect(committed, 0);
  });
  test('verified transaction and request zone required', () async {
    await expectLater(
      client.post(
        Uri.https(
          'firestore.googleapis.com',
          '/v1/${ControlledStaging.root}:commit',
        ),
        body: jsonEncode(commit()),
      ),
      throwsA(isA<ScopeRejected>()),
    );
    final b = commit()..['transaction'] = 'unknown';
    await expectLater(send(b), throwsA(isA<ScopeRejected>()));
    expect(committed, 0);
  });
  final invalid = <String, void Function(Map<String, dynamic>)>{
    'cross-project': (b) => b['writes'][0]['update']['name'] =
        'projects/production/databases/(default)/documents/supply_items/id',
    'cross-database': (b) => b['writes'][0]['update']['name'] =
        'projects/hucares-staging/databases/other/documents/supply_items/id',
    'role edit in mixed batch': (b) => b['writes'][1]['update']['name'] =
        '${ControlledStaging.root}/admin_roles/$actor',
    'extra field': (b) =>
        b['writes'][0]['update']['fields']['totalRequestedQty'] = {
          'integerValue': '99',
        },
    'delete': (b) => b['writes'][0] = {
      'delete': '${ControlledStaging.root}/supply_items/${run}_item',
    },
    'no precondition': (b) => (b['writes'][0] as Map).remove('currentDocument'),
    'overwrite audit': (b) =>
        b['writes'][1]['currentDocument'] = {'exists': true},
    'wrong actor': (b) =>
        b['writes'][1]['update']['fields']['actorFirebaseUid'] = {
          'stringValue': 'resident',
        },
    'missing audit': (b) => (b['writes'] as List).removeLast(),
    'unsafe mask': (b) =>
        b['writes'][0]['updateMask']['fieldPaths'] = ['inventoryQty', 'name'],
    'illegal transform': (b) => b['writes'][1]['updateTransforms'] = [
      {
        'fieldPath': 'createdAt',
        'increment': {'integerValue': '1'},
      },
    ],
    'SA notice publish': (b) => b['writes'][0]['update']['name'] =
        '${ControlledStaging.root}/admin_notices/abc0123456789def',
  };
  for (final e in invalid.entries) {
    test('${e.key}: entire commit blocked', () async {
      final b = commit();
      e.value(b);
      await expectLater(send(b), throwsA(isA<ScopeRejected>()));
      expect(committed, 0);
    });
  }
}
