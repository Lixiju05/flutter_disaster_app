import '../../core/models/mesh_report.dart';
import 'mesh_reports_panel.dart';
import 'package:flutter/material.dart';
import '../../core/models/cloud_admin_models.dart';
import '../../core/taiwan_time.dart';
import 'community_summary.dart';
import 'health_assistance.dart';
import 'admin_list_style.dart';

class DisasterInfoPanel extends StatefulWidget {
  final MeshReport? mesh;
  final List<SosCase> events;
  final Map<String, dynamic>? dashboard, health, shelter;
  final SosCase? selected;
  final ValueChanged<SosCase> onSelect;
  final VoidCallback onViewAll;
  final VoidCallback? onReset, onViewHealth;
  const DisasterInfoPanel(
      {super.key,
      required this.events,
      required this.dashboard,
      this.health,
      this.shelter,
      this.mesh,
      this.selected,
      required this.onSelect,
      required this.onViewAll,
      this.onReset,
      this.onViewHealth});
  @override
  State<DisasterInfoPanel> createState() => _DisasterInfoPanelState();
}

class _DisasterInfoPanelState extends State<DisasterInfoPanel>
    with SingleTickerProviderStateMixin {
  late final tabs = TabController(length: 3, vsync: this);
  @override
  void didUpdateWidget(covariant DisasterInfoPanel old) {
    super.didUpdateWidget(old);
    if (old.health != widget.health && widget.health != null) tabs.animateTo(1);
    if (old.selected != widget.selected && widget.selected != null ||
        old.shelter != widget.shelter && widget.shelter != null)
      tabs.animateTo(0);
  }

  @override
  void dispose() {
    tabs.dispose();
    super.dispose();
  }

  Widget card(String title, List<Widget> body) => Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 8),
        ...body.map(
            (w) => Padding(padding: const EdgeInsets.only(bottom: 6), child: w))
      ]));
  Widget healthCard() => card('${widget.health!['name'] ?? '姓名未提供'}・健康回報', [
        AdminStatusTag('${widget.health!['status'] ?? '待確認'}',
            status:
                widget.health!['status'] == '重傷' ? 'pending' : 'processing'),
        Text('回報：${taiwanTime(widget.health!['reportTime'])}'),
        Text(
            '回報位置：${widget.health!['latitude'] ?? '未知'}, ${widget.health!['longitude'] ?? '未知'}'),
        if (widget.health!['description'] != null)
          Text('${widget.health!['description']}'),
        const Text('此為回報位置，並非即時定位。',
            style: TextStyle(fontSize: 12, color: Colors.blueGrey)),
        HealthAssistance(
            key: ValueKey(widget.health!['uid']),
            uid: widget.health!['uid'],
            readOnly: true),
        TextButton(
            onPressed: widget.onViewHealth ?? widget.onViewAll,
            child: const Text('前往健康回報詳情')),
      ]);
  Widget list(List<Widget> children) => ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 110, 12), children: children);
  @override
  Widget build(BuildContext context) => widget.mesh != null
      ? MeshSelectionCard(report: widget.mesh!, onClose: widget.onReset)
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(
              padding: EdgeInsets.fromLTRB(14, 10, 14, 0),
              child: Text('災情資訊',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17))),
          if (widget.selected != null ||
              widget.health != null ||
              widget.shelter != null)
            TextButton(
                onPressed: () {
                  widget.onReset?.call();
                  tabs.animateTo(0);
                },
                child: const Text('返回全部災情資訊')),
          TabBar(controller: tabs, labelPadding: EdgeInsets.zero, tabs: const [
            Tab(text: '緊急事件'),
            Tab(text: '健康狀況'),
            Tab(text: '待處理')
          ]),
          Expanded(
              child: TabBarView(controller: tabs, children: [
            list([
              if (widget.shelter != null)
                card('${widget.shelter!['name'] ?? '避難場所'}', [
                  Text('${widget.shelter!['address'] ?? '地址未提供'}'),
                  const Text('開放狀態未確認')
                ]),
              if (widget.selected != null) ...[
                card(widget.selected!.userName, [
                  AdminStatusTag(
                      sosHandlingLabel(widget.selected!.displayStatus),
                      status: widget.selected!.displayStatus),
                  Text(
                      '求救狀態：${sosResidentLabel(widget.selected!.residentState)}'),
                  Text('回報：${taiwanTime(widget.selected!.sentAt)}'),
                  Text(
                      '回報位置：${widget.selected!.hasCoordinates ? '${widget.selected!.lat}, ${widget.selected!.lng}' : '未知'}'),
                  Text(widget.selected!.description ?? '內容未提供'),
                  TextButton(
                      onPressed: widget.onViewAll,
                      child: const Text('前往緊急事件詳情與處理'))
                ]),
                if (widget.health != null &&
                    widget.health!['uid'] == widget.selected!.userId)
                  healthCard(),
              ] else ...[
                for (final e in widget.events)
                  ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${e.userName}・${e.sourceLabel}'),
                      subtitle: AdminStatusTag(
                          sosHandlingLabel(e.displayStatus),
                          status: e.displayStatus),
                      onTap: () => widget.onSelect(e)),
                TextButton(
                    onPressed: widget.onViewAll,
                    child: const Text('前往緊急事件詳情與處理')),
              ],
            ]),
            list([
              if (widget.health != null)
                healthCard()
              else
                const Text('點選醫療十字標記，查看用戶資訊及協助進度。')
            ]),
            list([
              Text(
                  'SOS 待救援：${widget.dashboard?['activeCounts']?['pending'] ?? '未確認'}'),
              Text(
                  'SOS 處理中：${widget.dashboard?['activeCounts']?['processing'] ?? '未確認'}'),
              Text(
                  '待處理物資申請：${communityMetric(widget.dashboard, 'pendingSupplyRequests')}'),
              Text(
                  '待確認收貨：${communityMetric(widget.dashboard, 'pendingPledgeReceipts')}'),
              Text(
                  '更新時間：${taiwanTime(widget.dashboard?['overview']?['readTime'])}'),
              if ((widget.dashboard?['overview']?['errors'] as Map?)
                      ?.isNotEmpty ==
                  true)
                const Text('部分統計讀取失敗，請重新整理。',
                    style: TextStyle(color: Colors.red)),
            ])
          ]))
        ]);
}
