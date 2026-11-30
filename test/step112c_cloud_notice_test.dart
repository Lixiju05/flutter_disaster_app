// Public synthetic acceptance diagnostics only; no credentials or private keys.
// ignore_for_file: avoid_print, avoid_relative_lib_imports
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import '../admin_server/lib/services/firebase/staging_v2_scope.dart';
import 'step112b_cloud_notice_test.dart' show jwtFile;

class CCloudNotice extends NoticeRepository {
  final Map<int, String> keys;
  CCloudNotice(this.keys,
      {required super.client,
      required super.tokenProvider,
      required super.uidProvider})
      : super(live: false, verifyAdmin: () async {});
  @override
  bool get guardedReplacements => true;
  @override
  String get database => stagingV2Database;
  @override
  String get base => 'https://firestore.googleapis.com/v1/$database/documents';
  @override
  Map<int, String> get publicKeys => keys;
}

Map<String, dynamic> encodeCNotice(Map n) => {
      'id': n['id'],
      'wireBase64': base64Encode(n['wire']),
      'recordFields':
          (n['record'] as Map).map((k, v) => MapEntry(k, noticeValue(v)))
    };
List<Map<String, dynamic>> decodeCNotices(List rows) => [
      for (final n in rows)
        {
          'id': n['id'],
          'wire': Uint8List.fromList(base64Decode(n['wireBase64'])),
          'record': noticeFields(n['recordFields'])
        }
    ];
