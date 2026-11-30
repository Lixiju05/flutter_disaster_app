import '../../../core/hosted_capability.dart';
import 'dart:typed_data';
import 'notice_wire.dart';
import 'notice_repository.dart';

Future<List<Map<String, dynamic>>> composeNotices(
    {required NoticeRepository repo,
    required NoticeSigningKey key,
    required int level,
    required String content,
    required DateTime expiry,
    required bool targeted,
    List<String> uids = const [],
    List<String> handles = const [],
    List<Map<String, dynamic>> devices = const [],
    String? replaces,
    Map<int, String> publicKeys = noticePublicKeys}) async {
  final issued = DateTime.now().toUtc();
  if (targeted && devices.isEmpty)
    throw const NoticeError('NOTICE_RECIPIENT_HAS_NO_DEVICE');
  final batches =
      targeted ? noticeBatches(devices) : [<Map<String, dynamic>>[]];
  final result = <Map<String, dynamic>>[];
  final batchId =
      HostedCapability.profile ? HostedCapability.noticeId() : newNoticeId();
  for (var i = 0; i < batches.length; i++) {
    final id = i == 0
        ? batchId
        : HostedCapability.profile
            ? HostedCapability.noticeId()
            : newNoticeId();
    final group = batches[i];
    final wire = await buildNotice(
        key: key,
        keyId: 1,
        level: level,
        messageId: id,
        issuedAt: issued.millisecondsSinceEpoch,
        expiresAt: expiry.millisecondsSinceEpoch,
        content: content,
        replaces: replaces,
        recipients: [
          for (final d in group) List<int>.from(d['noticePublicKey'])
        ]);
    if (!await verifyNotice(wire, noticeHex(publicKeys[1]!)))
      throw const NoticeError('NOTICE_SIGNATURE_INVALID');
    result.add({
      'id': id,
      'wire': Uint8List.fromList(wire),
      'record': {
        'kind': targeted ? 'targeted' : 'broadcast',
        'level': ['info', 'important', 'urgent'][level - 1],
        'content': content,
        'issuedAt': issued,
        'expiresAt': expiry.toUtc(),
        'replaces': replaces,
        'batchId': batchId,
        'createdBy': repo.uid,
        if (targeted) ...{
          'recipientUids': uids,
          'recipientHandles': handles,
          'recipientCount': group.length,
          'recipientDevices': group
        }
      }
    });
  }
  return result;
}
