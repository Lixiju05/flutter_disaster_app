import '../../core/api_config.dart';
import '../../core/taiwan_time.dart';
import 'package:flutter/material.dart';

String communityMetric(Map<String, dynamic>? data, String key) =>
    data?['overview']?['metrics']?[key]?.toString() ?? '未確認';
bool validCommunityGps(Object? a, Object? b) =>
    a is num &&
    b is num &&
    a.isFinite &&
    b.isFinite &&
    a.abs() <= 90 &&
    b.abs() <= 180 &&
    !(a == 0 && b == 0);

class CommunitySummary extends StatelessWidget {
  final Map<String, dynamic>? data;
  final VoidCallback onHealth, onSos, onSupply;
  final VoidCallback? onDonations;
  const CommunitySummary(
      {super.key,
      required this.data,
      this.onDonations,
      required this.onHealth,
      required this.onSos,
      required this.onSupply});
  @override
  Widget build(BuildContext context) {
    final overview = data?['overview'] as Map?;
    final health = overview?['healthCounts'] as Map?;
    final errors = overview?['errors'] as Map?;
    return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('用戶健康與待處理事項',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, children: [
            for (final entry in const {
              'safe': '安全',
              'injured': '輕傷',
              'critical': '重傷',
              'undeclared': '未宣告（SOS）',
              'unknown': '缺資料／未知'
            }.entries)
              ActionChip(
                  label: Text('${entry.value}：${health?[entry.key] ?? '未確認'}'),
                  onPressed: onHealth)
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, children: [
            ActionChip(
                label: Text(
                    'SOS待救援：${!ApiConfig.liveReadonly && data?['statisticsStatus'] == 'ok' ? data?['activeCounts']?['pending'] : '未接入'}'),
                onPressed: onSos),
            ActionChip(
                label: Text(
                    'SOS處理中：${!ApiConfig.liveReadonly && data?['statisticsStatus'] == 'ok' ? data?['activeCounts']?['processing'] : '未接入'}'),
                onPressed: onSos),
            ActionChip(
                label: Text(
                    '待處理物資申請：${communityMetric(data, 'pendingSupplyRequests')}'),
                onPressed: onSupply),
            ActionChip(
                label: Text(
                    '待確認收貨：${communityMetric(data, 'pendingPledgeReceipts')}'),
                onPressed: onDonations ?? onSupply),
          ]),
          if (errors != null && errors.isNotEmpty)
            Text(
                '部分全庫統計無法確認：${errors.entries.map((e) => '${e.key}: ${e.value}').join('；')}',
                style: const TextStyle(color: Colors.red)),
          Text('統計快照：${taiwanTime(overview?['readTime'])}；健康為用戶最新回報，非即時定位。',
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
        ]));
  }
}
