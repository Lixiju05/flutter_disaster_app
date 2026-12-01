import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_repository.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';
import 'step112c_notice_rules_test.dart' show userToken;

void main() {
  test(
      'finite Notice gate: pairing, UID, quota, atomic replacement, six devices, revocation',
      () async {
    if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099')
      throw StateError('EXPLICIT_LOOPBACK_REQUIRED');
    HttpOverrides.global = null;
    final m = jsonDecode(File('test/fixtures/controlled_notice_scope.json')
        .readAsStringSync()) as Map;
    final project = 'demo-nbp-${DateTime.now().millisecondsSinceEpoch}';
    final db = 'projects/$project/databases/(default)',
        admin = m['adminUid'] as String;
    final root = 'http://127.0.0.1:9099/v1/$db/documents';
    final c = http.Client();
    final ids = (m['noticeIds'] as List).cast<String>();
    final seed =
        (await Sha256().hash(utf8.encode('cares-admin-notice-test/admin')))
            .bytes;
    final key = await NoticeSigningKey.load(
        noticeId(seed), 1, {1: m['noticePublicKey']});
    final issued = DateTime.now().toUtc(),
        expiry = DateTime.now().toUtc().add(const Duration(hours: 2));
    Map<String, dynamic> create(String path, Map fields) => {
          'update': {
            'name': '$db/documents/$path',
            'fields': fields.map((k, v) =>
                MapEntry(k, v is bool ? {'booleanValue': v} : noticeValue(v)))
          },
          'currentDocument': {'exists': false},
          'updateTransforms': [
            {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'}
          ],
        };
    Future<http.Response> commit(List<Map<String, dynamic>> writes,
            {String? uid, bool owner = false}) =>
        c.post(Uri.parse('$root:commit'),
            headers: {
              'content-type': 'application/json',
              'authorization': owner
                  ? 'Bearer owner'
                  : 'Bearer ${userToken(project, uid ?? admin)}'
            },
            body: jsonEncode({'writes': writes}));
    Future<List<Map<String, dynamic>>> pair(String id,
        {String? replaces,
        String? batchId,
        List<List<int>> devices = const []}) async {
      final content = replaces == null ? 'STEP115BPLUS Rules synthetic' : '';
      final wire = await buildNotice(
          key: key,
          keyId: 1,
          level: 2,
          messageId: id,
          issuedAt: issued.millisecondsSinceEpoch,
          expiresAt: expiry.millisecondsSinceEpoch,
          content: content,
          replaces: replaces,
          recipients: devices);
      final record = <String, dynamic>{
        'kind': devices.isEmpty ? 'broadcast' : 'targeted',
        'level': 'important',
        'content': content,
        'issuedAt': issued,
        'expiresAt': expiry,
        'replaces': replaces,
        'batchId': batchId ?? id,
        'createdBy': admin,
        if (devices.isNotEmpty) ...{
          'recipientUids': ['synthetic-recipient'],
          'recipientHandles': [],
          'recipientCount': devices.length,
          'recipientDevices': [
            for (final p in devices)
              {
                'uid': 'synthetic-recipient',
                'reporterHandle': 'synthetic',
                'noticePublicKey': p
              }
          ]
        }
      };
      return [
        create('admin_notices/$id', {
          'wire': Uint8List.fromList(wire),
          'expiresAt': expiry,
          'createdBy': admin
        }),
        create('admin_notice_records/$id', record)
      ];
    }

    try {
      final load = await c.put(
          Uri.parse(
              'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'rules': {
              'files': [
                {
                  'name': 'firestore.rules',
                  'content': File('test/fixtures/controlled_notice.rules')
                      .readAsStringSync()
                }
              ]
            }
          }));
      expect(load.statusCode, 200);
      final gate = 'admin_deployment_runs/${m['runId']}';
      expect(
          (await commit([
            create('admins/$admin', {}),
            create(gate, {
              'runId': m['runId'],
              'adminUid': admin,
              'enabled': true,
              'expiresAt': expiry.add(const Duration(hours: 1)),
              'noticeIds': ids
            })
          ], owner: true))
              .statusCode,
          200);
      final original = await pair(ids[0]);
      expect((await commit(original)).statusCode, 200);
      expect((await commit(original)).statusCode, anyOf(403, 409));
      final orphan = await pair(ids[1]);
      expect((await commit([orphan.first])).statusCode, 403);
      expect((await commit([orphan.last])).statusCode, 403);
      expect((await commit(await pair(newNoticeId()))).statusCode, 403);
      expect(
          (await commit(await pair(ids[2]), uid: 'resident')).statusCode, 403);
      final mismatch = await pair(ids[3]);
      mismatch[1]['update']['name'] =
          '$db/documents/admin_notice_records/${ids[4]}';
      expect((await commit(mismatch)).statusCode, 403);
      final withdrawal = await pair(ids[5], replaces: ids[0]);
      final guard =
          create('admin_notice_records/${ids[0]}/replacements/current', {
        'schemaVersion': 1,
        'replacementIds': [ids[5]],
        'batchId': ids[5],
        'createdBy': admin
      });
      expect((await commit(withdrawal)).statusCode, 403);
      expect((await commit([...withdrawal, guard])).statusCode, 200);
      final again = await pair(ids[6], replaces: ids[0]);
      expect(
          (await commit([
            ...again,
            create('admin_notice_records/${ids[0]}/replacements/current', {
              'schemaVersion': 1,
              'replacementIds': [ids[6]],
              'batchId': ids[6],
              'createdBy': admin
            })
          ]))
              .statusCode,
          anyOf(403, 409));
      final devices = [
        for (var i = 0; i < 6; i++)
          (await (await noticeX.newKeyPair()).extractPublicKey()).bytes
      ];
      final batch = [
        ...await pair(ids[7], devices: devices.take(5).toList()),
        ...await pair(ids[8],
            batchId: ids[7], devices: devices.skip(5).toList())
      ];
      expect((await commit(batch)).statusCode, 200);
      expect(
          (await commit([
            {'delete': '$db/documents/admin_notices/${ids[0]}'}
          ]))
              .statusCode,
          403);
      expect(
          (await commit([
            {
              'update': {
                'name': '$db/documents/$gate',
                'fields': {
                  'enabled': {'booleanValue': false}
                }
              },
              'updateMask': {
                'fieldPaths': ['enabled']
              },
              'currentDocument': {'exists': true}
            }
          ]))
              .statusCode,
          403);
      expect(
          (await commit([
            {
              'update': {
                'name': '$db/documents/$gate',
                'fields': {
                  'enabled': {'booleanValue': false}
                }
              },
              'updateMask': {
                'fieldPaths': ['enabled']
              },
              'currentDocument': {'exists': true}
            }
          ], owner: true))
              .statusCode,
          200);
      expect((await commit(await pair(ids[9]))).statusCode, 403);
      final absent = await c.get(Uri.parse('$root/admin_notices/${ids[9]}'),
          headers: {'authorization': 'Bearer owner'});
      expect(absent.statusCode, 404);
      print(
          'STEP115BPLUS_RULES: finite gate, 15 assertions, isolated Emulator; no cloud writes');
    } finally {
      key.clear();
      c.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
