import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_compose.dart';
import '../admin_server/lib/services/firebase/staging_v2_scope.dart';

class NoticeHttpAudit extends http.BaseClient {
  final http.Client inner;
  final calls = <Map<String, Object?>>[];
  NoticeHttpAudit(this.inner);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) async {
    final path = r.url.path.split('/documents').last;
    final group =
        path.startsWith('/') ? path.substring(1).split('/').first : 'root';
    final reply = await inner.send(r);
    calls.add({
      'method': r.method,
      'collection': group,
      'rpc': r.url.path.contains(':') ? r.url.path.split(':').last : 'get',
      'http': reply.statusCode
    });
    return reply;
  }

  @override
  void close() => inner.close();
}

class ApprovedStageNotice extends NoticeRepository {
  final Map<String, dynamic> manifest;
  ApprovedStageNotice(this.manifest,
      {required super.client,
      required super.tokenProvider,
      required super.uidProvider,
      required super.verifyAdmin})
      : super(live: false);
  @override
  String get database => stagingV2Database;
  @override
  String get base => 'https://firestore.googleapis.com/v1/$database/documents';
  @override
  Map<int, String> get publicKeys =>
      Map<String, dynamic>.from(manifest['noticeTestPublicKeys'])
          .map((k, v) => MapEntry(int.parse(k), v as String));
}

Map<String, dynamic> jwtFile(String path, String uid) {
  final file = File(path);
  if (!file.isAbsolute ||
      file.lengthSync() > 16384 ||
      file
          .resolveSymbolicLinksSync()
          .contains('${Platform.pathSeparator}.git${Platform.pathSeparator}'))
    throw StateError('STAGING_TOKEN_FILE_REJECTED');
  final token = file.readAsStringSync().trim();
  final p = token.split('.');
  if (p.length != 3) throw StateError('FIREBASE_ID_TOKEN_REQUIRED');
  final h =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(p[0]))));
  final c =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(p[1]))));
  if (h['alg'] != 'RS256' ||
      c['aud'] != 'hucares-staging' ||
      c['iss'] != 'https://securetoken.google.com/hucares-staging' ||
      c['sub'] != uid ||
      c['exp'] is! int ||
      c['exp'] <= DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60)
    throw StateError('STAGING_ID_TOKEN_REJECTED');
  return {
    'token': token
  }; // Firebase / backend verifies signatures, never SA OAuth.
}

