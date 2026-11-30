import '../../core/models/mesh_report.dart';
import '../widgets/mesh_reports_panel.dart';
import '../widgets/user_avatar.dart';
import '../widgets/admin_list_style.dart';
import 'package:flutter/material.dart';
import '../services/admin_api_client.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import '../../core/models/cloud_admin_models.dart';
import '../../core/taiwan_time.dart';
import '../widgets/page_header.dart';
import '../widgets/health_assistance.dart';
import '../widgets/helper_identity.dart';

class CitizenPage extends StatefulWidget {
  final ValueChanged<int>? onNavigate;
  const CitizenPage({super.key, this.onNavigate});
  @override
  State<CitizenPage> createState() => _CitizenPageState();
}

class _CitizenPageState extends State<CitizenPage> {
  final rows = <Map<String, dynamic>>[];
  String? next, error, meshNext, meshError;
  List<MeshReport> meshRows = [];
  bool loading = false;
  String query = '';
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
        'type': 'getRescueUsers',
        if (more && next != null) 'pageToken': next
      });
      try {
        final m = await AdminApiClient.shared.post({
          'type': 'getMeshReports',
          'limit': 25,
          if (more && meshNext != null) 'pageToken': meshNext
        });
        meshRows = mergeMeshReports(
            more ? meshRows : [],
            (m['data'] as List)
                .map((v) => MeshReport(Map<String, dynamic>.from(v)))
                .toList());
        meshNext = m['nextPageToken'];
        meshError = null;
      } catch (e) {
        meshError = '$e';
      }
      if (!mounted) return;
      setState(() {
        if (!more) rows.clear();
        for (final raw in r['data']['users']) {
          final user = Map<String, dynamic>.from(raw);
          final existing =
              rows.where((e) => e['uid'] == user['uid']).firstOrNull;
          if (existing == null)
            rows.add(user);
          else
            existing.addAll({
              for (final e in user.entries)
                if (e.value != null) e.key: e.value
            });
        }
        next = r['data']['nextPageToken'];
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> detail(Map<String, dynamic> row) async {
    try {
      final user =
          await CloudAdminRepository().user(row['uid'], includeCases: true);
      if (!mounted) return;
      final d = user.data;
      final summary = d['residentSummary'] as Map?;
      await showDialog(
          context: context,
          builder: (c) => AlertDialog(
                  title: Text('${d['name'] ?? '姓名未提供'}・個人救難總覽'),
                  content: SizedBox(
                      width: 620,
                      child: SingleChildScrollView(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                            SelectableText('UID：${d['uid']}'),
                            Text('聯絡電話：${d['phone'] ?? '未提供'}'),
                            Text(
                                '緊急聯絡人：${d['emergencyContactName'] ?? '未提供'}；${d['emergencyContactPhone'] ?? '未提供'}'),
                            const Divider(),
                            Text(
                                '健康狀態：${summary?['health']?['status'] ?? '沒有回報'}'),
                            Text(
                                '回報時間：${taiwanTime(summary?['health']?['reportTime'])}'),
                            if (summary?['health'] != null)
                              HealthAssistance(uid: row['uid'], readOnly: true),
                            TextButton(
                                onPressed: () {
                                  Navigator.pop(c);
                                  widget.onNavigate?.call(5);
                                },
                                child: const Text('前往健康回報與處理')),
                            const Divider(),
                            const Text('SOS 案件',
                                style: TextStyle(fontWeight: FontWeight.bold)),
                            for (final e in summary?['sosEvents'] ?? [])
                              SelectableText(
                                  '${e['sosEventId']}\n求救：${sosResidentLabel(e['residentState'])}；處理：${sosHandlingLabel(e['residentState'] == 'withdrawn' ? 'withdrawn' : e['handlingStatus'])}'),
                            TextButton(
                                onPressed: () {
                                  Navigator.pop(c);
                                  widget.onNavigate?.call(2);
                                },
                                child: const Text('前往緊急事件')),
                            const Text('物資申請',
                                style: TextStyle(fontWeight: FontWeight.bold)),
                            for (final r in summary?['supplyRequests'] ?? [])
                              Text(
                                  '${r['itemName']} ${r['quantity']} ${r['unit']}；${r['residentStatus'] == 'cancelled' ? '已取消' : r['residentStatus'] == 'fulfilled' ? '用戶已結案' : sosHandlingLabel(r['handlingStatus'])}'),
                            if (summary?['sosHasMore'] == true ||
                                summary?['supplyHasMore'] == true)
                              const Text('另有紀錄，請至對應功能頁查看。'),
                            TextButton(
                                onPressed: () {
                                  Navigator.pop(c);
                                  widget.onNavigate?.call(4);
                                },
                                child: const Text('前往物資管理')),
                          ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('關閉'))
                  ]));
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) => Container(
      color: const Color(0xFFF5F7FA),
      child: Column(children: [
        PageHeader(
            title: '救難管理',
            subtitle: 'PERSONAL RESCUE OVERVIEW',
            actions: [
              PageHeaderButton(
                  icon: Icons.refresh, tooltip: '重新整理', onPressed: () => load())
            ]),
        Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜尋已載入求助者姓名或 UID'),
                onChanged: (v) => setState(() => query = v.trim()))),
        const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('僅列有回報或申請紀錄的用戶；註冊不等於受災，回報位置不代表即時位置。')),
        if (meshError != null)
          Text('離線回報讀取失敗：$meshError',
              style: const TextStyle(color: Colors.red)),
        if (error != null)
          Padding(
              padding: const EdgeInsets.all(12),
              child: Text(error!, style: const TextStyle(color: Colors.red))),
        if (loading) const LinearProgressIndicator(),
        Expanded(
            child: rows.isEmpty && meshRows.isEmpty && !loading
                ? const Center(child: Text('目前沒有可確認的救難紀錄'))
                : ListView(padding: const EdgeInsets.all(16), children: [
                    for (final r in meshRows.where((r) =>
                        r.verified &&
                        r.data['requiresAssistance'] == true &&
                        (query.isEmpty ||
                            r.handle.contains(query) ||
                            r.displayName.contains(query))))
                      ListTile(
                          leading: UserAvatar(name: r.displayName, index: 0),
                          title: Text(r.displayName),
                          subtitle: Text(
                              '離線中繼・回報代號 ${r.handle}\n${r.data['status'] ?? '未知'}・${r.sos ? 'SOS求救' : '健康協助需求'}'),
                          trailing: AdminListAction('詳情',
                              onPressed: () => showMeshDetail(context, r)),
                          onTap: () => showMeshDetail(context, r)),
                    for (final r in rows.where((r) =>
                        query.isEmpty ||
                        '${r['name']} ${r['uid']}'.contains(query)))
                      Container(
                          margin: const EdgeInsets.only(bottom: 1),
                          decoration: BoxDecoration(
                              color: rows.indexOf(r).isEven
                                  ? Colors.white
                                  : const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(10)),
                          child: ListTile(
                              leading: UserAvatar(
                                  name: '${r['name'] ?? ''}',
                                  index: rows.indexOf(r)),
                              title: Text('${r['name'] ?? '姓名未提供'}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700)),
                              subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(spacing: 6, runSpacing: 6, children: [
                                      if (r['status'] != null)
                                        AdminStatusTag(
                                            r['status'] == '未宣告'
                                                ? '僅有求救資訊'
                                                : '${r['status']}',
                                            status: r['status']),
                                      if (r['effectiveStatus'] != null)
                                        AdminStatusTag(
                                            sosHandlingLabel(
                                                r['effectiveStatus']),
                                            status: r['effectiveStatus']),
                                      if (r['sosEvent'] != null)
                                        AdminStatusTag(
                                            'SOS紀錄：${sosHandlingLabel(r['sosEvent']['effectiveStatus'] ?? 'unknown')}',
                                            status: r['sosEvent']
                                                ['effectiveStatus']),
                                    ]),
                                    if (r['supplyRequest'] != null)
                                      Text(
                                          '物資申請：${r['supplyRequest']['itemName'] ?? '未提供'}'),
                                    if (r['mutualAid']?['helperUid'] != null)
                                      HelperIdentity(
                                          aid: r['mutualAid'] as Map?,
                                          compact: true),
                                  ]),
                              trailing: AdminListAction('詳情',
                                  onPressed: () => detail(r)),
                              onTap: () => detail(r)))
                  ])),
        if (next != null || meshNext != null)
          TextButton(
              onPressed: loading ? null : () => load(more: true),
              child: const Text('載入更多紀錄')),
      ]));
}
