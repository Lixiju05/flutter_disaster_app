import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart';
import 'package:cryptography/dart.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;

Future<void> main() async {
  if (Platform.environment['LOCAL_MESH_DEMO_SEED'] != 'puli-demo' ||
      Platform.environment['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099')
    throw StateError('Explicit puli-demo localhost opt-in required');
  const project = 'demo-hucares-sos',
      database = 'puli-demo',
      root = 'projects/$project/databases/$database/documents';
  final endpoint = Uri.parse('http://127.0.0.1:9099/v1/$root:commit');
  final client = http.Client();
  final time = DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().millisecondsSinceEpoch ~/ 1000 * 1000,
    isUtc: true,
  );
  final writes = <Map<String, dynamic>>[];
  Future<void> create(String path, Map<String, Object?> data) async {
    final get = await client.get(
      Uri.parse('http://127.0.0.1:9099/v1/$root/$path'),
      headers: {'Authorization': 'Bearer owner'},
    );
    if (get.statusCode == 200) return;
    if (get.statusCode != 404) throw StateError('Local preflight failed');
    final fields = encodeFirestoreFields(data);
    for (final field in ['rawPacket', 'announcement', 'signingPublicKey']) {
      if (data[field] is List<int>)
        fields[field] = {'bytesValue': base64Encode(data[field] as List<int>)};
    }
    writes.add({
      'update': {'name': '$root/$path', 'fields': fields},
      'currentDocument': {'exists': false},
    });
  }

  try {
    final latestDemo =
        Platform.environment['LOCAL_MESH_DEMO_VARIANT'] == 'step115a';
    final finalDemo =
        latestDemo ||
        Platform.environment['LOCAL_MESH_DEMO_VARIANT'] == 'step115';
    for (
      var n = 0;
      n <
          (latestDemo
              ? 7
              : finalDemo
              ? 4
              : 2);
      n++
    ) {
      final hasGps = latestDemo
          ? n != 1
          : finalDemo
          ? n == 0 || n == 2
          : n == 0;
      final sos = latestDemo
          ? n != 2
          : finalDemo
          ? n < 2
          : n == 0;
      final status = latestDemo
          ? [2, 3, 1, 2, 2, 2, 2][n]
          : finalDemo
          ? [2, 3, 1, 0][n]
          : n == 0
          ? 2
          : 1;
      final seed = sha256
              .convert(
                utf8.encode(
                  'PUBLIC ${latestDemo
                      ? 'STEP115A'
                      : finalDemo
                      ? 'STEP115'
                      : 'STEP106'} PULI DEMO ONLY $n',
                ),
              )
              .bytes,
          noise = sha256
              .convert(utf8.encode('PUBLIC STEP106 NOISE ONLY $n'))
              .bytes;
      final pair = await DartEd25519().newKeyPairFromSeed(seed);
      final pub = (await pair.extractPublicKey()).bytes;
      final peer = sha256.convert(noise).bytes.sublist(0, 8);
      final handle = latestDemo
          ? [for (var i = 1; i <= 7; i++) '115c0000000$i'][n]
          : finalDemo
          ? ['115b00000001', '115b00000002', '115b00000003', '115b00000004'][n]
          : n == 0
          ? 'aabbccddeeff'
          : '112233445566';
      List<int> hex(String s) => [
        for (var i = 0; i < s.length; i += 2)
          int.parse(s.substring(i, i + 2), radix: 16),
      ];
      Future<List<int>> packet(int type, List<int> payload) async {
        final header = ByteData(14)
          ..setUint8(0, 1)
          ..setUint8(1, type)
          ..setUint8(2, 0)
          ..setUint64(3, time.millisecondsSinceEpoch)
          ..setUint8(11, 0)
          ..setUint16(12, payload.length);
        final body = [...header.buffer.asUint8List(), ...peer, ...payload];
        final signature = await DartEd25519().sign(
          meshSigningPadding(body),
          keyPair: pair,
        );
        body[2] = 7;
        body[11] = 2;
        return meshSigningPadding([...body, ...signature.bytes]);
      }

      final loc = ByteData(8)
        ..setInt32(0, 239520711)
        ..setInt32(4, 1209278490);
      final seconds = ByteData(4)
        ..setUint32(0, time.millisecondsSinceEpoch ~/ 1000);
      final health = [
        1,
        3,
        ...hex(handle),
        status,
        (hasGps ? 2 : 0) | (sos ? 1 : 0),
        if (hasGps) ...loc.buffer.asUint8List(),
        ...seconds.buffer.asUint8List(),
      ];
      final raw = await packet(0x30, health);
      final ann = await packet(1, [
        1,
        9,
        ...utf8.encode('synthetic'),
        2,
        32,
        ...noise,
        3,
        32,
        ...pub,
      ]);
      final report = <String, Object?>{
        'schemaVersion': 2,
        'reporterHandle': handle,
        'status': ['安全', '輕傷', '重傷', '未宣告'][status],
        'sos': sos,
        'lat': hasGps ? 23.9520711 : null,
        'lng': hasGps ? 120.927849 : null,
        'reportTime': time,
        'uploadedAt': time,
        'gatewayUid': 'puli-mesh-synthetic-gateway',
        'senderPeerId': meshHex(peer),
        'rawPacket': raw,
        'announcement': finalDemo || n == 0 ? ann : null,
      };
      if (latestDemo && n == 3) (report['rawPacket'] as List<int>)[25] ^= 1;
      if (latestDemo && n == 5) report['announcement'] = null;
      if (latestDemo && n == 6) (report['rawPacket'] as List<int>)[0] = 9;
      if (finalDemo &&
          !(latestDemo && [3, 5, 6].contains(n)) &&
          (await verifyMeshProof(report)).status != 'signature_verified')
        throw StateError('LOCAL_SEED_WIRE_INVALID');
      await create('mesh_reports/$handle', report);
      if (n == 0 || latestDemo && n == 2) {
        final uid = latestDemo
            ? (n == 0 ? 'puli-step115a-lin' : 'puli-step115a-chen')
            : finalDemo
            ? 'puli-step115-synthetic'
            : 'puli-mesh-synthetic';
        await create('reporter_handles/$uid/installations/$handle', {
          'reporterHandle': handle,
          'signingPublicKey': pub,
          'registeredAt': time,
        });
        await create('users/$uid', {
          'name': latestDemo ? (n == 0 ? '林予安（合成）' : '陳映蓉（合成）') : '離線展示居民（合成）',
          'phone': '測試資料不提供撥號',
          'area': '埔里鎮（合成展示）',
          'registeredAt': time,
        });
      }
      if (latestDemo && n == 4) {
        for (final uid in [
          'puli-step115a-conflict-a',
          'puli-step115a-conflict-b',
        ]) {
          await create('reporter_handles/$uid/installations/$handle', {
            'reporterHandle': handle,
            'signingPublicKey': pub,
            'registeredAt': time,
          });
        }
      }
    }
    if (writes.isNotEmpty) {
      final r = await client.post(
        endpoint,
        headers: {
          'Authorization': 'Bearer owner',
          'content-type': 'application/json',
        },
        body: jsonEncode({'writes': writes}),
      );
      if (r.statusCode != 200)
        throw StateError('Atomic local seed not confirmed');
    }
    print(
      jsonEncode({
        'environment': 'local_emulator',
        'project': project,
        'database': database,
        'createdDocuments': writes.length,
        'existingPreserved': true,
        'realDataUsed': false,
      }),
    );
  } finally {
    client.close();
  }
}
