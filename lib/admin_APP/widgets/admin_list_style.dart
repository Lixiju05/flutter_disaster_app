import '../../core/api_config.dart';
import 'package:flutter/material.dart';

/// Shared emergency-list actions, also used by health and supply lists.
class AdminListAction extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final Color color;
  final bool filled;
  const AdminListAction(this.label,
      {super.key,
      required this.onPressed,
      this.color = const Color(0xFF2563EB),
      this.filled = false});
  bool get _writes => ['開始', '完成', '出庫', '收貨', '新增', '補貨', '刪除', '編輯', '取消申請']
      .any(label.contains);
  @override
  Widget build(BuildContext context) => Tooltip(
      message: ApiConfig.businessWritesDisabled && _writes
          ? '目前環境為唯讀，無法變更資料'
          : onPressed == null
              ? '目前狀態不允許此操作'
              : label,
      child: Semantics(
          button: true,
          enabled: onPressed != null &&
              !(ApiConfig.businessWritesDisabled && _writes),
          child: Opacity(
              opacity: onPressed == null ||
                      (ApiConfig.businessWritesDisabled && _writes)
                  ? .45
                  : 1,
              child: Material(
                  color: filled ? color : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                      onTap: ApiConfig.businessWritesDisabled && _writes
                          ? null
                          : onPressed,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                          padding: EdgeInsets.symmetric(
                              horizontal: 14, vertical: filled ? 8 : 7),
                          decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              border: filled
                                  ? null
                                  : Border.all(
                                      color: color.withValues(alpha: .4))),
                          child: Text(label,
                              style: TextStyle(color: filled ? Colors.white : color, fontSize: 14, fontWeight: FontWeight.w700))))))));
}

class AdminStatusTag extends StatelessWidget {
  final String label;
  final String? status;
  const AdminStatusTag(this.label, {super.key, this.status});
  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      '重傷' => const Color(0xFFDC2626),
      '安全' ||
      'completed' ||
      'received' ||
      'fulfilled' =>
        const Color(0xFF16A34A),
      'processing' || 'delivered' => const Color(0xFF2563EB),
      'not_required' ||
      'resident_closed' ||
      'cancelled' ||
      'withdrawn' =>
        const Color(0xFF64748B),
      _ => const Color(0xFFD97706),
    };
    return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: color.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withValues(alpha: .18))),
        child: Text(label,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w700)));
  }
}

/// A viewport dock reserves space so decorative artwork cannot cover controls.
class AdminViewport extends StatelessWidget {
  final Widget content, mascot;
  const AdminViewport({super.key, required this.content, required this.mascot});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final dock = box.maxHeight < 800 ? 80.0 : 104.0;
        return Stack(children: [
          Positioned.fill(bottom: dock, child: content),
          Positioned(
              right: 18,
              bottom: 4,
              width: dock * .7,
              height: dock - 8,
              child: IgnorePointer(child: mascot)),
        ]);
      });
}

class AdminCountStrip extends StatelessWidget {
  final Map<String, int> counts;
  final Map<String, String> labels;
  final String? selected;
  final ValueChanged<String?> onSelected;
  const AdminCountStrip(
      {super.key,
      required this.counts,
      required this.labels,
      required this.selected,
      required this.onSelected});
  @override
  Widget build(BuildContext context) => Container(
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE5E7EB))),
      clipBehavior: Clip.antiAlias,
      child: Row(children: [
        for (final entry in labels.entries)
          Expanded(
              child: InkWell(
                  onTap: () =>
                      onSelected(entry.key == 'all' ? null : entry.key),
                  child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                          color: (selected ?? 'all') == entry.key
                              ? const Color(0xFFEFF6FF)
                              : Colors.transparent,
                          border: Border(
                              bottom: BorderSide(
                                  width: 3,
                                  color: (selected ?? 'all') == entry.key
                                      ? const Color(0xFF2563EB)
                                      : Colors.transparent))),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${counts[entry.key] ?? 0}',
                                style: const TextStyle(
                                    fontSize: 22,
                                    color: Color(0xFF2563EB),
                                    fontWeight: FontWeight.w700)),
                            Text(entry.value,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ]))))
      ]));
}
