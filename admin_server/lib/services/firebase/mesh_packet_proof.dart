import 'dart:typed_data';
import 'mesh_inflate.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

String meshHex(List<int> b) =>
    b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
List<int> meshSigningPadding(List<int> b) {
  final target =
      [256, 512, 1024, 2048].where((n) => b.length + 16 <= n).firstOrNull ??
      b.length;
  final n = target - b.length;
  return n > 0 && n <= 255 ? [...b, ...List.filled(n, n)] : b;
}

class MeshWirePacket {
  final List<int> _wirePayload, signature, preimage;
  final int? expandedSize;
  List<int>? _decodedPayload;
  List<int> get payload => _decodedPayload ??= expandedSize == null
      ? _wirePayload
      : inflateMeshPayload(_wirePayload, expandedSize!) ??
            (throw const FormatException('invalid bounded mesh deflate'));
  final String sender;
  final int type;
  MeshWirePacket(
    this._wirePayload,
    this.signature,
    this.preimage,
    this.sender,
    this.type, [
    this.expandedSize,
  ]);
  static MeshWirePacket? parse(Object? value) {
    if (value is! List<int> || value.length < 22 || value.length > 1024)
      return null;
    final b = Uint8List.fromList(value), v = ByteData.sublistView(b);
    final version = b[0], flags = b[11];
    if (![1, 2].contains(version) || (flags & 2) == 0 || (flags & 0xe0) != 0)
      return null;
    final h = version == 1 ? 14 : 16;
    if (b.length < h + 8) return null;
    final len = version == 1 ? v.getUint16(12) : v.getUint32(12);
    var o = h + 8;
    if ((flags & 1) != 0) o += 8;
    if ((flags & 8) != 0) {
      if (version != 2 || o >= b.length || b[o] == 0) return null;
      o += 1 + 8 * b[o];
    }
    if ((flags & 16) != 0) o++;
    final end = o + len;
    if (len > 1024 || end + 64 > b.length) return null;
    int? expanded;
    var payloadOffset = o;
    if ((flags & 4) != 0) {
      final count = version == 1 ? 2 : 4;
      if (len <= count || o + count > end) return null;
      expanded = version == 1 ? v.getUint16(o) : v.getUint32(o);
      if (expanded < 1 || expanded > meshMaxExpandedBytes) return null;
      payloadOffset += count;
    }
    final unsigned = b.sublist(0, end);
    unsigned[2] = 0;
    unsigned[11] &= ~2;
    return MeshWirePacket(
      b.sublist(payloadOffset, end),
      b.sublist(end, end + 64),
      meshSigningPadding(unsigned),
      meshHex(b.sublist(h, h + 8)),
      b[1],
      expanded,
    );
  }

  Future<bool> verify(List<int> pub) async {
    try {
      return await DartEd25519().verify(
        preimage,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(pub, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }
}

class MeshProof {
  final String status;
  final List<int>? signingKey;
  const MeshProof(this.status, [this.signingKey]);
}

Future<MeshProof> verifyMeshProof(Map<String, Object?> d) async {
  try {
    final a = MeshWirePacket.parse(d['announcement']),
        r = MeshWirePacket.parse(d['rawPacket']);
    if (a == null || r == null)
      return const MeshProof('missing_invalid_or_unsupported_wire');
    if (a.type != 1 ||
        r.type != 0x30 ||
        a.sender != r.sender ||
        r.sender != d['senderPeerId'])
      return const MeshProof('peer_binding_mismatch');
    final tlvs = <int, List<int>>{};
    var o = 0;
    final bytes = a.payload;
    while (o + 2 <= bytes.length) {
      final type = bytes[o++], size = bytes[o++];
      if (o + size > bytes.length || tlvs.containsKey(type))
        return const MeshProof('announcement_invalid');
      tlvs[type] = bytes.sublist(o, o + size);
      o += size;
    }
    final noise = tlvs[2], pub = tlvs[3];
    if (o != bytes.length ||
        noise == null ||
        pub == null ||
        noise.length != 32 ||
        pub.length != 32 ||
        meshHex(hash.sha256.convert(noise).bytes.sublist(0, 8)) != r.sender)
      return const MeshProof('peer_binding_mismatch');
    if (!await a.verify(pub) || !await r.verify(pub))
      return const MeshProof('signature_invalid');
    final p = r.payload;
    if (p.length < 14 || p[0] != 1 || p[1] != 3)
      return const MeshProof('payload_version_unsupported');
    final handle = meshHex(p.sublist(2, 8)), status = p[8], flags = p[9];
    final gps = (flags & 2) != 0;
    if (p.length != (gps ? 22 : 14) ||
        status > 3 ||
        status == 0 && (flags & 1) != 0 ||
        status == 3 && (flags & 1) == 0)
      return const MeshProof('payload_invalid');
    final view = ByteData.sublistView(Uint8List.fromList(p));
    final lat = gps ? view.getInt32(10) / 10000000 : null,
        lng = gps ? view.getInt32(14) / 10000000 : null,
        secs = view.getUint32(gps ? 18 : 10);
    if (lat != null && (lat.abs() > 90 || lng!.abs() > 180))
      return const MeshProof('payload_location_invalid');
    final t = d['reportTime'];
    final ms = t is DateTime
        ? t.millisecondsSinceEpoch
        : t is String
        ? DateTime.tryParse(t)?.millisecondsSinceEpoch
        : null;
    int? e7(Object? n) =>
        n is num && n.isFinite ? (n * 10000000 + 0.5).floor() : null;
    if (handle != d['reporterHandle'] ||
        ['安全', '輕傷', '重傷', '未宣告'][status] != d['status'] ||
        ((flags & 1) != 0) != d['sos'] ||
        ms == null ||
        ms ~/ 1000 != secs ||
        e7(lat) != e7(d['lat']) ||
        e7(lng) != e7(d['lng']))
      return const MeshProof('document_payload_mismatch');
    return MeshProof('signature_verified', pub);
  } catch (_) {
    return const MeshProof('malformed_evidence');
  }
}
