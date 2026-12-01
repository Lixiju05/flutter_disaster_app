import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';
import '../../core/taiwan_time.dart';
import 'cloud_supply_panels.dart' show supplyActionLabel;

class InventoryMovementDialog extends StatefulWidget {
  final String itemId, itemName;
  const InventoryMovementDialog(
      {super.key, required this.itemId, required this.itemName});
  @override
  State<InventoryMovementDialog> createState() =>
      _InventoryMovementDialogState();
}

class _InventoryMovementDialogState extends State<InventoryMovementDialog> {
  final rows = <Map<String, dynamic>>[];
  final scroll = ScrollController();
  String? next, error;
  bool busy = false, loaded = false;
  final cursors = <String>{};
  @override
  void initState() {
    super.initState();
    scroll.addListener(maybeMore);
    load();
  }

  void maybeMore() {
    if (scroll.hasClients && scroll.position.extentAfter < 160 && next != null)
      load();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (busy || loaded && next == null) return;
    if (next != null && cursors.contains(next)) {
      setState(() => error = '載入游標重複，請關閉後重新查詢');
      return;
    }
    setState(() => busy = true);
    final cursor = next;
    try {
      final r = await AdminApiClient.shared.post({
        'type': 'getInventoryMovements',
        'itemId': widget.itemId,
        'limit': 25,
        if (cursor != null) 'pageToken': cursor
      });
      if (!mounted) return;
      setState(() {
        if (cursor != null) cursors.add(cursor);
        for (final raw in r['data']) {
          final row = Map<String, dynamic>.from(raw);
          if (!rows.any((x) => x['operationId'] == row['operationId']))
            rows.add(row);
        }
        rows.sort((a, b) {
          final time =
              '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}');
          return time != 0
              ? time
              : '${b['operationId']}'.compareTo('${a['operationId']}');
        });
        next = r['nextPageToken'];
        loaded = true;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('${widget.itemName}：庫存異動'),
          content: SizedBox(
              width: 600,
              height: 440,
              child: Column(children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Text(error!, style: const TextStyle(color: Colors.red)),
                Expanded(
                    child: ListView(controller: scroll, children: [
                  for (final row in rows)
                    Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(10)),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(supplyActionLabel(row['type']),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold)),
                              Text(widget.itemName),
                              Text('異動數量：${row['qty']}'),
                              Text(taiwanTime(row['createdAt'])),
                              SelectableText(
                                  '操作人員 UID：${row['actorFirebaseUid'] ?? '未提供'}',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.blueGrey)),
                              if (row['requestId'] != null)
                                SelectableText('申請：${row['requestId']}'),
                              if (row['pledgeId'] != null)
                                SelectableText('捐贈：${row['pledgeId']}'),
                            ])),
                  if (rows.isEmpty && !busy && error == null)
                    Text(next != null ? '本批尚無相符紀錄，可載入較舊紀錄' : '目前沒有異動紀錄'),
                  if (next != null)
                    TextButton(
                        onPressed: busy ? null : load,
                        child: const Text('載入較舊紀錄')),
                ])),
              ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('關閉'))
          ]);
}
