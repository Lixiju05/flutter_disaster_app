import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/community_overview.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'support/sos_emulator_fixture.dart';
import 'support/firebase_admin_fixture.dart';

class LocalHealthFixture {
  final project = 'demo-s103-${DateTime.now().microsecondsSinceEpoch}';
  late final client = SosEmulatorClient(project: project);
  late final database = 'projects/$project/databases/(default)';
  final identity =
      FirebaseAdminFixture(); // Auth/roles are Mock; Firestore is real Emulator.
  late final auth = identity.auth(singleCenterAdmins: true);
  late final store = FirestoreSupplyStore(
    project: project,
    reader: SosEmulatorClient(project: project),
    writer: SosEmulatorClient(project: project),
    emulator: Uri.parse('http://127.0.0.1:9099'),
  );
  late final transport = FirestoreReadonlyReader(
    SosEmulatorClient(project: project),
    emulator: Uri.parse('http://127.0.0.1:9099'),
  );
  late final reader = FirestoreHealthReportReader(
    FirebaseConfig.fromEnvironment({
      'FIREBASE_ENABLED': 'true',
      'FIREBASE_PROJECT_ID': project,
      'FIREBASE_READ_ONLY': 'true',
      'NOTIFICATIONS_ENABLED': 'false',
    }),
    {7},
    transport,
  );
  late final handling = HealthHandlingService(store, auth, writesEnabled: true);
  Future<String> write(
    String path,
    Map<String, Object?> data, {
    bool fresh = true,
  }) async {
    final response = await client.post(
      Uri.parse('http://127.0.0.1:9099/v1/$database/documents:commit'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name': '$database/documents/$path',
              'fields': encodeFirestoreFields(data),
            },
            'currentDocument': {'exists': !fresh},
          },
        ],
      }),
    );
    expect(response.statusCode, 200);
    return jsonDecode(response.body)['commitTime'];
  }

  Map<String, Object?> report(String uid, String status, {bool sos = false}) =>
      {
        'id': '11111111-1111-4111-8111-111111111111',
        'reporterId': uid,
        'name': '合成居民',
        'status': status,
        'sos': sos,
        'description': '合成傷勢',
        'lat': 23.96,
        'lng': 120.96,
        'reportTime': '2026-11-25T01:00:00Z',
      };
  Future<Map<String, Object?>> read() => handling.execute(identity.bearer, {
    'type': 'getHealthReportHandling',
    'uid': 'resident',
  });
  Future<Map<String, Object?>> act(String type, int version, String op) async {
    final current = await read();
    return handling.execute(identity.bearer, {
      'type': type,
      'uid': 'resident',
      'reportRevision': (current['handling'] as Map)['reportRevision'],
      'expectedVersion': version,
      'clientRequestId': op,
      if (type.startsWith('complete')) ...{
        'confirmationMethod': 'hospital',
        'note': '合成：確認送醫',
      },
    });
  }

  void close() {
    store.close();
    reader.close();
    auth.close();
    client.close();
  }
}

