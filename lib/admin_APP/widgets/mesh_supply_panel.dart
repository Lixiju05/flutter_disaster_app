import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import 'admin_list_style.dart';
import 'cloud_supply_panels.dart' show supplyResidentLabel;
import '../../core/taiwan_time.dart';

/// Groups only loaded transport records; never synthesizes a resident/order or stock movement.
List<List<Map<String, dynamic>>> meshSupplyGroups(
    List<Map<String, dynamic>> rows) {
  final groups = <String, List<Map<String, dynamic>>>{};
  final packets = <String>{};
  for (final r in rows) {
    if (!packets.add(r['packetId'] as String)) continue;
    groups.putIfAbsent(r['dedupKey'] as String, () => []).add(r);
  }
  return groups.values.toList();
}

bool meshSupplyConflict(List<Map<String, dynamic>> rows) =>
    rows
        .map((r) => '${r['itemId']}/${r['quantity']}/${r['unit']}')
        .toSet()
        .length >
    1;

Future<void> showMeshSupplyDetail(
    BuildContext context, List<Map<String, dynamic>> group) async {
  final r = group.last;
  final online = r['onlineRecord'] as Map?;
  final uid = online?['userId'];
  await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
              title: const Text('離線物資登記詳情'),
              content: SizedBox(
                  width: 520,
                  child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        SelectableText(
                            'exchangeId：${r['exchangeId'] ?? '未提供'}'),
                        Text('物資：${r['itemName'] ?? '未提供'}'),
                        Text(meshSupplyConflict(group)
                            ? '內容有衝突；不合併數量'
                            : '登記數量：${r['quantity'] ?? '未知'} ${r['unit'] ?? ''}'),
                        Text('封包建立時間：${taiwanTime(r['createdAt'])}'),
                        Text('代傳上雲時間：${taiwanTime(r['uploadedAt'])}'),
                        SelectableText(
                            '來源 Peer ID：${r['originPeerId'] ?? '未提供'}'),
                        SelectableText(
                            '代傳者 UID：${r['gatewayUid'] ?? '未提供'}（不是需求者／捐贈者）'),
                        Text('線上對照：${r['onlineMatch']}'),
                        if (online != null) ...[
                          Text(
                              '線上最新狀態：${supplyResidentLabel(online['status'])}'),
                          SelectableText(
                              '線上文件：${online['collection']}/${online['id']}'),
                          SelectableText('線上登記 UID：${uid ?? '未提供'}'),
                          if (uid is String)
                            TextButton(
                                onPressed: () async {
                                  try {
                                    final user =
                                        await CloudAdminRepository().user(uid);
                                    if (!c.mounted) return;
                                    await showDialog<void>(
                                        context: c,
                                        builder: (d) => AlertDialog(
                                                title: const Text('登記用戶資料'),
                                                content: Text(
                                                    '姓名：${user.data['name'] ?? '未提供'}\n聯絡電話：${user.data['phone'] ?? '未提供'}'),
                                                actions: [
                                                  TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(d),
                                                      child: const Text('關閉'))
                                                ]));
                                  } catch (e) {
                                    if (c.mounted) {
                                      ScaffoldMessenger.of(c).showSnackBar(
                                          SnackBar(
                                              content: Text('用戶資料讀取失敗：$e')));
                                    }
                                  }
                                },
                                child: const Text('查看登記用戶')),
                        ] else
                          const Text('沒有可唯一對照的線上登記；保留來源識別，不推定用戶身分。'),
                        const Text('此為代傳資料，後端尚未驗簽；不代表已發放或已收貨。'),
                        if ((r['dataQuality'] as List).isNotEmpty)
                          Text('資料待確認：${(r['dataQuality'] as List).join('、')}'),
                        const SizedBox(height: 8),
                        const Text('原始封包 ID：'),
                        for (final packet in group)
                          SelectableText(packet['packetId'] as String),
                      ]))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c), child: const Text('關閉'))
              ]));
}

class MeshSupplyPanel extends StatefulWidget {
  const MeshSupplyPanel({super.key});
  @override
  State<MeshSupplyPanel> createState() => MeshSupplyPanelState();
}

class MeshSupplyPanelState extends State<MeshSupplyPanel> {
  List<Map<String, dynamic>> rows = [];
  String? next, error;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool more = false}) async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final r = await AdminApiClient.shared.post({
        'type': 'getMeshSupplyPackets',
        'limit': 25,
        if (more && next != null) 'pageToken': next
      });
      final page =
          (r['data'] as List).map((e) => Map<String, dynamic>.from(e)).toList();
      if (mounted) {
        setState(() {
          rows = more ? [...rows, ...page] : page;
          next = r['nextPageToken'];
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = meshSupplyGroups(rows);
    return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(
                child: Text('離線物資登記',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            IconButton(
                onPressed: loading ? null : () => load(),
                tooltip: '重新整理',
                icon: const Icon(Icons.refresh))
          ]),
          const Text('代傳資料僅供核對，不會自動入庫或出庫；未知身分不與居民資料猜測合併。'),
          Text(
              '已載入 ${groups.length} 組登記／${rows.map((r) => r['packetId']).toSet().length} 個封包；僅目前載入範圍'),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.red)),
          if (loading) const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Expanded(
              child: Container(
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14)),
                  child: groups.isEmpty && !loading
                      ? Center(
                          child:
                              Text(error == null ? '目前沒有離線物資資料' : '讀取失敗，請重新整理'))
                      : ListView.separated(
                          itemCount: groups.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (c, i) {
                            final g = groups[i], r = g.last;
                            final online = r['onlineRecord'] as Map?;
                            return Container(
                                color: i.isOdd
                                    ? const Color(0xFFF8FAFC)
                                    : Colors.white,
                                padding: const EdgeInsets.all(16),
                                child: Row(children: [
                                  Expanded(
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                        Text(
                                            '${r['action'] == 'request' ? '物資需求' : r['action'] == 'offer' ? '捐贈承諾' : '種類未確認'}・${r['itemName'] ?? '物資未提供'}',
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold)),
                                        Text(meshSupplyConflict(g)
                                            ? '內容衝突，不合併數量'
                                            : '${r['quantity'] ?? '數量未知'} ${r['unit'] ?? ''}'),
                                        Text(
                                            '來源 Peer：${r['originPeerId'] ?? '未知'}；${g.length} 個代傳封包'),
                                        Text(online == null
                                            ? '尚無唯一線上對照'
                                            : '已對照線上登記；最新狀態：${supplyResidentLabel(online['status'])}（不重複計量）'),
                                      ])),
                                  const SizedBox(width: 8),
                                  AdminListAction('詳情',
                                      onPressed: () =>
                                          showMeshSupplyDetail(context, g))
                                ]));
                          }))),
          if (next != null)
            TextButton(
                onPressed: loading ? null : () => load(more: true),
                child: const Text('載入下一頁')),
        ]));
  }
}
