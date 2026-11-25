import 'package:admin_server/services/sos/sos_event.dart';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';

void main() {
  test(
    'real local Firestore health revision, request-linked issue, idempotency and transactions',
    () async {
      expect(Platform.environment['SOS_TEST_EMULATOR_HOST'], '127.0.0.1:9099');
      final prefix = 'step93-${DateTime.now().microsecondsSinceEpoch}';
      final client = SosEmulatorClient();
      final f = FirebaseAdminFixture();
      final auth = f.auth(singleCenterAdmins: true);
      final store = FirestoreSupplyStore(
        project: 'demo-hucares-sos',
        reader: SosEmulatorClient(),
        writer: SosEmulatorClient(),
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final health = HealthHandlingService(store, auth, writesEnabled: true);
      final supply = FirestoreSupplyService(
        store,
        auth,
        readsEnabled: true,
        writesEnabled: true,
        requestIssueTracking: true,
      );
      Future<void> create(String path, Map<String, Object?> d) async {
        final r = await client.post(
          Uri.parse(
            'http://127.0.0.1:9099/v1/projects/demo-hucares-sos/databases/(default)/documents:commit',
          ),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name':
                      'projects/demo-hucares-sos/databases/(default)/documents/$path',
                  'fields': encodeFirestoreFields(d),
                },
                'currentDocument': {'exists': false},
              },
            ],
          }),
        );
        expect(r.statusCode, 200);
      }

      try {
        await create('health_reports/$prefix', {
          'id': '$prefix-report',
          'reporterId': prefix,
          'name': '合成傷患',
          'status': '輕傷',
          'sos': false,
          'reportTime': DateTime.utc(2026, 11, 25),
        });
        await create('supply_items/$prefix', {
          'name': '合成飲水',
          'unit': '瓶',
          'inventoryQty': 10,
          'totalRequestedQty': 3,
          'totalPledgedQty': 0,
          'category': '飲水',
        });
        await create('supply_requests/$prefix', {
          'userId': prefix,
          'itemId': prefix,
          'quantity': 3,
          'unit': '瓶',
          'status': 'pending',
        });
        final state = await health.execute(f.bearer, {
          'type': 'getHealthReportHandling',
          'uid': prefix,
        });
        final revision = (state['handling'] as Map)['reportRevision'];
        Map<String, dynamic> h(String type, int v) => {
          'type': type,
          'uid': prefix,
          'reportRevision': revision,
          'expectedVersion': v,
          'clientRequestId': '$prefix-h$v',
        };
        await health.execute(f.bearer, h('startHealthReportProcessing', 0));
        await health.execute(f.bearer, h('completeHealthReportProcessing', 1));
        final history = await health.execute(f.bearer, {
          'type': 'getHealthReportActions',
          'uid': prefix,
          'limit': 100,
        });
        expect(history['actions'], isA<List>());
        final rescue = await health.execute(f.bearer, {
          'type': 'getRescueUsers',
          'limit': 100,
        });
        expect(rescue['users'], isA<List>());
        expect(
          (await store.get('health_reports', prefix))!.data['status'],
          '輕傷',
        );
        final finished = await health.execute(f.bearer, {
          'type': 'getHealthReportHandling',
          'uid': prefix,
        });
        expect(
          ((finished['handling'] as Map)['completedAt'] as String).endsWith(
            'Z',
          ),
          true,
        );
        await supply.execute(f.bearer, {
          'type': 'startSupplyRequestProcessing',
          'requestId': prefix,
          'expectedVersion': 0,
          'clientRequestId': '$prefix-start',
        });
        final command = {
          'type': 'issueInventory',
          'requestId': prefix,
          'itemId': prefix,
          'qty': 2,
          'expectedIssueVersion': 0,
          'clientRequestId': '$prefix-issue',
        };
        await supply.execute(f.bearer, command);
        expect((await supply.execute(f.bearer, command))['replayed'], true);
        expect(
          (await store.get('supply_items', prefix))!.data['inventoryQty'],
          8,
        );
        expect(
          (await store.get('supply_request_issues', prefix))!.data['issuedQty'],
          2,
        );
        expect(
          (await store.get(
            'supply_operations',
            '$prefix-issue',
          ))!.data['requestId'],
          prefix,
        );
        await expectLater(
          supply.execute(f.bearer, {
            ...command,
            'clientRequestId': '$prefix-conflict',
          }),
          throwsA(isA<Exception>()),
        );
        expect(
          (await store.get('supply_items', prefix))!.data['inventoryQty'],
          8,
        );
        await create('sos_events/$prefix-report', {
          'schemaVersion': 1,
          'name': '合成測試',
          'createdAt': DateTime.utc(2026, 11, 25),
          'sosEventId': '$prefix-report',
          'reporterUid': prefix,
          'resident': {
            'state': 'active',
            'reportedAt': DateTime.utc(2026, 11, 25),
          },
          'handling': {
            'status': 'processing',
            'version': 1,
            'startedAt': DateTime.utc(2026, 11, 25),
          },
        });
        final rawEvent = await store.get('sos_events', '$prefix-report');
        expect(
          SosEvent.fromData('$prefix-report', rawEvent!.data).status,
          'processing',
        );
        final linked = await health.execute(f.bearer, {
          'type': 'getHealthReportHandling',
          'uid': prefix,
        });
        expect(jsonEncode(linked), contains('2026-11-25T00:00:00.000Z'));
      } finally {
        store.close();
        auth.close();
        client.close();
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Explicit local Emulator opt-in required'
        : false,
  );
}
