import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/firebase_admin_fixture.dart';
import 'support/memory_sos_store.dart' show syntheticSos;

void main() {
  test(
    'REAL local Firestore resident snapshot uses batchGet instead of unsupported GET readTime; Auth mocked only',
    () async {
      if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099')
        throw StateError('LOCAL_EMULATOR_REQUIRED');
      final uid = 'step92-${DateTime.now().microsecondsSinceEpoch}',
          event = 'case-${DateTime.now().microsecondsSinceEpoch}';
      const db = 'projects/demo-hucares-sos/databases/(default)';
      final client = http.Client();
      final auth = FirebaseAdminFixture().auth(singleCenterAdmins: true);
      final service = FirebaseUsersService(
        FirebaseConfig.fromEnvironment({
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
        }),
        FirebaseUsersPolicy({}),
        FirestoreReadonlyReader(
          http.Client(),
          emulator: Uri.parse('http://127.0.0.1:9099'),
        ),
      );
      try {
        final data = <String, Map<String, Object?>>{
          'users/$uid': {'name': '合成快照居民', 'phone': '09XX-11-11'},
          'health_reports/$uid': {
            'status': '重傷',
            'sos': true,
            'reportTime': DateTime.now().toUtc(),
          },
          'sos_events/$event': {
            ...syntheticSos(),
            'reporterUid': uid,
            'sosEventId': event,
          },
          'supply_requests/$event': {
            'userId': uid,
            'itemName': '合成物資',
            'quantity': 1,
            'unit': '份',
            'status': 'pending',
          },
        };
        final r = await client.post(
          Uri.parse('http://127.0.0.1:9099/v1/$db/documents:commit'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'writes': [
              for (final e in data.entries)
                {
                  'update': {
                    'name': '$db/documents/${e.key}',
                    'fields': encodeFirestoreFields(e.value),
                  },
                  'currentDocument': {'exists': false},
                },
            ],
          }),
        );
        expect(r.statusCode, 200);
        final result = await service.get(
          await auth.authenticate(FirebaseAdminFixture().bearer),
          {'uid': uid, 'includeCases': true},
        );
        final summary = result['residentSummary'] as Map;
        expect((summary['health'] as Map)['status'], '重傷');
        expect((summary['sosEvents'] as List).single['sosEventId'], event);
        expect((summary['supplyRequests'] as List).single['requestId'], event);
        expect(result['phone'], '09XX-11-11');
      } finally {
        client.close();
        service.close();
        auth.close();
      }
    },
  );
}
