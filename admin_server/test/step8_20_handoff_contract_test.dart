import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/core/models/firebase_user.dart';
import 'package:admin_server/core/models/firestore_health_report.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show decodeFirestoreFields;
import 'package:admin_server/services/sos/sos_read_dto.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';

void main() {
  test(
    'unapproved synthetic data proposal obeys existing DTO contracts without IO',
    () {
      final proposal =
          jsonDecode(
                File(
                  'docs/examples/step8_20_staging_data_proposal.json',
                ).readAsStringSync(),
              )
              as Map;
      expect(proposal['approved'], false);
      expect(proposal['project'], 'hucares-staging');
      expect(proposal['database'], '(default)');
      expect(proposal['operation'], 'create_only');
      expect(proposal['precondition'], {'exists': false});
      final docs = proposal['documents'] as List;
      expect(docs, hasLength(14));
      expect(docs.map((e) => e['path']).toSet(), hasLength(14));
      for (final raw in docs) {
        final path = (raw['path'] as String).split('/');
        expect(path, hasLength(2));
        expect(path[1], startsWith('stg820-'));
        final fields = raw['fields'] as Map;
        final data = decodeFirestoreFields(fields);
        switch (path[0]) {
          case 'users':
            final user = FirebaseUser.fromFields(path[1], fields);
            expect(user.area, 'STAGING-ONLY');
            break;
          case 'health_reports':
            final report = FirestoreHealthReport.fromFields(path[1], fields);
            expect(report.reporterIdMatchesUid, true);
            expect(report.reportTime, isNotNull);
            expect(report.latitude, isNull);
            expect(report.longitude, isNull);
            expect(
              report.dataQuality,
              isNot(contains('event_id_missing_or_not_uuid')),
            );
            break;
          case 'sos_events':
            final event = sosEventJson(path[1], data);
            expect((event['handling'] as Map)['status'], 'pending');
            expect((event['resident'] as Map)['reportedAt'], isNotNull);
            break;
          case 'supply_items':
            expect(data['inventoryQty'], 0);
            expect(data['totalRequestedQty'], isA<int>());
            break;
          case 'supply_requests':
          case 'supply_pledges':
            final dto = supplyRecordJson(
              SupplyDocument(path[1], data),
              pledge: path[0] == 'supply_pledges',
            );
            expect(dto['qty'], isA<int>());
            expect(
              data.containsKey(
                path[0] == 'supply_pledges' ? 'quantity' : 'qty',
              ),
              false,
            );
            break;
          default:
            fail('Unapproved collection');
        }
      }
    },
  );
}
