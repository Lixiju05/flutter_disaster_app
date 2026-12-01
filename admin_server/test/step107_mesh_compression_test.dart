import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/mesh_inflate.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'step106_mesh_reader_test.dart' show syntheticMesh;

void main() {
  final fixture =
      jsonDecode(
            File('test/support/step107_mesh_vectors.json').readAsStringSync(),
          )
          as Map;
  List<int> packet(String name) => base64Decode(fixture['packets'][name]);
  for (final name in ['rawV1', 'rawV2', 'zlibV1', 'storedV2']) {
    test(
      'Python signed $name Health Report and compressed ANNOUNCE verify using original wire bytes',
      () async {
        final data = syntheticMesh()
          ..['rawPacket'] = packet(name)
          ..['announcement'] = packet('announcement');
        expect((await verifyMeshProof(data)).status, 'signature_verified');
        final relay = List<int>.from(packet(name))..[2] = 1;
        data['rawPacket'] = relay;
        expect(
          (await verifyMeshProof(data)).status,
          'signature_verified',
          reason: 'TTL is not part of signing preimage',
        );
        data['rawPacket'] = (List<int>.from(packet(name))..[11] ^= 4);
        expect(
          (await verifyMeshProof(data)).status,
          isNot('signature_verified'),
        );
      },
    );
  }
  for (final name in [
    'truncated',
    'trailing',
    'underDeclared',
    'overDeclared',
    'zeroDeclared',
    'hugeDeclared',
    'bomb',
    'badChecksum',
  ]) {
    test('reject signed but invalid/unsafe compressed $name', () async {
      final data = syntheticMesh()
        ..['rawPacket'] = packet(name)
        ..['announcement'] = packet('announcement');
      expect((await verifyMeshProof(data)).status, isNot('signature_verified'));
    });
  }
  for (final sample in fixture['samples'] as List) {
    test(
      'strict RFC1951 ${sample['name']}: exact size, complete stream and bounded output',
      () {
        final data = base64Decode(sample['data']),
            raw = base64Decode(sample['raw']);
        expect(inflateMeshPayload(raw, data.length), data);
        expect(inflateMeshPayload([...raw, 0], data.length), null);
        expect(
          inflateMeshPayload(raw.sublist(0, raw.length - 1), data.length),
          null,
        );
        expect(inflateMeshPayload(raw, data.length - 1), null);
        expect(inflateMeshPayload(raw, data.length + 1), null);
        expect(inflateMeshPayload(raw, meshMaxExpandedBytes + 1), null);
      },
    );
  }
  test(
    'invalid and oversized inputs are rejected before native allocation',
    () {
      expect(inflateMeshPayload([], 1), null);
      expect(inflateMeshPayload(List.filled(1025, 0), 1), null);
      expect(inflateMeshPayload([7], 1), null); // reserved BTYPE
      expect(inflateMeshPayload([3], 1), null); // incomplete fixed block
    },
  );
}
