import 'package:flutter/material.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import '../../core/models/cloud_admin_models.dart';
import 'user_avatar.dart';

class NoticeRecipients extends StatefulWidget {
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  final bool enabled, expand;
  const NoticeRecipients(
      {super.key,
      required this.selected,
      required this.onChanged,
      this.enabled = true,
      this.expand = false});
  @override
  State<NoticeRecipients> createState() => _NoticeRecipientsState();
}

class _NoticeRecipientsState extends State<NoticeRecipients> {
  final search = TextEditingController();
  List<CloudUser> rows = [];
  final names = <String, String>{};
  String? next, error;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load({bool more = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final p = await CloudAdminRepository().users(
          limit: 100,
          keyword: search.text.trim(),
          pageToken: more ? next : null);
      if (!mounted) return;
      setState(() {
        rows = more ? [...rows, ...p.rows] : p.rows;
        next = p.next;
        error = null;
        for (final u in p.rows)
          names[u.uid] = u.data['name'] as String? ?? '姓名未提供';
      });
    } catch (_) {
      if (mounted) setState(() => error = '用戶清單讀取失敗，請重新整理；登入失效時請重新登入。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget list(Widget child) => widget.expand
      ? Expanded(
          child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE5E7EB))),
              child: child))
      : SizedBox(height: 240, child: child);
  void toggle(String uid, bool selected) {
    final next = selected
        ? {...widget.selected, uid}
        : ({...widget.selected}..remove(uid));
    if (next.length > 100) {
      setState(() => error = '最多選擇100位收件者');
      return;
    }
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
            controller: search,
            onSubmitted: (_) => load(),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(
                  tooltip: '搜尋用戶',
                  onPressed: busy ? null : () => load(),
                  icon: const Icon(Icons.search)),
              hintText: '輸入完整姓名搜尋',
              filled: true,
              fillColor: Colors.white,
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: Color(0xFFE5E7EB))),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: Color(0xFFE5E7EB))),
            )),
        const SizedBox(height: 10),
        Text('已選 ${widget.selected.length} / 100 人（可複選）',
            style: const TextStyle(
                fontWeight: FontWeight.w600, color: Color(0xFF475569))),
        const SizedBox(height: 6),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(error!, style: const TextStyle(color: Colors.red)),
        list(rows.isEmpty && !busy
            ? const Center(child: Text('沒有符合條件的用戶'))
            : ListView.separated(
                itemCount: rows.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, color: Color(0xFFF1F5F9)),
                itemBuilder: (c, i) {
                  final u = rows[i],
                      name = u.data['name'] as String? ?? '姓名未提供';
                  return Container(
                      color: widget.selected.contains(u.uid)
                          ? const Color(0xFFF0F6FF)
                          : i.isEven
                              ? Colors.white
                              : const Color(0xFFF8FAFC),
                      child: CheckboxTheme(
                        data: const CheckboxThemeData(
                            shape: CircleBorder(),
                            side: BorderSide(
                                color: Color(0xFFCBD5E1), width: 1.5)),
                        child: CheckboxListTile(
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 4),
                          value: widget.selected.contains(u.uid),
                          onChanged: !widget.enabled
                              ? null
                              : (v) => toggle(u.uid, v == true),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Row(children: [
                            UserAvatar(name: name, index: i),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Tooltip(
                                      message: '用戶代號 ${u.uid}',
                                      child: Text(name,
                                          style: TextStyle(
                                              fontWeight: FontWeight.w700,
                                              color: UserAvatar.colorFor(i)))),
                                  Text(
                                      '${u.data['phone'] ?? '電話未提供'}　${u.data['area'] ?? '區域未提供'}',
                                      style: const TextStyle(
                                          color: Color(0xFF64748B),
                                          fontSize: 13)),
                                ]))
                          ]),
                        ),
                      ));
                },
              )),
        if (next != null)
          TextButton(
              onPressed: busy ? null : () => load(more: true),
              child: const Text('載入更多用戶')),
      ]);
}