void main() {
  final enabled =
      Platform.environment['SOS_TEST_EMULATOR_HOST'] == '127.0.0.1:9099';
  late LocalHealthFixture f;
  setUp(() {
    f = LocalHealthFixture();
  });
  tearDown(() => f.close());
  test(
    'Android health fields, nullable legacy data, latest-state global classification',
    () async {
      String time = '';
      final rows = {
        'safe': '安全',
        'minor': '輕傷',
        'critical': '重傷',
        'sos': '未宣告',
        'legacy': '舊版未知',
      };
      for (final e in rows.entries) {
        final doc = f.report(e.key, e.value, sos: e.key == 'sos');
        if (e.key == 'minor') doc['reportTime'] = DateTime.utc(2026, 11, 25, 2);
        if (e.key == 'legacy') {
          doc.remove('id');
          doc.remove('reporterId');
          doc.remove('reportTime');
          doc['lat'] = null;
          doc['lng'] = null;
          doc.remove('sos');
        }
        time = await f.write('health_reports/${e.key}', doc);
      }
      final page = await f.reader.list(7, {'limit': 10}, sosOnly: false);
      final reports = page['reports'] as List;
      expect(reports.length, 5);
      expect(page['semantics'], 'latest_per_uid');
      expect(
        reports.singleWhere((r) => r['uid'] == 'minor')['reportTime'],
        '2026-11-25T02:00:00.000Z',
      );
      final old = reports.singleWhere((r) => r['uid'] == 'legacy');
      expect(old['latitude'], null);
      expect(old['reportTime'], null);
      expect(old['status'], '舊版未知');
      final summary = await CommunityOverview(
        f.transport,
        f.database,
      ).load(time);
      expect(summary['healthCounts'], {
        'total': 5,
        'safe': 1,
        'injured': 1,
        'critical': 1,
        'unknown': 1,
        'undeclared': 1,
      });
      time = await f.write(
        'health_reports/critical',
        f.report('critical', '安全'),
        fresh: false,
      );
      final updated = await CommunityOverview(
        f.transport,
        f.database,
      ).load(time);
      expect((updated['healthCounts'] as Map)['total'], 5);
      expect((updated['healthCounts'] as Map)['safe'], 2);
      expect((updated['healthCounts'] as Map)['critical'], 0);
    },
    skip: !enabled ? 'Explicit loopback Emulator required' : false,
  );
  test(
    'accept, release, done and safety updates never overwrite admin handling/history',
    () async {
      await f.write('users/helper', {
        'id': 'untrusted-inner-id',
        'name': '合成協助者',
      });
      final doc = f.report('resident', '重傷')
        ..addAll({'taskStatus': 'waiting', 'helperId': null});
      await f.write('health_reports/resident', doc);
      await f.act('startHealthReportProcessing', 0, 'step103-start');
      for (final state in ['accepted', 'waiting', 'accepted', 'done']) {
        doc.addAll({
          'taskStatus': state,
          'helperId': state == 'waiting' ? null : 'helper',
        });
        await f.write('health_reports/resident', doc, fresh: false);
        final view = await f.read();
        final aid = view['mutualAid'] as Map;
        expect(aid['taskStatus'], state);
        expect(view['effectiveStatus'], 'processing');
        expect(aid['helperUid'], state == 'waiting' ? null : 'helper');
        expect(aid['helperProfileAvailable'], state != 'waiting');
      }
      await f.act('completeHealthReportProcessing', 1, 'step103-complete');
      final saved = (await f.store.get('health_reports', 'resident'))!.data;
      expect(saved, doc);
      expect(saved['status'], '重傷');
      expect(saved['taskStatus'], 'done');
      final actions = await f.handling.execute(f.identity.bearer, {
        'type': 'getHealthReportActions',
        'uid': 'resident',
      });
      expect((actions['actions'] as List).length, 2);
      expect(
        (actions['actions'] as List).singleWhere(
          (a) => a['confirmationMethod'] == 'hospital',
        )['actorFirebaseUid'],
        FirebaseAdminFixture.uid,
      );
      expect(await f.store.get('sos_events', doc['id'] as String), null);
      // Android replaces the health UUID/task when the health content changes.
      doc.addAll({
        'id': '22222222-2222-4222-8222-222222222222',
        'status': '安全',
        'sos': false,
        'taskStatus': 'waiting',
        'helperId': null,
      });
      await f.write('health_reports/resident', doc, fresh: false);
      expect((await f.read())['effectiveStatus'], 'not_required');
      final oldAction = await f.store.get(
        'health_report_operations',
        'step103-complete',
      );
      expect(oldAction!.data['confirmationMethod'], 'hospital');
      expect(oldAction.data['reportId'], isNot(doc['id']));
    },
    skip: !enabled ? 'Explicit loopback Emulator required' : false,
  );
  test(
    'unknown helper retained without guessing or unsafe lookup; legacy missing progress uses Android default; resident denied',
    () async {
      final doc = f.report('resident', '輕傷')
        ..addAll({
          'taskStatus': 'legacy-state',
          'helperId': 'unresolved/identifier',
        });
      await f.write('health_reports/resident', doc);
      final aid = (await f.read())['mutualAid'] as Map;
      expect(aid['helperId'], 'unresolved/identifier');
      expect(aid['helperUid'], null);
      expect(aid['helperIdentifierType'], 'unknown');
      expect(aid['helperProfileAvailable'], false);
      expect(aid['reportedTaskStatus'], 'legacy-state');
      expect(aid['taskStatus'], null);
      doc.remove('taskStatus');
      doc.remove('helperId');
      await f.write('health_reports/resident', doc, fresh: false);
      final legacyAid = (await f.read())['mutualAid'] as Map;
      expect(legacyAid['taskStatus'], 'waiting');
      expect(legacyAid['taskStatusDefaulted'], true);
      f.identity.role = 'resident';
      await expectLater(
        f.read(),
        throwsA(
          isA<FirebaseAdminException>().having(
            (e) => e.statusCode,
            'status',
            403,
          ),
        ),
      );
    },
    skip: !enabled ? 'Explicit loopback Emulator required' : false,
  );
}
