import 'package:flutter/material.dart';
import '../../core/repositories/cloud_admin_repository.dart';

class HelperIdentity extends StatelessWidget {
  final Map? aid;
  final bool compact;
  const HelperIdentity({super.key, required this.aid, this.compact = false});
  @override
  Widget build(BuildContext context) {
    final raw = aid?['helperUid'] ?? aid?['helperId'];
    final uid = raw is String || raw is num || raw is bool ? '$raw' : '';
    if (uid.isEmpty) return const Text('協助者識別碼：未提供');
    final firebase = aid?['helperIdentifierType'] == 'firebase_uid' &&
        aid?['helperUid'] is String;
    final label = firebase ? '協助者 UID' : '協助者識別碼（類型未確認）';
    final short = compact && uid.length > 14
        ? '${uid.substring(0, 10)}…${uid.substring(uid.length - 4)}'
        : uid;
    return Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (compact) Text('$label：$short') else SelectableText('$label：$uid'),
          if (!compact && firebase && aid?['helperProfileAvailable'] == true)
            TextButton(
                onPressed: () async {
                  try {
                    final user = await CloudAdminRepository().user(uid);
                    if (!context.mounted) return;
                    if (user.data['uid'] != uid)
                      throw const FormatException('識別碼不一致');
                    await showDialog<void>(
                        context: context,
                        builder: (c) => AlertDialog(
                                title: const Text('協助者用戶資料'),
                                content: SingleChildScrollView(
                                    child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                      SelectableText('UID：$uid'),
                                      Text('姓名：${user.data['name'] ?? '未提供'}'),
                                      Text(
                                          '居住區域：${user.data['area'] ?? '未提供'}'),
                                      Text(
                                          '聯絡電話：${user.data['phone'] ?? '未提供'}')
                                    ])),
                                actions: [
                                  TextButton(
                                      onPressed: () => Navigator.pop(c),
                                      child: const Text('關閉'))
                                ]));
                  } catch (e) {
                    if (context.mounted)
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('協助者資料讀取失敗：$e')));
                  }
                },
                child: const Text('查看用戶資料'))
        ]);
  }
}
