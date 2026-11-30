import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

Future<List<int>> seed(String name) async =>
    (await Sha256().hash(utf8.encode('cares-admin-notice-test/$name'))).bytes;
void main() {
  final vectors = (jsonDecode(
          File('test/fixtures/admin_notice_vectors.json').readAsStringSync())
      as List);
  Map fields(String prefix) => vectors
      .firstWhere((r) => (r['title'] as String).startsWith(prefix))['fields'];
  late NoticeSigningKey key;
  late Map<int, String> pubs;
  setUp(() async {
    final pair = await noticeEd.newKeyPairFromSeed(await seed('admin'));
    pubs = {1: noticeId((await pair.extractPublicKey()).bytes)};
    key = await NoticeSigningKey.load(noticeId(await seed('admin')), 1, pubs);
  });
  tearDown(() => key.clear());
  for (final n in [1, 2, 3, 4, 5]) {
    test('Python V$n signature ${n == 4 ? 'rejects tampering' : 'matches'}',
        () async {
      expect(
          await verifyNotice(
              noticeHex(fields('V$n')['payload']), noticeHex(pubs[1]!)),
          n != 4);
    });
  }
  for (final n in [2, 5]) {
    test('Python V$n every recipient decrypts; outsider cannot', () async {
      final f = fields('V$n'), wire = noticeHex(f['payload']);
      for (var i = 1; i <= (n == 2 ? 2 : 5); i++) {
        expect(await openNotice(wire, await seed('recipient-$i')),
            f['content (UTF-8)']);
      }
      expect(await openNotice(wire, await seed('outsider')), null);
    });
  }
  for (final n in [1, 2, 3, 5]) {
    test('Dart creates byte-identical Python V$n', () async {
      final f = fields('V$n');
      final order = n == 2 ? [1, 2] : [4, 1, 5, 3, 2];
      final wire = await buildNotice(
          key: key,
          keyId: 1,
          level: n == 1 || n == 3
              ? 3
              : n == 2
                  ? 2
                  : 3,
          messageId: f['messageId'],
          issuedAt: f['issuedAt'],
          expiresAt: f['expiresAt'],
          content: f['content (UTF-8)'] ?? '',
          replaces: f['replaces'],
          recipients: n == 2 || n == 5
              ? [
                  for (final i in order)
                    (await (await noticeX
                                .newKeyPairFromSeed(await seed('recipient-$i')))
                            .extractPublicKey())
                        .bytes
                ]
              : [],
          testEphemeralSeed: n == 2 || n == 5
              ? await seed(n == 5 ? 'v5-ephemeral' : 'ephemeral')
              : null,
          testContentKey: n == 2 || n == 5
              ? await seed(n == 5 ? 'v5-content-key' : 'content-key')
              : null,
          testNonce: n == 2 || n == 5
              ? (await seed(n == 5 ? 'v5-nonce' : 'nonce')).sublist(0, 12)
              : null,
          preserveTestOrder: true);
      expect(noticeId(wire), f['payload']);
    });
  }
  test(
      'wrong key, cleared key, content byte cap, expiry cap and recipient duplicates rejected',
      () async {
    await expectLater(
        NoticeSigningKey.load(
            noticeId(await seed('admin')), 1, noticePublicKeys),
        throwsA(isA<NoticeError>()));
    Future<List<int>> build(String content,
            {int duration = 1000, List<List<int>> recipients = const []}) =>
        buildNotice(
            key: key,
            keyId: 1,
            level: 1,
            messageId: newNoticeId(),
            issuedAt: 10000,
            expiresAt: 10000 + duration,
            content: content,
            recipients: recipients);
    await expectLater(build('中' * 101), throwsA(isA<NoticeError>()));
    await expectLater(
        build('x', duration: 86400001), throwsA(isA<NoticeError>()));
    final r = (await (await noticeX.newKeyPair()).extractPublicKey()).bytes;
    await expectLater(
        build('x', recipients: [r, r]), throwsA(isA<NoticeError>()));
    key.clear();
    await expectLater(build('x'), throwsA(isA<NoticeError>()));
  });
  test('invalid low-order recipient and wrong public key rejected', () async {
    final wire = noticeHex(fields('V1')['payload']);
    expect(await verifyNotice(wire, noticeHex(noticePublicKeys[1]!)), false);
    await expectLater(
        buildNotice(
            key: key,
            keyId: 1,
            level: 1,
            messageId: newNoticeId(),
            issuedAt: 10000,
            expiresAt: 11000,
            content: 'x',
            recipients: [List<int>.filled(32, 0)]),
        throwsA(anything));
  });
  test('balanced batches 6 -> 3+3; random IDs unique nonzero', () {
    expect(
        noticeBatches(List.generate(6, (i) => i)).map((e) => e.length), [3, 3]);
    expect(List.generate(100, (_) => newNoticeId()).toSet().length, 100);
  });
}
