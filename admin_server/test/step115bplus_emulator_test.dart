import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/deployment/controlled_staging.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'step115bplus_scope_test.dart' as fixture;

void main() {
  test(
    'new guard: real isolated Emulator transaction, duplicate race, revocation',
    () async {
      if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099') {
        throw StateError('EXPLICIT_LOOPBACK_EMULATOR_REQUIRED');
      }
      final native = http.Client();
      final root =
          'projects/demo-hucares-deploy/databases/bp${DateTime.now().millisecondsSinceEpoch}/documents';
      final url = 'http://127.0.0.1:9099/v1/$root';
      final scope = ControlledStaging.load(
        fixture.scopeEnv(),
        clock: () => fixture.instant,
      );
      var commits = 0;
      Future<http.Response> local(String suffix, Map body) => native.post(
        Uri.parse('$url$suffix'),
        headers: {
          'authorization': 'Bearer owner',
          'content-type': 'application/json',
        },
        body: jsonEncode(body),
      );
      final seed = await local(':commit', {
        'writes': [
          for (final e in {
            'admin_deployment_runs/${fixture.run}': {
              'enabled': true,
              'runId': fixture.run,
              'adminUid': fixture.actor,
              'expiresAt': scope.expires,
            },
            'supply_items/${fixture.run}_item': {'inventoryQty': 10},
          }.entries)
            {
              'update': {
                'name': '$root/${e.key}',
                'fields': encodeFirestoreFields(e.value),
              },
              'currentDocument': {'exists': false},
            },
        ],
      });
      expect(seed.statusCode, 200);
      final bridge = MockClient((r) async {
        expect(r.url.host, 'firestore.googleapis.com');
        expect(r.url.scheme, 'https');
        final path = r.url.path.replaceFirst(ControlledStaging.root, root);
        final real =
            http.Request(r.method, Uri.parse('http://127.0.0.1:9099$path'))
              ..headers.addAll({
                'authorization': 'Bearer owner',
                'content-type': 'application/json',
              })
              ..body = r.body.replaceAll(ControlledStaging.root, root);
        final response = await native.send(real).then(http.Response.fromStream);
        if (r.url.path.endsWith(':commit') && response.statusCode == 200)
          commits++;
        return http.Response(
          response.body.replaceAll(root, ControlledStaging.root),
          response.statusCode,
          headers: response.headers,
        );
      });
      final guarded = ControlledWriterClient(bridge, scope);
      final store = FirestoreSupplyStore(
        project: 'hucares-staging',
        reader: bridge,
        writer: guarded,
      );
      Future<void> operation() => scope.run(
        scope.slots.single,
        () => store.transaction((tx) async {
          final old = await tx.get('supply_operations', fixture.op);
          final item = await tx.get('supply_items', '${fixture.run}_item');
          if (old != null) return;
          tx.update('supply_items', item!, {
            'inventoryQty': (item.data['inventoryQty'] as int) - 1,
          });
          tx.create(
            'supply_operations',
            fixture.op,
            {'actorFirebaseUid': fixture.actor, 'type': 'issueInventory'},
            serverTimes: {'createdAt'},
          );
        }),
      );
      try {
        await Future.wait([operation(), operation()]);
        expect(commits, 1);
        expect(
          (await store.get(
            'supply_items',
            '${fixture.run}_item',
          ))!.data['inventoryQty'],
          9,
        );
        final revoke = await local(':commit', {
          'writes': [
            {
              'update': {
                'name': '$root/admin_deployment_runs/${fixture.run}',
                'fields': encodeFirestoreFields({'enabled': false}),
              },
              'updateMask': {
                'fieldPaths': ['enabled'],
              },
              'currentDocument': {'exists': true},
            },
          ],
        });
        expect(revoke.statusCode, 200);
        await expectLater(operation(), throwsA(isA<SupplyException>()));
        expect(commits, 1);
      } finally {
        native.close();
      }
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
