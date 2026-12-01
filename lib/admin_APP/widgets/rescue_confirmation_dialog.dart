import 'package:flutter/material.dart';

const rescueConfirmationLabels = {
  'phone': '已電話聯繫確認',
  'onsite': '已由現場人員確認',
  'helper_report': '已由協助者回報確認',
  'hospital': '已確認用戶送醫',
  'other': '其他確認方式'
};
Future<Map<String, String>?> confirmRescueCompletion(BuildContext context,
    {String initialNote = ''}) async {
  final note = TextEditingController(text: initialNote);
  String? method;
  final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (c) => StatefulBuilder(
          builder: (c, update) => AlertDialog(
                  title: const Text('確認救援結果'),
                  content: SizedBox(
                      width: 440,
                      child: SingleChildScrollView(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('請依實際確認結果結案；有人提供協助或用戶更新健康狀態，不代表救援已完成。'),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                            isExpanded: true,
                            decoration: const InputDecoration(
                                labelText: '確認方式',
                                border: OutlineInputBorder()),
                            value: method,
                            items: [
                              for (final e in rescueConfirmationLabels.entries)
                                DropdownMenuItem(
                                    value: e.key, child: Text(e.value))
                            ],
                            onChanged: (v) => update(() => method = v)),
                        const SizedBox(height: 12),
                        TextField(
                            controller: note,
                            maxLength: 400,
                            maxLines: 3,
                            decoration: const InputDecoration(
                                labelText: '處理備註（其他方式請補充）',
                                border: OutlineInputBorder()),
                            onChanged: (_) => update(() {}))
                      ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('取消')),
                    ElevatedButton(
                        onPressed: method == null ||
                                method == 'other' && note.text.trim().isEmpty
                            ? null
                            : () => Navigator.pop(c, {
                                  'confirmationMethod': method!,
                                  'note':
                                      '[救援確認：${rescueConfirmationLabels[method]}]${note.text.trim().isEmpty ? '' : '\n${note.text.trim()}'}'
                                }),
                        child: const Text('確認完成'))
                  ])));
  // Dispose after the route's closing animation no longer references the field.
  await Future<void>.delayed(const Duration(milliseconds: 350));
  note.dispose();
  return result;
}
