import '../services/admin_notice/notice_repository.dart';
import 'package:flutter/material.dart';
import '../widgets/admin_notice_panel.dart';
import '../services/admin_api_client.dart';
import '../../core/taiwan_time.dart';

class NotificationPage extends StatefulWidget {
  final NoticeRepository? noticeRepository;
  const NotificationPage({super.key, this.noticeRepository});
  @override
  State<NotificationPage> createState() => _NotificationPageState();
}

class _NotificationPageState extends State<NotificationPage> {
  List<dynamic> rows = [];
  String? next, error;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool more = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final r = await AdminApiClient.shared.post({
        'type': 'getSentNotifications',
        'limit': 25,
        if (more && next != null) 'pageToken': next
      });
      final d = r['data'];
      final page = d is List ? d : (d['notifications'] ?? d['records'] ?? []);
      if (mounted)
        setState(() {
          rows = more ? [...rows, ...page] : List<dynamic>.from(page);
          next = d is Map ? d['nextPageToken'] : r['nextPageToken'];
          error = null;
        });
    } catch (_) {
      if (mounted) setState(() => error = '舊版通知紀錄讀取失敗，請重新整理。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AdminNoticePanel(
      repository: widget.noticeRepository,
      legacyHistory: Column(children: [
        const Padding(
            padding: EdgeInsets.all(12),
            child: Text('舊版紀錄不具備 V1 簽章或手機送達證明，只提供查閱。')),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(error!, style: const TextStyle(color: Colors.red)),
        TextButton(
            onPressed: busy ? null : () => load(),
            child: const Text('重新整理舊版紀錄')),
        Expanded(
            child: rows.isEmpty && !busy && error == null
                ? const Center(child: Text('目前沒有舊版通知紀錄'))
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (c, i) {
                      final r = rows[i] as Map;
                      return Card(
                          color: Colors.white,
                          child: ListTile(
                              title: Text('${r['title'] ?? '通知'}'),
                              subtitle: Text(
                                  '${r['body'] ?? r['content'] ?? ''}\n${taiwanTime(r['createdAt'] ?? r['publishedAt'])}'),
                              trailing: const Text('舊版紀錄')));
                    })),
        if (next != null)
          TextButton(
              onPressed: busy ? null : () => load(more: true),
              child: const Text('載入更多舊版紀錄')),
      ]));
}