void main() {
  test(
      'approved staging-only Notice verified subset, with explicit replacement/withdrawal blockers',
      () async {
    final f = File('admin_server/docs/step112b_approved_manifest.json');
    final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    expect(m['project'], 'hucares-staging');
    expect(m['database'], '(default)');
    if (m['noticeResult'] is Map && m['noticeResult']['status'] == 'passed') {
      print('STEP112B_NOTICE_PREVIOUSLY_VERIFIED_NO_NEW_CLOUD_WRITES');
      return;
    }
    final admin = m['identities']['adminUid'] as String,
        resident = m['identities']['residentUid'] as String;
    final token = jwtFile(
            Platform.environment['STAGING_ADMIN_TOKEN_FILE']!, admin)['token']
        as String;
    final residentToken = jwtFile(
        Platform.environment['STAGING_RESIDENT_TOKEN_FILE']!,
        resident)['token'] as String;
    final plain = http.Client();
    Future<void> verify() async {
      final r = await plain.post(Uri.parse('http://127.0.0.1:8088/'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token'
          },
          body: jsonEncode({'type': 'getFirebaseUsers', 'limit': 1}));
      expect(r.statusCode, 200,
          reason: 'Backend must verify real Firebase account and admin_roles');
    }

    final pub = Map<String, dynamic>.from(m['noticeTestPublicKeys'])
        .map((k, v) => MapEntry(int.parse(k), v as String));
    // A temporary planning repo has no network capability: composing never signs in.
    final planning = ApprovedStageNotice(m,
        client: http.Client(),
        tokenProvider: () => token,
        uidProvider: () => admin,
        verifyAdmin: verify);
    final seed = (await Sha256()
            .hash(utf8.encode('PUBLIC STAGING NOTICE TEST ONLY/${m['runId']}')))
        .bytes;
    final key = await NoticeSigningKey.load(noticeId(seed), 1, pub);
    List<Map<String, dynamic>> decode(List rows) => [
          for (final row in rows)
            {
              'id': row['id'],
              'wire': Uint8List.fromList(base64Decode(row['wireBase64'])),
              'record': noticeFields(row['recordFields'])
            }
        ];
    Map<String, dynamic> encode(Map n) => {
          'id': n['id'],
          'wireBase64': base64Encode(n['wire']),
          'recordFields':
              (n['record'] as Map).map((k, v) => MapEntry(k, noticeValue(v)))
        };
    Future<List<int>> recipientSeed(int n) async => (await Sha256().hash(
            utf8.encode('PUBLIC STAGING TEST ONLY/${m['runId']}/notice$n')))
        .bytes;
    final devices = <Map<String, dynamic>>[
      for (final d in m['devices'])
        {
          'uid': resident,
          'reporterHandle': d['handle'],
          'noticePublicKey':
              Uint8List.fromList(noticeHex(d['noticePublicKeyHex']))
        }
    ];
    if (m['noticePlan'] == null) {
      final expiry = DateTime.now().toUtc().add(const Duration(hours: 1));
      Future<List<Map<String, dynamic>>> make(String content,
              {bool targeted = false,
              List<Map<String, dynamic>> ds = const [],
              String? replaces}) =>
          composeNotices(
              repo: planning,
              key: key,
              level: 2,
              content: content,
              expiry: expiry,
              targeted: targeted,
              devices: ds,
              uids: targeted ? [resident] : [],
              handles: targeted
                  ? ds.map((d) => d['reporterHandle'] as String).toList()
                  : [],
              replaces: replaces,
              publicKeys: pub);
      final b = await make('Staging 合成廣播，非正式災情');
      final d = await make('Staging 六裝置定向測試', targeted: true, ds: devices);
      final h = await make('Staging Handle 指定測試',
          targeted: true, ds: [devices.first]);
      final c = await make('Staging 廣播更正', replaces: b.single['id']);
      final duplicate = await make('Staging 不得重複更正', replaces: b.single['id']);
      final w = await make('', replaces: c.single['id']);
      final hc = await make('Staging 加密定向更正',
          targeted: true, ds: [devices.first], replaces: h.single['id']);
      final revoke = <Map<String, dynamic>>[];
      for (final n in d) {
        // V1 withdrawal is a signed empty broadcast tombstone, including a targeted original.
        // It exposes no original content; encrypted targeted corrections remain separate.
        revoke.addAll(await make('', replaces: n['id']));
      }
      final denied = await make('Staging 未授權拒絕探針');
      final atomic = [
        ...await make('Staging 原子回滾A'),
        ...await make('Staging 原子回滾B')
      ];
      final all = {
        'broadcast': b,
        'directed': d,
        'handle': h,
        'correction': c,
        'duplicate': duplicate,
        'withdraw': w,
        'targetCorrection': hc,
        'revokeBatch': revoke,
        'denied': denied,
        'atomic': atomic
      };
      m['noticePlan'] = {
        for (final e in all.entries) e.key: e.value.map(encode).toList()
      };
      final docs = m['documents'] as List;
      for (final n in all.values.expand((v) => v)) {
        docs.add({
          'path': 'admin_notices/${n['id']}',
          'operations': n['id'] == atomic.last['id']
              ? ['get', 'create', 'update']
              : ['get', 'create'],
          'allowedFields': ['wire', 'expiresAt', 'createdBy', 'createdAt'],
          'identity': 'firebase_admin_id_token',
          'purpose':
              'signed test wire; update only used for intentional failed precondition atomic probe'
        });
        docs.add({
          'path': 'admin_notice_records/${n['id']}',
          'operations': ['get', 'create'],
          'allowedFields': [...(n['record'] as Map).keys, 'createdAt'],
          'identity': 'firebase_admin_id_token',
          'purpose': 'same-commit test audit record; not a delivery claim'
        });
      }
      docs.add({
        'path': 'admin_notices/${d.first['id']}/receipts/$resident',
        'operations': ['get', 'create', 'update'],
        'allowedFields': ['deliveredAt', 'readAt', 'via'],
        'identity': 'firebase_resident_id_token',
        'purpose': 'SYNTHETIC_TOOL_RECEIPT_NOT_ANDROID_DELIVERY'
      });
      f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m),
          flush: true);
    }
    final audit = NoticeHttpAudit(http.Client());
    final scopes = StagingV2Transport(audit, m, userIdentity: true);
    final repo = ApprovedStageNotice(m,
        client: scopes,
        tokenProvider: () => token,
        uidProvider: () => admin,
        verifyAdmin: verify);
    final plans = {
      for (final e in (m['noticePlan'] as Map).entries) e.key: decode(e.value)
    };
    try {
      await verify();
      await repo.authorize();
      final resolved = await repo
          .resolve([resident], [(m['devices'] as List).first['handle']]);
      expect(resolved.devices.length, 6);
      expect(
          resolved.devices
              .map((d) => base64Encode(d['noticePublicKey']))
              .toSet()
              .length,
          6);
      final b = plans['broadcast']!;
      await repo.publish(b);
      await repo.publish(b);
      final d = plans['directed']!;
      expect(d.length, 2);
      await repo.publish(d);
      await repo.publish(d);
      expect((await repo.batchRecords(d.first['record']['batchId'])).length, 2);
      for (final n in d) {
        expect(await verifyNotice(n['wire'], noticeHex(pub[1]!)), true);
      }
      final originalIndex = (m['devices'] as List).indexWhere((x) =>
          x['handle'] ==
          d.first['record']['recipientDevices'].first['reporterHandle']);
      expect(
          await openNotice(d.first['wire'], await recipientSeed(originalIndex)),
          'Staging 六裝置定向測試');
      expect(await openNotice(d.first['wire'], List.filled(32, 71)), null);
      final h = plans['handle']!;
      await repo.publish(h);
      var replacementsVerified = false;
      String? replacementBlocker;
      try {
        await repo.publish(plans['correction']!, replaced: [b.single['id']]);
        await expectLater(
            repo.publish(plans['duplicate']!, replaced: [b.single['id']]),
            throwsA(isA<NoticeError>()));
        await repo.publish(plans['withdraw']!,
            replaced: [plans['correction']!.single['id']]);
        await repo
            .publish(plans['targetCorrection']!, replaced: [h.single['id']]);
        expect(
            await openNotice(plans['targetCorrection']!.single['wire'],
                await recipientSeed(0)),
            'Staging 加密定向更正');
        await repo.publish(plans['revokeBatch']!,
            replaced: [for (final n in d) n['id']]);
        replacementsVerified = true;
      } on NoticeError catch (e) {
        if (e.code != 'NOTICE_RULES_DENIED') rethrow;
        replacementBlocker =
            'FIREBASE_USER_READWRITE_TRANSACTION_HTTP_403_NO_SA_FALLBACK';
      }
      final denied = plans['denied']!.single;
      final negative = await scopes.post(Uri.parse('${repo.base}:commit'),
          headers: {
            'Authorization': 'Bearer $residentToken',
            'Content-Type': 'application/json'
          },
          body: jsonEncode({
            'writes': [
              repo.create('admin_notices', denied['id'], {
                'wire': denied['wire'],
                'expiresAt': denied['record']['expiresAt'],
                'createdBy': admin
              })
            ]
          }));
      expect(negative.statusCode, 403);
      final atomic = plans['atomic']!;
      // A prior user-ID-token epoch-precondition probe unexpectedly created these
      // two synthetic wires. Preserve them, report the discrepancy, never clean
      // or manufacture matching history to conceal it.
      var retainedProbeNotices = 0;
      for (final n in atomic) {
        final old = await repo.request('GET', '/admin_notices/${n['id']}',
            missing: true);
        if (old != null) retainedProbeNotices++;
      }
      expect(retainedProbeNotices, 2,
          reason: 'Reconcile exact prior probe before further writes');
      final rollbackCandidate = plans['duplicate']!.single;
      expect(
          await repo.request('GET', '/admin_notices/${rollbackCandidate['id']}',
              missing: true),
          null);
      final forbiddenExisting =
          await repo.request('GET', '/admin_notices/${atomic.last['id']}');
      final failed = await scopes.post(Uri.parse('${repo.base}:commit'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json'
          },
          body: jsonEncode({
            'writes': [
              repo.create('admin_notices', rollbackCandidate['id'], {
                'wire': rollbackCandidate['wire'],
                'expiresAt': rollbackCandidate['record']['expiresAt'],
                'createdBy': admin
              }),
              {
                ...repo.create('admin_notices', atomic.last['id'], {
                  'wire': atomic.last['wire'],
                  'expiresAt': atomic.last['record']['expiresAt'],
                  'createdBy': admin
                }),
                'currentDocument': {
                  'updateTime': forbiddenExisting['updateTime']
                }
              }
            ]
          }));
      expect(failed.statusCode, 403,
          reason:
              'Rules forbid updating an existing immutable wire; no IAM fallback');
      expect(
          await repo.request('GET', '/admin_notices/${rollbackCandidate['id']}',
              missing: true),
          null,
          reason: 'Valid companion create must roll back atomically');
      final receipt = await scopes.post(Uri.parse('${repo.base}:commit'),
          headers: {
            'Authorization': 'Bearer $residentToken',
            'Content-Type': 'application/json'
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name':
                      '${repo.database}/documents/admin_notices/${d.first['id']}/receipts/$resident',
                  'fields': {
                    'deliveredAt': noticeValue(DateTime.now().toUtc()),
                    'readAt': noticeValue(DateTime.now().toUtc()),
                    'via': noticeValue('firestore')
                  }
                },
                'currentDocument': {'exists': false}
              }
            ]
          }));
      expect(receipt.statusCode, 200);
      expect((await repo.receipts(d.first['id'])).length, 1);
      final history = await repo.history();
      expect(
          history.where((n) => n['id'] == b.single['id']).single['replacement'],
          replacementsVerified ? isNotNull : isNull);
      m['noticeResult'] = {
        'status': replacementsVerified ? 'passed' : 'partial',
        'project': 'hucares-staging',
        'publishedMessages': replacementsVerified ? 9 : 4,
        'replacementAndWithdrawalVerified': replacementsVerified,
        'replacementBlocker': replacementBlocker,
        'nonAdminHttp': negative.statusCode,
        'atomicFailureHttp': failed.statusCode,
        'atomicCompanionCreateAbsent': true,
        'priorUnexpectedEpochProbeHttp': 200,
        'priorUnpairedSyntheticProbeWiresRetained': retainedProbeNotices,
        'targetBatches': 2,
        'deviceCount': 6,
        'outsiderCannotDecrypt': true,
        'signaturesVerified': true,
        'syntheticReceipts': 1,
        'androidDeliveryClaimed': false,
        'iamUsedForPublish': false,
        'keyType': 'independent_public_synthetic_test_only'
      };
      f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m),
          flush: true);
      print(jsonEncode(m['noticeResult']));
    } catch (_) {
      print(jsonEncode({
        'status': 'notice_stopped',
        'httpTrace': audit.calls,
        'secretsLogged': false
      }));
      rethrow;
    } finally {
      key.clear();
      planning.close();
      repo.close();
      plain.close();
    }
  },
      skip: Platform.environment['STEP112B_CLOUD_APPROVED'] != 'hucares-staging'
          ? 'Explicit staging-only cloud authorization and new Auth session required'
          : false,
      timeout: const Timeout(Duration(minutes: 8)));
}
