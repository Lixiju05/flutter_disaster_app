import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/deployment/production_write_policy.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart';

/// Test transport only. No credentials; every HTTPS request is intercepted and
/// rewritten to one unique demo project on the local Emulator before sending.
class LocalProductionTransport extends http.BaseClient {
  final String project;
  final http.Client local = http.Client();
  LocalProductionTransport(this.project);
  String get from =>
      'projects/${ProductionWritePolicy.project}/databases/(default)';
  String get to => 'projects/$project/databases/(default)';
  Object? rewrite(Object? value, bool returning) {
    if (value is String)
      return value.startsWith(returning ? to : from)
          ? value.replaceFirst(returning ? to : from, returning ? from : to)
          : value;
    if (value is List) return [for (final v in value) rewrite(v, returning)];
    if (value is Map)
      return {
        for (final e in value.entries) e.key: rewrite(e.value, returning),
      };
    return value;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    if (r.url.host != 'firestore.googleapis.com' ||
        r is! http.Request ||
        !r.url.path.startsWith('/v1/$from'))
      throw StateError('TEST_ROUTE_REJECTED');
    final u = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: 9099,
      path: r.url.path.replaceFirst(from, to),
      query: r.url.hasQuery ? r.url.query : null,
    );
    final q = http.Request(r.method, u)
      ..headers.addAll({
        'Authorization': 'Bearer owner',
        'Content-Type': 'application/json',
      });
    if (r.body.isNotEmpty)
      q.body = jsonEncode(rewrite(jsonDecode(r.body), false));
    final result = await http.Response.fromStream(await local.send(q));
    Object? data;
    try {
      data = rewrite(jsonDecode(result.body), true);
    } catch (_) {
      data = null;
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(data == null ? result.body : jsonEncode(data))),
      result.statusCode,
      headers: {'content-type': 'application/json'},
    );
  }

  @override
  void close() => local.close();
}

void main() {
  test(
    'production transaction guard on isolated Emulator: audit, rollback and gate revocation',
    () async {
      final demo =
          'demo-pg-${Random.secure().nextInt(0x7fffffff).toRadixString(16)}';
      final bridge = LocalProductionTransport(demo);
      final until = DateTime.now().toUtc().add(const Duration(hours: 1));
      final env = {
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
        'DEPLOYMENT_PRODUCTION_APPROVAL': 'prod-emulator-only',
        'DEPLOYMENT_PRODUCTION_UNTIL': until.toIso8601String(),
      };
      final policy = ProductionWritePolicy.load(env);
      final guarded = ProductionWriterClient(bridge, policy);
      final root = ProductionWritePolicy.root;
      Future<http.Response> rpc(Map body) => bridge.post(
        Uri.https('firestore.googleapis.com', '/v1/$root:commit'),
        body: jsonEncode(body),
      );
      Map doc(String path, Map<String, Object?> fields) => {
        'update': {
          'name': '$root/$path',
          'fields': encodeFirestoreFields(fields),
        },
      };
      final gate = {
        'schemaVersion': 1,
        'approvalId': policy.approvalId,
        'enabled': true,
        'writerServiceAccount': ProductionWritePolicy.writer,
        'runtimeServiceAccount': ProductionWritePolicy.runtime,
        'expiresAt': until.toIso8601String(),
      };
      // Timestamp must be a Firestore Timestamp rather than a client string.
      final g = doc('admin_deployment_policies/production-writer', gate);
      g['update']['fields']['expiresAt'] = {
        'timestampValue': until.toIso8601String(),
      };
      expect(
        (await rpc({
          'writes': [
            g,
            doc('supply_items/item', {'inventoryQty': 10}),
          ],
        })).statusCode,
        200,
      );
      final store = FirestoreSupplyStore(
        project: ProductionWritePolicy.project,
        reader: bridge,
        writer: guarded,
      );
      Future<void> issue(String op, {bool audit = true}) => policy.run(
        'admin',
        {'type': 'issueInventory', 'itemId': 'item', 'clientRequestId': op},
        () async {
          await store.transaction((tx) async {
            final item = await tx.get('supply_items', 'item');
            await tx.get('supply_operations', op);
            tx.update('supply_items', item!, {
              'inventoryQty': (item.data['inventoryQty'] as int) - 3,
            });
            if (audit)
              tx.create(
                'supply_operations',
                op,
                {
                  'type': 'issueInventory',
                  'actorFirebaseUid': 'admin',
                  'itemId': 'item',
                  'qty': 3,
                  'beforeQty': item.data['inventoryQty'],
                  'afterQty': (item.data['inventoryQty'] as int) - 3,
                  'fingerprint': 'synthetic',
                  'result': {'itemId': 'item'},
                },
                serverTimes: {'createdAt'},
              );
          });
        },
      );
      try {
        await issue('first');
        expect(
          (await store.get('supply_items', 'item'))!.data['inventoryQty'],
          7,
        );
        await expectLater(issue('rollback', audit: false), throwsA(anything));
        expect(
          (await store.get('supply_items', 'item'))!.data['inventoryQty'],
          7,
        );
        expect(await store.get('supply_operations', 'rollback'), null);
        g['update']['fields']['enabled'] = {'booleanValue': false};
        expect(
          (await rpc({
            'writes': [g],
          })).statusCode,
          200,
        );
        await expectLater(issue('revoked'), throwsA(anything));
        expect(
          (await store.get('supply_items', 'item'))!.data['inventoryQty'],
          7,
        );
      } finally {
        guarded.close();
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Explicit isolated Emulator required'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
