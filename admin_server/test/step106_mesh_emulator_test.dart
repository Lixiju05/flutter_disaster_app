import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart';
import 'package:cryptography/dart.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'step106_mesh_reader_test.dart' show syntheticMesh, vectors;

class ScopedClient extends http.BaseClient {
  final http.Client inner = http.Client();
  final String project, token;
  ScopedClient(this.project, this.token);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.scheme != 'http' ||
        request.url.host != '127.0.0.1' ||
        request.url.port != 9099 ||
        !request.url.path.startsWith(
          '/v1/projects/$project/databases/(default)/documents',
        ))
      throw StateError('LOCAL_SCOPE_ONLY');
    request.headers['Authorization'] = 'Bearer $token';
    request.followRedirects = false;
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}

void main() {
  test(
    'local Gateway Rules: duplicate/older rejected, newer snapshot, identity, raw mask and pagination',
    () async {
      final project = 'demo-mesh106-${DateTime.now().millisecondsSinceEpoch}',
          root = 'http://127.0.0.1:9099/v1/projects';
      final path = 'projects/$project/databases/(default)/documents';
      final admin = http.Client();
      String token(String uid) {
        String encode(Map m) =>
            base64UrlEncode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
        return '${encode({'alg': 'none'})}.${encode({
          'sub': uid,
          'user_id': uid,
          'aud': project,
          'iss': 'https://securetoken.google.com/$project',
          'iat': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          'firebase': {'sign_in_provider': 'password'},
        })}.';
      }

      final rules = await admin.put(
        Uri.parse(
          'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules',
        ),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'rules': {
            'files': [
              {
                'name': 'firestore.rules',
                'content': File(
                  '../test/fixtures/admin_notice_peer.rules',
                ).readAsStringSync(),
              },
            ],
          },
        }),
      );
      expect(rules.statusCode, 200);
      Future<void> seed(String suffix, Map<String, dynamic> fields) async {
        final r = await admin.post(
          Uri.parse('$root/$project/databases/(default)/documents:commit'),
          headers: {
            'Authorization': 'Bearer owner',
            'content-type': 'application/json',
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {'name': '$path/$suffix', 'fields': fields},
                'currentDocument': {'exists': false},
              },
            ],
          }),
        );
        expect(r.statusCode, 200);
      }

      await seed('admins/synthetic-admin', {});
      await seed('reporter_handles/reporter/installations/aabbccddeeff', {
        'reporterHandle': {'stringValue': 'aabbccddeeff'},
        'signingPublicKey': {'bytesValue': vectors()['signingPublicKey']},
        'registeredAt': {
          'timestampValue': DateTime.now().toUtc().toIso8601String(),
        },
      });
      final data = syntheticMesh();
      final now = DateTime.fromMillisecondsSinceEpoch(
        (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
        isUtc: true,
      );
      final seedBytes = sha256
          .convert(utf8.encode('hucares-step106-public-test/sign'))
          .bytes;
      final signer = await DartEd25519().newKeyPairFromSeed(seedBytes);
      Future<void> updateTime(DateTime t) async {
        final raw = base64Decode(vectors()['rawPacket']);
        final body = Uint8List.fromList(raw.sublist(0, 44));
        ByteData.sublistView(
          body,
        ).setUint32(40, t.millisecondsSinceEpoch ~/ 1000);
        body[2] = 0;
        body[11] = 0;
        final sig = await DartEd25519().sign(
          meshSigningPadding(body),
          keyPair: signer,
        );
        body[2] = 7;
        body[11] = 2;
        data['rawPacket'] = meshSigningPadding([...body, ...sig.bytes]);
        data['reportTime'] = t;
      }

      Future<int> upload(String gateway) async {
        data['gatewayUid'] = gateway;
        final fields = encodeFirestoreFields(
          {...data}
            ..remove('rawPacket')
            ..remove('announcement')
            ..remove('uploadedAt'),
        );
        fields['rawPacket'] = {
          'bytesValue': base64Encode(data['rawPacket'] as List<int>),
        };
        fields['announcement'] = {'bytesValue': vectors()['announcement']};
        final r = await admin.post(
          Uri.parse('$root/$project/databases/(default)/documents:commit'),
          headers: {
            'Authorization': 'Bearer ${token(gateway)}',
            'content-type': 'application/json',
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name': '$path/mesh_reports/aabbccddeeff',
                  'fields': fields,
                },
                'updateTransforms': [
                  {
                    'fieldPath': 'uploadedAt',
                    'setToServerValue': 'REQUEST_TIME',
                  },
                ],
              },
            ],
          }),
        );
        return r.statusCode;
      }

      await updateTime(now);
      expect(await upload('gateway-one'), 200);
      expect(
        await upload('gateway-two'),
        403,
        reason: 'same packet via other gateway does not count twice',
      );
      await updateTime(now.subtract(const Duration(seconds: 1)));
      expect(
        await upload('gateway-two'),
        403,
        reason: 'old delayed report cannot overwrite latest',
      );
      await updateTime(now.add(const Duration(seconds: 1)));
      expect(await upload('gateway-two'), 200);
      final store = FirestoreSupplyStore(
        project: project,
        reader: ScopedClient(project, token('synthetic-admin')),
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final source = FirestoreMeshSource(store);
      final reader = MeshReportReader(source);
      final result = await reader.read({'type': 'getMeshReports', 'limit': 1});
      expect((result['data'] as List).length, 1);
      final r = (result['data'] as List).single;
      expect(r['gatewayUid'], 'gateway-two');
      expect(r['uid'], 'reporter');
      expect(r['signatureStatus'], 'signature_verified');
      expect(
        r['reportTime'],
        now.add(const Duration(seconds: 1)).toIso8601String(),
      );
      expect(r['eventId'], null);
      expect(jsonEncode(result), isNot(contains('bytesValue')));
      expect(r.containsKey('rawPacket'), false);
      final resident = FirestoreSupplyStore(
        project: project,
        reader: ScopedClient(project, token('resident')),
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      await expectLater(
        FirestoreMeshSource(resident).get('aabbccddeeff'),
        throwsA(anything),
      );
      final noGps = {
        ...data,
        'reporterHandle': '112233445566',
        'lat': null,
        'lng': null,
      };
      final f = encodeFirestoreFields(
        noGps
          ..remove('rawPacket')
          ..remove('announcement'),
      );
      f['rawPacket'] = {'bytesValue': vectors()['rawPacket']};
      f['announcement'] = {'nullValue': null};
      await seed('mesh_reports/112233445566', f);
      final page1 = await reader.read({'type': 'getMeshReports', 'limit': 1});
      expect(page1['nextPageToken'], isNotNull);
      final page2 = await reader.read({
        'type': 'getMeshReports',
        'limit': 1,
        'pageToken': page1['nextPageToken'],
      });
      expect((page2['data'] as List).length, 1);
      expect(
        (page1['data'] as List).single['reporterHandle'],
        isNot((page2['data'] as List).single['reporterHandle']),
      );
      resident.close();
      store.close();
      admin.close();
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Explicit local Emulator required'
        : false,
  );
}
