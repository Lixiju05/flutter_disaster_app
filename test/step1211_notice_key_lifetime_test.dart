// Synthetic signing material only. No formal key or file picker access.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  late NoticeSigningKey key;
  late List<int> public;
  setUp(() async {
    final seed = List<int>.filled(32, 23);
    final pair = await noticeEd.newKeyPairFromSeed(seed);
    public = (await pair.extractPublicKey()).bytes;
    key = await NoticeSigningKey.load(noticeId(seed), 1, {1: noticeId(public)});
  });
  tearDown(() => key.clear());
  test('signing batch clears key before preview and signed retry needs no key',
      () async {
    final signed = await key.useOnce((signer) async => [
          await signer.sign(List<int>.filled(40, 1)),
          await signer.sign(List<int>.filled(40, 2)),
        ]);
    expect(key.loaded, false);
    for (final wire in signed) {
      expect(await verifyNotice(wire, public), true);
    }
    await expectLater(
        key.sign(List<int>.filled(40, 3)), throwsA(isA<NoticeError>()));
  });
  test('failed batch clears the key before error handling', () async {
    await expectLater(key.useOnce<void>((signer) async {
      await signer.sign(List<int>.filled(40, 1));
      throw StateError('synthetic signing failure');
    }), throwsStateError);
    expect(key.loaded, false);
  });
}
