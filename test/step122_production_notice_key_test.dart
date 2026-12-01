import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  test('production key 0x01 matches the owner-approved rotation', () {
    expect(noticePublicKeys, const {
      1: 'dada83f076380720009b348a533b2e42ffe0cd91d2418719acb2e4a757e8c579',
    });
    expect(
        noticePublicKeys.values,
        isNot(contains(
            'daf8fb8beae09327662cb4ad1c3505f3c45fba6af9c13d7c61e79827f9b312a4')));
  });
  test('synthetic signing identity cannot load as production', () async {
    final pair = await noticeEd.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    await expectLater(
        NoticeSigningKey.load(noticeId(seed), 1, noticePublicKeys),
        throwsA(isA<NoticeError>()));
  });
  test('explicit synthetic identity still loads and clears', () async {
    final pair = await noticeEd.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    final public = noticeId((await pair.extractPublicKey()).bytes);
    final key = await NoticeSigningKey.load(noticeId(seed), 1, {1: public});
    expect(key.loaded, isTrue);
    key.clear();
    expect(key.loaded, isFalse);
  });
}
