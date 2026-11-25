import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';
import 'helper_identity.dart';

class MutualAidSummary extends StatelessWidget {
  final String uid, reportId;
  const MutualAidSummary(
      {super.key, required this.uid, required this.reportId});
  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
      future: AdminApiClient.shared
          .post({'type': 'getHealthReportHandling', 'uid': uid}),
      builder: (context, s) {
        if (s.hasError)
          return const Text('互助資訊讀取失敗，請重新查詢。',
              style: TextStyle(color: Colors.red));
        if (!s.hasData) return const Text('讀取互助資訊…');
        final d = s.data!['data'] as Map;
        final aid = d['mutualAid'] as Map?;
        if (d['handling']?['reportId'] != reportId || aid == null)
          return const Text('尚無可確認的同事件互助資訊。');
        final state = {
          'waiting': '等待協助',
          'accepted': '協助中',
          'done': '已協助完成'
        }[aid['taskStatus']];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('社區互助：${state ?? '尚未提供進度'}'),
          HelperIdentity(aid: aid),
          if (aid['taskStatus'] == 'done') const Text('協助者回報完成；不代表管理端已結案。'),
          const Text('互助接受／完成時間未同步；與管理員處理進度分開。')
        ]);
      });
}