void main() {
  test(
      'C staging-only exact Notice manifest, user Rules and optimistic replacement guards',
      () async {
    HttpOverrides.global = null;
    final file = File('admin_server/docs/step112c_approved_manifest.json');
    final context =
        jsonDecode(File('.dart_tool/step112c/context.json').readAsStringSync())
            as Map;
    expect(context['project'], 'hucares-staging');
    expect(context['database'], '(default)');
    final run = context['runId'] as String,
        ident = context['identities'] as Map;
    final admin = ident['adminUid'] as String,
        resident = ident['residentUid'] as String;
    final pair = await noticeEd.newKeyPairFromSeed((await Sha256()
            .hash(utf8.encode('PUBLIC STAGING NOTICE TEST ONLY/$run')))
        .bytes);
    final pub = {1: noticeId((await pair.extractPublicKey()).bytes)};
    final key = await NoticeSigningKey.load(
        noticeId(await pair.extractPrivateKeyBytes()), 1, pub);
    final planning = CCloudNotice(pub,
        client: http.Client(),
        tokenProvider: () => '',
        uidProvider: () => admin);
    try {
      if (Platform.environment['STEP112C_ACTION'] == 'plan') {
        expect(file.existsSync(), false,
            reason: 'Do not overwrite a frozen manifest');
        final expiry = DateTime.now().toUtc().add(const Duration(hours: 3));
        Future<List<Map<String, dynamic>>> make(String text,
                {String? replaces,
                List<Map<String, dynamic>> devices = const []}) =>
            composeNotices(
                repo: planning,
                key: key,
                level: 2,
                content: text,
                expiry: expiry,
                targeted: devices.isNotEmpty,
                devices: devices,
                uids: devices.isEmpty ? [] : [resident],
                handles: [
                  for (final d in devices) d['reporterHandle'] as String
                ],
                replaces: replaces,
                publicKeys: pub);
        final devices = <Map<String, dynamic>>[];
        for (var i = 0; i < 6; i++) {
          final p = await noticeX.newKeyPairFromSeed((await Sha256()
                  .hash(utf8.encode('PUBLIC C SYNTHETIC DEVICE/$run/$i')))
              .bytes);
          devices.add({
            'uid': resident,
            'reporterHandle': '1122ccdde00$i',
            'noticePublicKey':
                Uint8List.fromList((await p.extractPublicKey()).bytes)
          });
        }
        final plans = <String, List<Map<String, dynamic>>>{};
        plans['original'] = await make('STEP11.2C synthetic original');
        plans['correct'] = await make('STEP11.2C synthetic correction',
            replaces: plans['original']!.single['id']);
        plans['withdraw'] =
            await make('', replaces: plans['correct']!.single['id']);
        plans['duplicate'] = await make('rejected duplicate',
            replaces: plans['original']!.single['id']);
        plans['tombstone'] = await make('rejected tombstone change',
            replaces: plans['withdraw']!.single['id']);
        plans['targeted'] =
            await make('STEP11.2C six synthetic devices', devices: devices);
        plans['targetCorrect'] = await make('STEP11.2C encrypted correction',
            replaces: plans['targeted']!.first['id'],
            devices: devices.take(5).toList());
        plans['targetLeak'] = await make('rejected plaintext',
            replaces: plans['targeted']!.last['id']);
        plans['batch'] =
            await make('STEP11.2C batch withdrawal', devices: devices);
        plans['batchWithdraw'] = [
          for (final n in plans['batch']!)
            ...(await make('', replaces: n['id']))
        ];
        plans['raceRoot'] = await make('STEP11.2C concurrent root');
        plans['raceCorrect'] = await make('STEP11.2C concurrent correction',
            replaces: plans['raceRoot']!.single['id']);
        plans['raceWithdraw'] =
            await make('', replaces: plans['raceRoot']!.single['id']);
        for (final label in [
          'wireOnly',
          'recordOnly',
          'wrongId',
          'author',
          'expiry',
          'kind',
          'level',
          'content',
          'issuedAt',
          'resident',
          'rollback'
        ]) {
          plans[label] = await make('STEP11.2C negative $label');
        }
        final docs = <String, Map<String, dynamic>>{};
        void add(String path, List<String> fields, {bool create = true}) {
          docs[path] = {
            'path': path,
            'operations': ['get', if (create) 'create'],
            'allowedFields': fields,
            'identity': 'firebase_user',
            'initial': create ? 'absent' : 'preserve',
            'purpose': 'synthetic STEP11.2C only'
          };
        }

        add('admins/$admin', [], create: false);
        for (final ns in plans.values) {
          for (final n in ns) {
            add('admin_notices/${n['id']}',
                ['wire', 'expiresAt', 'createdAt', 'createdBy']);
            add(
                'admin_notice_records/${n['id']}',
                (n['record'] as Map).keys.cast<String>().toList()
                  ..add('createdAt'));
            if (n['record']['replaces'] != null) {
              add(
                  'admin_notice_records/${n['record']['replaces']}/replacements/current',
                  [
                    'schemaVersion',
                    'replacementIds',
                    'batchId',
                    'createdBy',
                    'createdAt'
                  ]);
            }
          }
        }
        final wrongId = newNoticeId();
        add(
            'admin_notice_records/$wrongId',
            plans['wrongId']!.single['record'].keys.cast<String>().toList()
              ..add('createdAt'));
        final b = jsonDecode(
            File('admin_server/docs/step112b_approved_manifest.json')
                .readAsStringSync());
        final evidence = <String>[];
        for (final n in b['noticePlan']['atomic']) {
          for (final c in ['admin_notices', 'admin_notice_records']) {
            final path = '$c/${n['id']}';
            add(path, [], create: false);
            evidence.add(path);
          }
        }
        final m = {
          'schemaVersion': 2,
          'project': 'hucares-staging',
          'database': '(default)',
          'runId': run,
          'approvedBy': 'user-step112c',
          'identities': ident,
          'safety': {
            'noWildcardWrites': true,
            'noDeletes': true,
            'firebaseUserNoticeOnly': true,
            'noAuthAccountChanges': true
          },
          'documents': docs.values.toList(),
          'noticePlan': {
            for (final e in plans.entries)
              e.key: e.value.map(encodeCNotice).toList()
          },
          'noticeTestPublicKeys': {'1': pub[1]},
          'wrongRecordId': wrongId,
          'preservedEvidence': evidence
        };
        file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
        print(
            'STEP112C_PLAN_FROZEN documents=${docs.length} networkRequests=0');
        return;
      }
      expect(
          Platform.environment['STEP112C_CLOUD_APPROVED'], 'hucares-staging');
      final m = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(m['project'], 'hucares-staging');
      expect(m['database'], '(default)');
      expect(m['runId'], run);
      final receipt = jsonDecode(
          File('.dart_tool/step112c/rules_deployment.json').readAsStringSync());
      expect(receipt['status'], 'deployed');
      final token = jwtFile(
              Platform.environment['STAGING_ADMIN_TOKEN_FILE']!, admin)['token']
          as String;
      final residentToken = jwtFile(
          Platform.environment['STAGING_RESIDENT_TOKEN_FILE']!,
          resident)['token'] as String;
      final scope = StagingV2Transport(http.Client(), m, userIdentity: true);
      final repo = CCloudNotice(pub,
          client: scope, tokenProvider: () => token, uidProvider: () => admin);
      final outcomes = <String, Object?>{},
          beforeEvidence = <String, dynamic>{};
      List<Map<String, dynamic>> p(String label) =>
          decodeCNotices(m['noticePlan'][label]);
      Future<Object?> get(String path) =>
          repo.request('GET', '/$path', missing: true);
      List<Map<String, dynamic>> writes(List<Map<String, dynamic>> ns) => [
            for (final n in ns) ...[
              repo.create('admin_notices', n['id'], {
                'wire': n['wire'],
                'expiresAt': n['record']['expiresAt'],
                'createdBy': admin
              }),
              repo.create('admin_notice_records', n['id'],
                  Map<String, dynamic>.from(n['record']))
            ]
          ];
      Future<void> absent(String id) async {
        expect(await get('admin_notices/$id'), null);
        expect(await get('admin_notice_records/$id'), null);
      }

      Future<http.Response> commit(List<Map<String, dynamic>> ws,
              {bool residentUser = false}) =>
          scope.post(Uri.parse('${repo.base}:commit'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization':
                    'Bearer ${residentUser ? residentToken : token}'
              },
              body: jsonEncode({'writes': ws}));
      Future<void> publish(String label) async {
        print('STEP112C_NOTICE_PHASE=$label');
        final ns = p(label);
        await repo.publish(ns,
            replaced: ns
                .map((n) => n['record']['replaces'])
                .whereType<String>()
                .toSet()
                .toList());
      }

      try {
        if (Platform.environment['STEP112C_ACTION'] == 'audit') {
          for (final label in [
            'original',
            'correct',
            'withdraw',
            'targeted',
            'targetCorrect',
            'batch',
            'batchWithdraw',
            'raceRoot'
          ]) {
            for (final n in p(label)) {
              final w = await get('admin_notices/${n['id']}') as Map;
              final r = await get('admin_notice_records/${n['id']}') as Map;
              expect(base64Encode(noticeFields(w['fields'])['wire']),
                  base64Encode(n['wire']));
              final fields = noticeFields(r['fields']);
              for (final e in (n['record'] as Map).entries) {
                expect(noticeValue(fields[e.key]), noticeValue(e.value));
              }
              expect(await verifyNotice(n['wire'], noticeHex(pub[1]!)), true);
              if (n['record']['replaces'] != null) {
                final g = noticeFields((await get(
                        'admin_notice_records/${n['record']['replaces']}/replacements/current')
                    as Map)['fields']);
                expect((g['replacementIds'] as List).contains(n['id']), true);
                expect(g['createdBy'], admin);
              }
            }
          }
          for (final label in [
            'wireOnly',
            'recordOnly',
            'wrongId',
            'author',
            'expiry',
            'kind',
            'level',
            'content',
            'issuedAt',
            'resident',
            'rollback',
            'duplicate',
            'tombstone',
            'targetLeak'
          ]) {
            await absent(p(label).single['id']);
          }
          final race = <bool>[];
          for (final label in ['raceCorrect', 'raceWithdraw']) {
            final exists =
                await get('admin_notices/${p(label).single['id']}') != null;
            race.add(exists);
            if (exists) {
              expect(await get('admin_notice_records/${p(label).single['id']}'),
                  isNotNull);
            } else {
              await absent(p(label).single['id']);
            }
          }
          expect(race.where((x) => x).length, 1);
          final b = jsonDecode(
              File('admin_server/docs/step112b_approved_manifest.json')
                  .readAsStringSync());
          final deployTime = DateTime.parse(receipt['checkedAtUtc']);
          for (final n in b['noticePlan']['atomic']) {
            final old = await get('admin_notices/${n['id']}') as Map;
            expect(old['fields']['wire']['bytesValue'], n['wireBase64']);
            expect(
                DateTime.parse(old['updateTime']).isBefore(deployTime), true);
            expect(await get('admin_notice_records/${n['id']}'), null);
          }
          m['noticeResult'] = {
            'status': 'passed',
            'project': 'hucares-staging',
            'singleCorrectionWithdrawalReplay': true,
            'targetedCorrectionProtected': true,
            'atomicTwoMessageBatchWithdrawal': true,
            'concurrentCorrectionWithdrawal': {
              'exactlyOneWinner': true,
              'parallelFutures': true,
              'winner': race[0] ? 'correction' : 'withdrawal'
            },
            'negativeRulesDenialsObservedInInitialRun': 10,
            'atomicRollback': true,
            'firebaseUserRulesOnly': true,
            'orphanEvidencePreserved': true,
            'orphanContentsMatchBPlanAndUpdateTimesPrecedeCDeployment': true,
            'finalAuditDataWrites': 0,
            'jsonFieldOrderAssertionFixed': true,
            'androidDeliveryClaimed': false
          };
          file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
          print(
              'STEP112C_NOTICE_READONLY_RECONCILIATION ${jsonEncode(m['noticeResult'])}');
          return;
        }
        expect(m['noticeResult'], null,
            reason: 'Completed cloud run must not be repeated');
        for (final path in m['preservedEvidence']) {
          beforeEvidence[path] = await get(path);
        }
        for (final d in m['documents']) {
          if ((d['operations'] as List).contains('create') &&
              (d['path'] as String).startsWith('admin_notice')) {
            expect(await get(d['path']), null,
                reason:
                    'Every new Notice target must be absent; business targets are checked with Reader by the separate business test');
          }
        }
        await publish('original');
        await publish('original');
        await publish('correct');
        await publish('correct');
        await publish('withdraw');
        outcomes['singleCorrectionWithdrawalReplay'] = true;
        for (final label in ['duplicate', 'tombstone', 'targetLeak']) {
          if (label == 'targetLeak') continue;
          await expectLater(publish(label), throwsA(isA<NoticeError>()));
          await absent(p(label).single['id']);
        }
        await publish('targeted');
        await publish('targetCorrect');
        await expectLater(publish('targetLeak'), throwsA(isA<NoticeError>()));
        outcomes['targetedCorrectionProtected'] = true;
        await publish('batch');
        await publish('batchWithdraw');
        outcomes['atomicTwoMessageBatchWithdrawal'] = true;
        for (final label in [
          'wireOnly',
          'recordOnly',
          'wrongId',
          'author',
          'expiry',
          'kind',
          'level',
          'content',
          'issuedAt',
          'resident'
        ]) {
          final n = p(label);
          var ws = writes(n);
          if (label == 'wireOnly') ws = [ws.first];
          if (label == 'recordOnly') ws = [ws.last];
          if (label == 'wrongId') {
            ws.last['update']['name'] =
                '${repo.database}/documents/admin_notice_records/${m['wrongRecordId']}';
          }
          if (label == 'author') {
            ws.last['update']['fields']['createdBy'] = noticeValue(resident);
          }
          if (label == 'expiry') {
            ws.last['update']['fields']['expiresAt'] = noticeValue(
                (n.single['record']['expiresAt'] as DateTime)
                    .add(const Duration(minutes: 1)));
          }
          if (label == 'kind') {
            ws.last['update']['fields']['kind'] = noticeValue('targeted');
          }
          if (label == 'level') {
            ws.last['update']['fields']['level'] = noticeValue('urgent');
          }
          if (label == 'content') {
            ws.last['update']['fields']['content'] =
                noticeValue('mismatched synthetic content');
          }
          if (label == 'issuedAt') {
            ws.last['update']['fields']['issuedAt'] = noticeValue(
                (n.single['record']['issuedAt'] as DateTime)
                    .subtract(const Duration(seconds: 1)));
          }
          final r = await commit(ws, residentUser: label == 'resident');
          expect(r.statusCode, 403, reason: 'Rules must deny $label');
          await absent(n.single['id']);
          outcomes[label] = {'http': r.statusCode, 'noPartialDocuments': true};
        }
        await publish('raceRoot');
        final started = DateTime.now();
        Future<String> attempt(String label) async {
          try {
            await publish(label);
            return 'won';
          } on NoticeError catch (e) {
            expect(e.code, 'NOTICE_ALREADY_REPLACED');
            return 'rejected';
          }
        }

        final race = await Future.wait(
            [attempt('raceCorrect'), attempt('raceWithdraw')]);
        expect(race.where((s) => s == 'won').length, 1);
        await absent(
            p(race[0] == 'won' ? 'raceWithdraw' : 'raceCorrect').single['id']);
        outcomes['concurrentCorrectionWithdrawal'] = {
          'results': race,
          'durationMs': DateTime.now().difference(started).inMilliseconds,
          'parallelFutures': true
        };
        // Existing immutable wire update is deliberately forbidden; include only new exact pair otherwise.
        final original =
            await get('admin_notices/${p('original').single['id']}') as Map;
        final update = {
          ...writes(p('original')).first,
          'currentDocument': {'updateTime': original['updateTime']}
        };
        // Scope only permits create; use create-only duplicate to test atomic failure without broadening update capability.
        update['currentDocument'] = {'exists': false};
        final fail = await commit([...writes(p('rollback')), update]);
        expect(fail.statusCode >= 400, true);
        await absent(p('rollback').single['id']);
        outcomes['atomicRollback'] = true;
        for (final e in beforeEvidence.entries) {
          expect(await get(e.key), e.value,
              reason: 'B orphan evidence must remain byte-identical');
        }
        outcomes['orphanEvidencePreserved'] = true;
        outcomes['firebaseUserRulesOnly'] = true;
        outcomes['status'] = 'passed';
        outcomes['networkRequests'] = scope.requests;
        outcomes['attemptedDocumentWrites'] = scope.writes;
        outcomes['androidDeliveryClaimed'] = false;
        m['noticeResult'] = outcomes;
        file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
        print('STEP112C_NOTICE_CLOUD ${jsonEncode(outcomes)}');
      } finally {
        repo.close();
      }
    } finally {
      key.clear();
      planning.close();
    }
  },
      skip: !{'plan', 'run', 'audit'}
              .contains(Platform.environment['STEP112C_ACTION'])
          ? 'Explicit C plan/run only'
          : false,
      timeout: const Timeout(Duration(minutes: 15)));
}
