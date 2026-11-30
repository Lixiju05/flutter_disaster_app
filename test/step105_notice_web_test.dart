import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  test('actual browser pure Dart verifies and decrypts Python targeted V2',
      () async {
    const wireHex =
        '010201020f1e2d3c4b5a6978000001a160e85000000001a161562d000000000000000000a722369abb0be24a97efa8dba00415b782bd5cd532f5e8f95987deb52161d90002b043ecb010281c9b3254bda912b5c0b8301862853f0abf819378c981bb379ff31070f1252eaeb19ecd088fb1bd9143ce43fb345512ecf908e41ec2e45803d25bea94f03a26de91c2192764c31b4e8b6eb843ea2414803cdaa677b4324f0050264e816da8b115eab31257532f764ffd206d987e2c08186fe49189cc8f9c68eb3b19dd9a3aef555d8a1c7a5b7237a4f26a436230b849125eb14fb732fed8ea7eb2e6449ee9b545e158b8a68e24b6e4cc687ed7268cb41dfd34f59918328a56cbb2237ecacd35555446cb428df5e6fc4b95b6590d8f0342f1a3c729c0f03e58540d';
    const publicHex =
        '10f835a2f82b877a2c1c705ef3c71d3640a40b4e39f6ca4197c17eaefb05a176';
    final seed = (await Sha256()
            .hash(utf8.encode('cares-admin-notice-test/recipient-1')))
        .bytes;
    expect(await verifyNotice(noticeHex(wireHex), noticeHex(publicHex)), true);
    expect(await openNotice(noticeHex(wireHex), seed), "救援人員約 10 分鐘內抵達，請留在原地");
    final header = noticeHeader(
        kind: 1,
        keyId: 1,
        level: 1,
        messageId: '1234567890abcdef',
        issuedAt: 1790000000000,
        expiresAt: 1790000001000);
    expect(header.length, 36);
  });
}
