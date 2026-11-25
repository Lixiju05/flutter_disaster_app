import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_users_service.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/sos_emulator_fixture.dart';

void main() {
  test(
    'REAL local Firestore roles/users/health and SOS audit, MOCK Auth only, no ADC',
    () async {
      if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099') {
        throw StateError('Local-only test');
      }
      final emulator = SosEmulatorFixture();
      final id = 'phase5-${DateTime.now().microsecondsSinceEpoch}';
      final fixture = FirebaseAdminFixture()..accountUid = id;
      final local = Uri.parse('http://127.0.0.1:9099');
      final paths = ['admin_roles/$id', 'users/$id', 'health_reports/$id'];
      final config = FirebaseConfig.fromEnvironment({
        'FIREBASE_ENABLED': 'true',
        'FIREBASE_PROJECT_ID': 'demo-hucares-sos',
      });
      final roles = FirestoreReadonlyReader(
        SosEmulatorClient(),
        emulator: local,
      );
      final auth = fixture.auth(roles: roles);
      final users = FirebaseUsersService(
        config,
        FirebaseUsersPolicy({}),
        FirestoreReadonlyReader(SosEmulatorClient(), emulator: local),
      );
      final health = FirestoreHealthReportReader(
        config,
        {},
        FirestoreReadonlyReader(SosEmulatorClient(), emulator: local),
      );
      final service = SosEventService(
        emulator.store,
        SosAdminGuard.firebase(auth),
        readsEnabled: true,
        writesEnabled: true,
      );
      try {
        final values = <Map<String, Object?>>[
          {
            'schemaVersion': 1,
            'role': 'admin',
            'enabled': true,
            'permissions': FirebaseAdminAuth.permissions.toList(),
          },
          {
            'id': 'untrusted-inner-id',
            'name': 'Synthetic only',
            'registeredAt': DateTime.utc(2026, 11, 22),
          },
          {
            'reporterId': id,
            'id': 'synthetic-event',
            'status': '未宣告',
            'sos': true,
            'lat': null,
            'lng': null,
            'reportTime': '2026-11-22T12:00:00Z',
            'taskStatus': 'waiting',
          },
        ];
        final seed = await emulator.client.post(
          emulator.endpoint(':commit'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'writes': [
              for (var i = 0; i < paths.length; i++)
                {
                  'update': {
                    'name': '${SosEmulatorFixture.db}/documents/${paths[i]}',
                    'fields': encodeFirestoreFields(values[i]),
                  },
                  'currentDocument': {'exists': false},
                },
            ],
          }),
        );
        expect(seed.statusCode, 200);
        final principal = await auth.authenticate(fixture.bearer);
        final user = await users.get(principal, {'uid': id});
        expect(user['uid'], id);
        expect(user['registeredAt'], '2026-11-22T00:00:00.000Z');
        final report = await health.get(principal, {'uid': id});
        expect(report['sos'], true);
        expect(report['latitude'], null);
        expect(report['reportTime'], '2026-11-22T12:00:00.000Z');
        final event = await emulator.seed('firebase-admin');
        await service.transition(fixture.bearer, emulator.command(event));
        await service.transition(
          fixture.bearer,
          emulator.command(
            event,
            request: 'complete',
            version: 1,
            complete: true,
          ),
        );
        final history = await service.read(fixture.bearer, {
          'type': 'getSosEventActions',
          'sosEventId': event,
        });
        expect(history['actions'], hasLength(2));
        for (final action in history['actions'] as List) {
          expect(action['actorAdminId'], null);
          expect(action['actorFirebaseUid'], id);
          expect(action['actedAt'], isA<String>());
        }
        // Real role removal must be observed immediately, without restarting.
        expect(
          (await emulator.client.delete(
            emulator.endpoint('/admin_roles/$id'),
          )).statusCode,
          200,
        );
        await expectLater(
          auth.authenticate(fixture.bearer),
          throwsA(isA<FirebaseAdminException>()),
        );
        final saved = await emulator.client.get(
          emulator.endpoint('/health_reports/$id'),
        );
        expect(
          jsonDecode(saved.body)['fields']['taskStatus']['stringValue'],
          'waiting',
        );
      } finally {
        for (final path in paths) {
          await emulator.client.delete(emulator.endpoint('/$path'));
        }
        auth.close();
        users.close();
        health.close();
        await emulator.close();
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] == null
        ? 'Opt in to the REAL local Firestore Emulator; Auth remains Mock'
        : false,
  );
}
