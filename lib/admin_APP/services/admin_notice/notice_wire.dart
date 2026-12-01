import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

class NoticeError implements Exception {
  final String code;
  const NoticeError(this.code);
  @override
  String toString() => '$code：${switch (code) {
        'NOTICE_ADMINS_ROLE_REQUIRED' => '目前帳號缺少通訊組公告角色；請負責人核對 admins，不會自動授權',
        'NOTICE_STAGING_WRITES_DISABLED' => 'Staging 介面目前為唯讀，公告異動停用',
        'NOTICE_ATOMIC_RULES_LIMIT' => '本次安全規則最多允許兩則公告原子發布，請縮小本次對象範圍',
        'NOTICE_RULES_DENIED' => '公告存取被 Security Rules 拒絕，不會改用服務帳號繞過',
        'NOTICE_RECIPIENT_HAS_NO_DEVICE' => '有指定對象沒有有效收件裝置，本批沒有發布',
        'NOTICE_KEY_NOT_PUBLISHED' => '所選私鑰與此環境核准的 keyId 公鑰不符',
        'NOTICE_LIVE_WRITES_DISABLED' => '正式唯讀模式禁止公告異動',
        'NOTICE_ALREADY_REPLACED' => '原公告已被更正或撤回，請重新整理',
        _ => '操作未確認，請保留相同批次並核對狀態'
      }}';
}

List<int> noticeHex(String s) {
  if (!RegExp(r'^[0-9a-f]+$').hasMatch(s) || s.length.isOdd)
    throw const NoticeError('NOTICE_HEX_INVALID');
  return [
    for (var i = 0; i < s.length; i += 2)
      int.parse(s.substring(i, i + 2), radix: 16)
  ];
}

String noticeId(List<int> b) =>
    b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
List<int> noticeRandom(int n) =>
    List.generate(n, (_) => Random.secure().nextInt(256));
String newNoticeId() {
  while (true) {
    final id = noticeId(noticeRandom(8));
    if (id != '0000000000000000') return id;
  }
}

// Production keyId 0x01 rotated by its owner; test keys are configured separately.
const noticePublicKeys = {
  1: 'dada83f076380720009b348a533b2e42ffe0cd91d2418719acb2e4a757e8c579'
};
// Pure Dart algorithms, including Flutter Web; never WebCrypto fallbacks.
final noticeEd = DartEd25519();
final noticeX = DartX25519();
final noticeAes = DartAesGcm.with256bits();
final noticeKdf = DartHkdf(hmac: DartHmac.sha256(), outputLength: 40);
const noticeContext = 'CARES-ADMIN-NOTICE-v1';

class NoticeSigningKey {
  Uint8List? _seed;
  NoticeSigningKey._(this._seed);
  static Future<NoticeSigningKey> load(
      String text, int keyId, Map<int, String> publicKeys) async {
    final value = text.trim();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value))
      throw const NoticeError('NOTICE_PRIVATE_KEY_FORMAT');
    final seed = Uint8List.fromList(noticeHex(value));
    try {
      final pair = await noticeEd.newKeyPairFromSeed(seed);
      final pub = await pair.extractPublicKey();
      if (noticeId(pub.bytes) != publicKeys[keyId])
        throw const NoticeError('NOTICE_KEY_NOT_PUBLISHED');
      return NoticeSigningKey._(seed);
    } catch (_) {
      seed.fillRange(0, seed.length, 0);
      rethrow;
    }
  }

  bool get loaded => _seed != null;

  /// One signing batch may contain multiple device chunks; clear before preview
  /// or network publication, including failed or cancelled signing work.
  Future<T> useOnce<T>(Future<T> Function(NoticeSigningKey key) action) async {
    try {
      return await action(this);
    } finally {
      clear();
    }
  }

  void clear() {
    _seed?.fillRange(0, _seed!.length, 0);
    _seed = null;
  }

  Future<List<int>> sign(List<int> unsigned) async {
    final seed = _seed;
    if (seed == null) throw const NoticeError('NOTICE_KEY_REQUIRED');
    final pair = await noticeEd.newKeyPairFromSeed(seed);
    final signature = await noticeEd
        .sign([...utf8.encode(noticeContext), ...unsigned], keyPair: pair);
    return [...unsigned, ...signature.bytes];
  }
}

Future<bool> verifyNotice(List<int> wire, List<int> pub) async {
  if (wire.length < 100) return false;
  try {
    return await noticeEd.verify(
        [...utf8.encode(noticeContext), ...wire.sublist(0, wire.length - 64)],
        signature: Signature(wire.sublist(wire.length - 64),
            publicKey: SimplePublicKey(pub, type: KeyPairType.ed25519)));
  } catch (_) {
    return false;
  }
}

List<int> noticeHeader(
    {required int kind,
    required int keyId,
    required int level,
    required String messageId,
    required int issuedAt,
    required int expiresAt,
    String? replaces}) {
  if (![1, 2].contains(kind) ||
      keyId < 1 ||
      keyId > 255 ||
      ![1, 2, 3].contains(level) ||
      !RegExp(r'^[a-f0-9]{16}$').hasMatch(messageId) ||
      messageId == '0000000000000000' ||
      replaces == messageId ||
      expiresAt <= issuedAt ||
      expiresAt - issuedAt > 86400000 ||
      issuedAt < 0 ||
      expiresAt > 9007199254740991)
    throw const NoticeError('NOTICE_HEADER_INVALID');
  final prior = replaces ?? '0000000000000000';
  if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(prior))
    throw const NoticeError('NOTICE_REPLACES_INVALID');
  final bytes = BytesBuilder()
    ..add([1, kind, keyId, level])
    ..add(noticeHex(messageId));
  for (final time in [issuedAt, expiresAt]) {
    final b = ByteData(8)
      ..setUint32(0, time ~/ 4294967296, Endian.big)
      ..setUint32(4, time % 4294967296, Endian.big);
    bytes.add(b.buffer.asUint8List());
  }
  bytes.add(noticeHex(prior));
  return bytes.toBytes();
}

