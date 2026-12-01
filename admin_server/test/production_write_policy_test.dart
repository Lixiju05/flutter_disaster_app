import 'dart:convert';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/deployment/production_write_policy.dart';

final now = DateTime.utc(2026, 12, 1);
Map<String, String> config() => {
  'DEPLOYMENT_PRODUCTION_WRITER': 'true',
  'DEPLOYMENT_MODE': 'production-readwrite',
  'FIREBASE_PROJECT_ID': ProductionWritePolicy.project,
  'FIREBASE_DATABASE_ID': '(default)',
  'DEPLOYMENT_CONTAINER': 'true',
  'DEPLOYMENT_CREDENTIAL_MODE': 'metadata',
  'FIREBASE_ADMIN_ROLE_COLLECTION': 'admins',
  'FIRESTORE_WRITER_SERVICE_ACCOUNT': ProductionWritePolicy.writer,
  'FIRESTORE_RUNTIME_SERVICE_ACCOUNT': ProductionWritePolicy.runtime,
  'DEPLOYMENT_WRITER_ENABLED': 'true',
  'ADMIN_NOTICE_PUBLISHING_ENABLED': 'false',
  'DEPLOYMENT_PRODUCTION_APPROVAL': 'prod-reviewed-policy',
  'DEPLOYMENT_PRODUCTION_UNTIL': now
      .add(const Duration(hours: 1))
      .toIso8601String(),
};
const root = ProductionWritePolicy.root;
const stamp = '2026-12-01T00:00:00Z';
Map<String, dynamic> input() => {
  'type': 'issueInventory',
  'itemId': 'item',
  'clientRequestId': 'operation',
  'expectedStockQty': 10,
  'qty': 3,
};
Map<String, dynamic> commit() => {
  'transaction': 'tx1',
  'writes': [
    {
      'update': {
        'name': '$root/supply_items/item',
        'fields': {
          'inventoryQty': {'integerValue': '7'},
        },
      },
      'updateMask': {
        'fieldPaths': ['inventoryQty'],
      },
      'currentDocument': {'updateTime': stamp},
    },
    {
      'update': {
        'name': '$root/supply_operations/operation',
        'fields': {
          'actorFirebaseUid': {'stringValue': 'admin'},
          'type': {'stringValue': 'issueInventory'},
          'qty': {'integerValue': '3'},
          'beforeQty': {'integerValue': '10'},
          'afterQty': {'integerValue': '7'},
          'fingerprint': {'stringValue': 'synthetic-digest'},
        },
      },
      'currentDocument': {'exists': false},
      'updateTransforms': [
        {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'},
      ],
    },
  ],
};
Future<int> exercise({
  void Function(Map<String, dynamic>)? change,
  bool revoked = false,
  String actor = 'admin',
  Map<String, dynamic>? request,
  String? resource,
}) async {
  final policy = ProductionWritePolicy.load(config(), clock: () => now);
  var committed = 0;
  final inner = MockClient((r) async {
    if (r.url.path.endsWith(':beginTransaction'))
      return http.Response('{"transaction":"tx1"}', 200);
    if (r.url.path.endsWith(':batchGet')) {
      final docs = (jsonDecode(r.body)['documents'] as List).cast<String>();
      return http.Response(
        jsonEncode([
          for (final name in docs)
            if (name == ProductionWritePolicy.gate)
              {
                'found': {
                  'name': name,
                  'fields': {
                    'enabled': {'booleanValue': !revoked},
                    'schemaVersion': {'integerValue': '1'},
                    'approvalId': {'stringValue': 'prod-reviewed-policy'},
                    'writerServiceAccount': {
                      'stringValue': ProductionWritePolicy.writer,
                    },
                    'runtimeServiceAccount': {
                      'stringValue': ProductionWritePolicy.runtime,
                    },
                    'expiresAt': {
                      'timestampValue': now
                          .add(const Duration(hours: 1))
                          .toIso8601String(),
                    },
                  },
                },
              }
            else if (name.endsWith('/supply_items/item'))
              {
                'found': {'name': name, 'updateTime': stamp, 'fields': {}},
              }
            else
              {'missing': name},
        ]),
        200,
      );
    }
    if (r.url.path.endsWith(':commit')) {
      committed++;
      return http.Response('{}', 200);
    }
    throw StateError('UNEXPECTED_RPC');
  });
  final client = ProductionWriterClient(inner, policy);
  await policy.run(actor, request ?? input(), () async {
    await client.post(
      Uri.https('firestore.googleapis.com', '/v1/$root:beginTransaction'),
      body: jsonEncode({
        'options': {'readWrite': {}},
      }),
    );
    await client.post(
      Uri.https('firestore.googleapis.com', '/v1/$root:batchGet'),
      body: jsonEncode({
        'documents': [
          '$root/supply_items/item',
          '$root/supply_operations/operation',
        ],
        'transaction': 'tx1',
      }),
    );
    final body = jsonDecode(jsonEncode(commit())) as Map<String, dynamic>;
    change?.call(body);
    await client.post(
      Uri.parse(resource ?? 'https://firestore.googleapis.com/v1/$root:commit'),
      body: jsonEncode(body),
    );
  });
  return committed;
}

void main() {
  test('fixed runtime and writer names satisfy IAM account ID constraints', () {
    for (final email in [
      ProductionWritePolicy.runtime,
      ProductionWritePolicy.writer,
    ]) {
      final id = email.split('@').first;
      expect(id.length, inInclusiveRange(6, 30));
      expect(RegExp(r'^[a-z][-a-z0-9]*[a-z0-9]$').hasMatch(id), true);
    }
  });
  test(
    'safe independent inventory commit has gate/read proof/audit',
    () async => expect(await exercise(), 1),
  );
  test(
    'revoked gate stops before commit',
    () async => expectLater(
      exercise(revoked: true),
      throwsA(isA<ProductionWriteRejected>()),
    ),
  );
  for (final entry in <String, void Function(Map<String, dynamic>)>{
    'foreign project': (b) => b['writes'][0]['update']['name'] =
        'projects/foreign/databases/(default)/documents/supply_items/item',
    'foreign database': (b) => b['writes'][0]['update']['name'] =
        'projects/${ProductionWritePolicy.project}/databases/other/documents/supply_items/item',
    'source resident write': (b) =>
        b['writes'][0]['update']['name'] = '$root/health_reports/item',
    'unknown field': (b) => b['writes'][0]['update']['fields']['adminRole'] = {
      'stringValue': 'admin',
    },
    'negative stock': (b) =>
        b['writes'][0]['update']['fields']['inventoryQty'] = {
          'integerValue': '-1',
        },
    'missing audit': (b) => (b['writes'] as List).removeLast(),
    'wrong actor': (b) =>
        b['writes'][1]['update']['fields']['actorFirebaseUid'] = {
          'stringValue': 'other-admin',
        },
    'missing precondition': (b) => b['writes'][0].remove('currentDocument'),
    'wrong precondition': (b) => b['writes'][0]['currentDocument'] = {
      'updateTime': '2026-11-01T00:00:00Z',
    },
    'overbroad mask': (b) => b['writes'][0]['updateMask'] = {
      'fieldPaths': ['inventoryQty', 'totalRequestedQty'],
    },
    'delete': (b) => b['writes'][0] = {'delete': '$root/supply_items/item'},
    'foreign transaction': (b) => b['transaction'] = 'other-tx',
    'duplicate writes': (b) => b['writes'].add(b['writes'][0]),
    'actor audit id collision': (b) =>
        b['writes'][1]['update']['name'] = '$root/supply_operations/other',
    'missing audit timestamp': (b) => b['writes'][1].remove('updateTransforms'),
    'increment transform': (b) => b['writes'][0]['updateTransforms'] = [
      {
        'fieldPath': 'inventoryQty',
        'increment': {'integerValue': '5'},
      },
    ],
  }.entries) {
    test(
      'reject ${entry.key}',
      () async => expectLater(
        exercise(change: entry.value),
        throwsA(isA<ProductionWriteRejected>()),
      ),
    );
  }
  test(
    'starts and completes cannot write inventory',
    () async => expectLater(
      exercise(
        request: {
          ...input(),
          'type': 'startSupplyRequestProcessing',
          'requestId': 'req',
          'expectedVersion': 0,
        },
      ),
      throwsA(isA<ProductionWriteRejected>()),
    ),
  );
  test(
    'notice cannot pass business writer',
    () async => expectLater(
      exercise(request: {...input(), 'type': 'commitHostedNotice'}),
      throwsA(isA<ProductionWriteRejected>()),
    ),
  );
  test(
    'anonymous cannot create context',
    () async => expectLater(
      exercise(actor: ''),
      throwsA(isA<ProductionWriteRejected>()),
    ),
  );
  test('outside context cannot use writer', () async {
    final p = ProductionWritePolicy.load(config(), clock: () => now);
    final c = ProductionWriterClient(
      MockClient((_) async => throw StateError('must not send')),
      p,
    );
    await expectLater(
      c.post(
        Uri.https('firestore.googleapis.com', '/v1/$root:commit'),
        body: '{}',
      ),
      throwsA(isA<ProductionWriteRejected>()),
    );
  });
  for (final entry in {
    'project': 'FIREBASE_PROJECT_ID',
    'database': 'FIREBASE_DATABASE_ID',
    'role': 'FIREBASE_ADMIN_ROLE_COLLECTION',
    'writer': 'FIRESTORE_WRITER_SERVICE_ACCOUNT',
    'runtime': 'FIRESTORE_RUNTIME_SERVICE_ACCOUNT',
    'mode': 'DEPLOYMENT_MODE',
    'flag': 'DEPLOYMENT_PRODUCTION_WRITER',
  }.entries) {
    test('configuration rejects wrong ${entry.key}', () {
      final e = config();
      e[entry.value] = 'wrong';
      expect(
        () => ProductionWritePolicy.load(e, clock: () => now),
        throwsA(isA<ProductionWriteRejected>()),
      );
    });
  }
  test('reject expired approval and staging manifest', () {
    expect(
      () => ProductionWritePolicy.load({
        ...config(),
        'DEPLOYMENT_PRODUCTION_UNTIL': now.toIso8601String(),
      }, clock: () => now),
      throwsA(isA<ProductionWriteRejected>()),
    );
    expect(
      () => ProductionWritePolicy.load({
        ...config(),
        'DEPLOYMENT_SCOPE_BASE64': 'test',
      }, clock: () => now),
      throwsA(isA<ProductionWriteRejected>()),
    );
  });
  test('expiry is checked again for every request', () {
    var clock = now;
    final p = ProductionWritePolicy.load(config(), clock: () => clock);
    clock = now.add(const Duration(hours: 2));
    expect(p.active, throwsA(isA<ProductionWriteRejected>()));
  });
}
