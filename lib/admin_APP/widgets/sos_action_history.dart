import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';
import '../../core/taiwan_time.dart';

class SosActionHistory extends StatefulWidget {
  final String eventId;
  final String? healthUid;
  const SosActionHistory({super.key, required this.eventId, this.healthUid});
  @override
  State<SosActionHistory> createState() => _SosActionHistoryState();
}

class _SosActionHistoryState extends State<SosActionHistory> {
  final rows = <dynamic>[];
  String? next, error;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final r = await AdminApiClient.shared.post({
        'type': widget.healthUid == null
            ? 'getSosEventActions'
            : 'getHealthReportActions',
        if (widget.healthUid == null)
          'sosEventId': widget.eventId
        else
          'uid': widget.healthUid,
        if (next != null) 'pageToken': next
      });
      if (mounted)
        setState(() {
          rows.addAll(r['data']['actions']);
          next = r['data']['nextPageToken'];
          error = null;
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Divider(),
        const Text('SOS 處理紀錄', style: TextStyle(fontWeight: FontWeight.bold)),
        if (loading) const LinearProgressIndicator(),
        if (error != null)
          Text('處理紀錄讀取失敗：$error', style: const TextStyle(color: Colors.red)),
        if (rows.isEmpty && !loading && error == null) const Text('尚無處理紀錄'),
        for (final a in rows)
          SelectableText('${taiwanTime(a['actedAt'] ?? a['createdAt'])} ${{
            'startSosEventProcessing',
            'startHealthReportProcessing'
          }.contains(a['action']) ? '開始處理' : {
              'completeSosEventProcessing',
              'completeHealthReportProcessing'
            }.contains(a['action']) ? '完成處理' : '其他操作'}\n管理員 UID：${a['actorFirebaseUid'] ?? '未提供'}${a['note'] == null ? '' : '\n備註：${a['note']}'}'),
        if (next != null)
          TextButton(
              onPressed: loading ? null : load, child: const Text('更多處理紀錄'))
      ]);
}