Future<List<int>> buildNotice(
    {required NoticeSigningKey key,
    required int keyId,
    required int level,
    required String messageId,
    required int issuedAt,
    required int expiresAt,
    required String content,
    String? replaces,
    List<List<int>> recipients = const [],
    List<int>? testEphemeralSeed,
    List<int>? testContentKey,
    List<int>? testNonce,
    bool preserveTestOrder = false}) async {
  final body = utf8.encode(content);
  if (body.length > 300 ||
      body.isEmpty && (replaces == null || recipients.isNotEmpty))
    throw const NoticeError('NOTICE_CONTENT_INVALID');
  if (recipients.length > 5 ||
      recipients.any((r) => r.length != 32) ||
      recipients.map(noticeId).toSet().length != recipients.length)
    throw const NoticeError('NOTICE_RECIPIENTS_INVALID');
  final hdr = noticeHeader(
      kind: recipients.isEmpty ? 1 : 2,
      keyId: keyId,
      level: level,
      messageId: messageId,
      issuedAt: issuedAt,
      expiresAt: expiresAt,
      replaces: replaces);
  if (recipients.isEmpty) return key.sign([...hdr, ...body]);
  final ephemeral = testEphemeralSeed == null
      ? await noticeX.newKeyPair()
      : await noticeX.newKeyPairFromSeed(testEphemeralSeed);
  final ep = await ephemeral.extractPublicKey();
  final ck = testContentKey ?? noticeRandom(32),
      nonce = testNonce ?? noticeRandom(12);
  final order = [...recipients];
  if (!preserveTestOrder) order.shuffle(Random.secure());
  final entries = <int>[];
  for (final pub in order) {
    final shared = await noticeX.sharedSecretKey(
        keyPair: ephemeral,
        remotePublicKey: SimplePublicKey(pub, type: KeyPairType.x25519));
    final sharedBytes = await shared.extractBytes();
    if (sharedBytes.every((b) => b == 0))
      throw const NoticeError('NOTICE_RECIPIENT_KEY_INVALID');
    final okm = await noticeKdf.deriveKey(
        secretKey: shared,
        nonce: noticeHex(messageId),
        info: [
          ...utf8.encode('$noticeContext/recipient'),
          ...ep.bytes,
          ...pub
        ]);
    final bytes = await okm.extractBytes();
    entries.addAll([
      ...bytes.sublist(0, 8),
      for (var i = 0; i < 32; i++) ck[i] ^ bytes[8 + i]
    ]);
  }
  final box = await noticeAes.encrypt(body,
      secretKey: SecretKey(ck), nonce: nonce, aad: hdr);
  return key.sign([
    ...hdr,
    ...ep.bytes,
    order.length,
    ...entries,
    ...nonce,
    ...box.cipherText,
    ...box.mac.bytes
  ]);
}

Future<String?> openNotice(List<int> wire, List<int> recipientSeed) async {
  final hdr = wire.sublist(0, 36), body = wire.sublist(36, wire.length - 64);
  final pair = await noticeX.newKeyPairFromSeed(recipientSeed);
  final pub = await pair.extractPublicKey();
  final shared = await noticeX.sharedSecretKey(
      keyPair: pair,
      remotePublicKey:
          SimplePublicKey(body.sublist(0, 32), type: KeyPairType.x25519));
  final okm = await noticeKdf.deriveKey(
      secretKey: shared,
      nonce: hdr.sublist(4, 12),
      info: [
        ...utf8.encode('$noticeContext/recipient'),
        ...body.sublist(0, 32),
        ...pub.bytes
      ]);
  final k = await okm.extractBytes();
  final count = body[32], end = 33 + 40 * body[32];
  for (var i = 0; i < count; i++) {
    final entry = body.sublist(33 + 40 * i, 73 + 40 * i);
    var diff = 0;
    for (var n = 0; n < 8; n++) {
      diff |= k[n] ^ entry[n];
    }
    if (diff != 0) continue;
    final ck = [for (var n = 0; n < 32; n++) entry[8 + n] ^ k[8 + n]];
    final ciphertext = body.sublist(end + 12);
    return utf8.decode(await noticeAes.decrypt(
        SecretBox(ciphertext.sublist(0, ciphertext.length - 16),
            nonce: body.sublist(end, end + 12),
            mac: Mac(ciphertext.sublist(ciphertext.length - 16))),
        secretKey: SecretKey(ck),
        aad: hdr));
  }
  return null;
}

List<List<T>> noticeBatches<T>(List<T> items) {
  if (items.isEmpty) return [];
  final n = (items.length + 4) ~/ 5,
      base = items.length ~/ n,
      extra = items.length % n;
  var offset = 0;
  return List.generate(n, (i) {
    final size = base + (i < extra ? 1 : 0);
    final group = items.sublist(offset, offset + size);
    offset += size;
    return group;
  });
}
