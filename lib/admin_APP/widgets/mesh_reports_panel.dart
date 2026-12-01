import '../services/admin_notice/notice_wire.dart';
import 'user_avatar.dart';
import 'admin_list_style.dart';
import 'mesh_handling.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_map/flutter_map.dart';
import '../services/admin_api_client.dart';
import '../../core/models/mesh_report.dart';
import '../../core/taiwan_time.dart';
import '../../core/api_config.dart';
import '../services/admin_notice/notice_repository.dart';
import 'admin_notice_panel.dart';

Future<void> showMeshReports(BuildContext context,
        {bool sosOnly = false, bool abnormalOnly = false}) =>
    showDialog<void>(
        context: context,
        builder: (c) => Dialog(
            child: SizedBox(
                width: 1000,
                height: 700,
                child: Column(children: [
                  Row(children: [
                    Expanded(
                        child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                                abnormalOnly
                                    ? '異常回報紀錄'
                                    : sosOnly
                                        ? '離線中繼求救回報'
                                        : '離線中繼災情回報',
                                style: const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold)))),
                    IconButton(
                        onPressed: () => Navigator.pop(c),
                        icon: const Icon(Icons.close))
                  ]),
                  Expanded(
                      child: MeshReportsPanel(
                          sosOnly: sosOnly, abnormalOnly: abnormalOnly))
                ]))));

class MeshReportsButton extends StatelessWidget {
  final bool sosOnly;
  const MeshReportsButton({super.key, this.sosOnly = false});
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
      onPressed: () => showMeshReports(context, sosOnly: sosOnly),
      icon: const Icon(Icons.bluetooth_searching),
      label: Text(sosOnly ? 'Mesh 求救' : 'Mesh 離線回報'));
}

Future<void> showMeshDetail(BuildContext context, MeshReport initial) async {
  var report = initial;
  Map<String, dynamic>? profile;
  String? readError;
  try {
    final response = await AdminApiClient.shared.post(
        {'type': 'getMeshReportByHandle', 'reporterHandle': initial.handle});
    report = MeshReport(Map<String, dynamic>.from(response['data']));
  } catch (_) {
    readError = '最新回報讀取失敗，以下為先前載入的資料。';
  }
  if (report.identityVerified && readError == null) {
    try {
      profile = (await CloudAdminRepository().user(report.data['uid'])).data;
      report = MeshReport({...report.data, 'reporterProfile': profile});
    } catch (_) {
      readError = '聯絡資料暫時無法讀取，請稍後重試。';
    }
  }
  if (!context.mounted) return;
  final r = report, d = r.data;
  Widget row(String name, Object? value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 120,
            child:
                Text(name, style: const TextStyle(color: Color(0xFF64748B)))),
        Expanded(
            child: SelectableText(
                value == null || '$value'.trim().isEmpty ? '未提供' : '$value')),
      ]));
  Widget section(String title, List<Widget> rows) => Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFE2E8F0))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 8),
        ...rows
      ]));
  await showDialog<void>(
      context: context,
      builder: (c) => Dialog(
          backgroundColor: Colors.white,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: 680, maxHeight: MediaQuery.of(c).size.height * .88),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                    padding: const EdgeInsets.all(20),
                    child: Row(children: [
                      UserAvatar(name: r.displayName, index: 0),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(r.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 22, fontWeight: FontWeight.bold)),
                            Wrap(spacing: 8, runSpacing: 4, children: [
                              const AdminStatusTag('離線中繼'),
                              AdminStatusTag(r.validationLabel,
                                  status: r.verified ? 'completed' : 'unknown')
                            ])
                          ])),
                      IconButton(
                          tooltip: '關閉',
                          onPressed: () => Navigator.pop(c),
                          icon: const Icon(Icons.close))
                    ])),
                const Divider(height: 1),
                Flexible(
                    child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (readError != null)
                                Text(readError,
                                    style: const TextStyle(color: Colors.red)),
                              if (r.identityVerified)
                                const Text('姓名依唯一裝置登記對應，並非現場身分認證。')
                              else
                                const Text('尚無可靠姓名對應；不影響已驗證求救的查閱。'),
                              if (!r.verified)
                                const Text('此回報驗證未通過，不納入已確認案件；請人工核對。',
                                    style: TextStyle(color: Colors.red)),
                              if (d['freshness'] != 'within_gateway_window')
                                const Text('回報時間過舊、未知或有偏差，請核對實際狀況。',
                                    style: TextStyle(color: Colors.deepOrange)),
                              const SizedBox(height: 12),
                              section('回報資訊', [
                                row('回報代號', r.handle),
                                row('聯絡電話', profile?['phone']),
                                row(
                                    'SOS 狀態',
                                    d['sos'] == true
                                        ? '求救中'
                                        : d['sos'] == false
                                            ? '本次未求救'
                                            : '未提供'),
                                row('傷勢狀況', d['status']),
                                row('回報時間', taiwanTime(d['reportTime'])),
                                row('閘道上傳時間', taiwanTime(d['uploadedAt'])),
                                row(
                                    '回報位置',
                                    r.hasGps
                                        ? '${d['latitude']}, ${d['longitude']}'
                                        : '未提供'),
                                const Text('座標為回報位置，不是即時定位。',
                                    style: TextStyle(color: Color(0xFF64748B))),
                              ]),
                              MeshHandling(report: r),
                              ExpansionTile(
                                  title: const Text('離線通訊與傳輸資訊'),
                                  childrenPadding: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  children: [
                                    row('傳輸方式', 'BLE Mesh 離線中繼'),
                                    row('原始回報代號', r.handle),
                                    row('來源 Peer ID', d['senderPeerId']),
                                    row('閘道代傳者 UID', d['gatewayUid']),
                                    const Text('閘道代傳者並非原始求救者。'),
                                    row('原始回報時間', taiwanTime(d['reportTime'])),
                                    row('閘道上傳時間', taiwanTime(d['uploadedAt'])),
                                    row('接收時間', d['receivedAt']),
                                    row('定位取得時間', d['locationAcquiredAt']),
                                    row('簽章演算法',
                                        d['transport']?['signatureAlgorithm']),
                                    row('封包驗證', r.validationLabel),
                                    row(
                                        '裝置登記對應',
                                        r.identityVerified
                                            ? '唯一公鑰登記符合'
                                            : '未能可靠對應'),
                                    row('封包指紋',
                                        d['transport']?['packetFingerprint']),
                                    row('剩餘 TTL',
                                        d['transport']?['remainingTtl']),
                                    const Text('TTL 不是實際跳數；未提供完整中繼路徑與可靠傳輸耗時。'),
                                    for (final w
                                        in d['warnings'] as List? ?? [])
                                      Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 4),
                                          child: Text('$w',
                                              style: const TextStyle(
                                                  color: Colors.deepOrange))),
                                  ]),
                            ]))),
                Padding(
                    padding: const EdgeInsets.all(12),
                    child: Wrap(spacing: 10, children: [
                      if (r.verified)
                        TextButton(
                            onPressed: ApiConfig.noticeWritesDisabled ||
                                    d['identityStatus'] == 'ambiguous' ||
                                    d['identityStatus'] ==
                                        'registration_claim_only' ||
                                    d['signingKeyConflict'] == true
                                ? null
                                : () async {
                                    final repo = NoticeRepository();
                                    try {
                                      final target =
                                          await repo.resolve([], [r.handle]);
                                      if (target.warnings
                                          .any((w) => w.contains('多個帳號宣稱'))) {
                                        throw const NoticeError(
                                            'NOTICE_HANDLE_AMBIGUOUS');
                                      }
                                      if (!c.mounted) return;
                                      final agreed = await showDialog<bool>(
                                          context: c,
                                          builder: (a) => AlertDialog(
                                                  title: const Text('通知此回報裝置'),
                                                  content: Text(
                                                      '依裝置公鑰登記解析 ${target.devices.length} 台裝置；不代表現場身分認證。${target.warnings.join('；')}'),
                                                  actions: [
                                                    TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                                a, false),
                                                        child:
                                                            const Text('取消')),
                                                    FilledButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                                a, true),
                                                        child: const Text(
                                                            '開啟通知表單'))
                                                  ]));
                                      if (agreed == true && c.mounted)
                                        await showDialog<void>(
                                            context: c,
                                            builder: (a) => Dialog(
                                                child: SizedBox(
                                                    width: 1000,
                                                    height: MediaQuery.of(a)
                                                            .size
                                                            .height *
                                                        .85,
                                                    child: Column(children: [
                                                      Align(
                                                          alignment: Alignment
                                                              .centerRight,
                                                          child: IconButton(
                                                              tooltip: '關閉',
                                                              onPressed: () =>
                                                                  Navigator.pop(
                                                                      a),
                                                              icon: const Icon(
                                                                  Icons
                                                                      .close))),
                                                      Expanded(
                                                          child:
                                                              AdminNoticePanel(
                                                                  initialHandle:
                                                                      r.handle))
                                                    ]))));
                                    } catch (_) {
                                      if (c.mounted)
                                        ScaffoldMessenger.of(c).showSnackBar(
                                            const SnackBar(
                                                content: Text(
                                                    '找不到有效收件裝置，或裝置登記存在衝突，無法建立通知。')));
                                    } finally {
                                      repo.close();
                                    }
                                  },
                            child: const Text('發送個別通知')),
                      TextButton(
                          onPressed: () => Navigator.pop(c),
                          child: const Text('關閉')),
                    ]))
              ]))));
}

class MeshReportsPanel extends StatefulWidget {
  final bool sosOnly;
  final bool abnormalOnly;
  const MeshReportsPanel(
      {super.key, this.sosOnly = false, this.abnormalOnly = false});
  @override
  State<MeshReportsPanel> createState() => _MeshReportsPanelState();
}

class _MeshReportsPanelState extends State<MeshReportsPanel> {
  List<MeshReport> rows = [];
  String? next, error;
  bool loading = false;
  final search = TextEditingController();
  String status = 'all';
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
    if (loading) return;
    setState(() => loading = true);
    try {
      final result = await AdminApiClient.shared.post({
        'type': 'getMeshReports',
        'limit': 25,
        if (more && next != null) 'pageToken': next,
        if (search.text.trim().isNotEmpty) 'reporterHandle': search.text.trim(),
        if (widget.sosOnly) 'sos': true
      });
      final page = [
        for (final r in result['data'] as List)
          MeshReport(Map<String, dynamic>.from(r))
      ];
      if (mounted)
        setState(() {
          rows = mergeMeshReports(
              more
                  ? rows
                  : rows
                      .where((old) => page.any((r) => r.handle == old.handle))
                      .toList(),
              page);
          next = result['nextPageToken'];
          error = null;
        });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = rows
        .where((r) =>
            (!widget.sosOnly || r.sos) &&
            (!widget.abnormalOnly || r.abnormal) &&
            (status == 'all' || r.data['status'] == status))
        .toList();
    return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                    width: 240,
                    child: TextField(
                        controller: search,
                        onSubmitted: (_) => load(),
                        decoration: const InputDecoration(
                            labelText: 'Reporter Handle 精確搜尋（12 hex）'))),
                IconButton(
                    onPressed: loading ? null : () => load(),
                    tooltip: '搜尋／重新整理',
                    icon: const Icon(Icons.refresh)),
                DropdownButton<String>(
                    value: status,
                    items: [
                      for (final s in ['all', '安全', '輕傷', '重傷', '未宣告'])
                        DropdownMenuItem(
                            value: s, child: Text(s == 'all' ? '全部健康分類' : s))
                    ],
                    onChanged: (v) => setState(() => status = v!))
              ]),
          Text(
              '已載入 ${rows.length} 個Handle快照，篩選 ${filtered.length} 筆；不是全庫人數，不與線上案件相加。無GPS ${filtered.where((r) => !r.hasGps).length} 筆。'),
          const Text('Gateway代傳；身分依個別證據判斷，安全或SOS=false不代表已獲救。'),
          if (error != null)
            Text('讀取失敗／先前資料可能過期：$error',
                style: const TextStyle(color: Colors.red)),
          if (loading) const LinearProgressIndicator(),
          Expanded(
              child: filtered.isEmpty && !loading
                  ? Center(
                      child: Text(error == null
                          ? '此載入範圍沒有符合資料；若有下一頁請繼續載入'
                          : '無法取得資料，請重試'))
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (c, i) {
                        final r = filtered[i];
                        return Card(
                            child: ListTile(
                                leading: Icon(
                                    r.sos ? Icons.sos : Icons.medical_services,
                                    color: r.sos || r.data['status'] == '重傷'
                                        ? Colors.red
                                        : Colors.orange),
                                title:
                                    Text('${r.displayName}・回報代號 ${r.handle}'),
                                subtitle: Text(
                                    '${r.validationLabel}：${r.validationReason}・${r.data['status'] ?? '傷勢未提供'}・離線中繼\n回報：${taiwanTime(r.data['reportTime'])}；${r.hasGps ? '有回報位置' : 'GPS 未提供'}'),
                                trailing: TextButton(
                                    onPressed: () => showMeshDetail(c, r),
                                    child: const Text('詳情'))));
                      })),
          if (next != null)
            TextButton(
                onPressed: loading ? null : () => load(more: true),
                child: const Text('載入下一頁（空頁仍可繼續）')),
        ]));
  }
}

class MeshMapLayer extends StatelessWidget {
  final List<MeshReport> reports;
  final ValueChanged<MeshReport> onSelect;
  const MeshMapLayer(
      {super.key, required this.reports, required this.onSelect});
  @override
  Widget build(BuildContext context) => MarkerLayer(markers: [
        for (final r in reports)
          if (r.hasGps &&
              r.data['signatureStatus'] == 'signature_verified' &&
              r.data['semanticValid'] == true &&
              (r.activeAdministrativeSos ||
                  ['輕傷', '重傷'].contains(r.data['status'])))
            Marker(
                point: LatLng((r.data['latitude'] as num).toDouble(),
                    (r.data['longitude'] as num).toDouble()),
                width: 40,
                height: 40,
                child: Tooltip(
                    message:
                        '${r.displayName}・離線中繼 ${r.handle}；${taiwanTime(r.data['reportTime'])}，非即時位置',
                    child: IconButton(
                        onPressed: () => onSelect(r),
                        icon: Icon(r.activeAdministrativeSos
                            ? Icons.sos
                            : Icons.medical_services),
                        color: r.data['freshness'] != 'within_gateway_window'
                            ? Colors.grey
                            : r.sos || r.data['status'] == '重傷'
                                ? Colors.red
                                : Colors.orange)))
      ]);
}

class MeshSelectionCard extends StatelessWidget {
  final MeshReport report;
  final VoidCallback? onClose;
  const MeshSelectionCard({super.key, required this.report, this.onClose});
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              const Expanded(
                  child: Text('離線中繼災情資訊',
                      style: TextStyle(fontWeight: FontWeight.bold))),
              IconButton(onPressed: onClose, icon: const Icon(Icons.close))
            ])),
        Expanded(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                          '${report.displayName}・回報代號 ${report.handle}'),
                      Text(
                          '健康：${report.data['status'] ?? '未知'}；SOS：${report.sos ? '是' : '否／未知'}'),
                      Text(
                          'Reporter回報：${taiwanTime(report.data['reportTime'])}'),
                      Text(
                          'Gateway上雲：${taiwanTime(report.data['uploadedAt'])}'),
                      Text(
                          'GPS：${report.data['latitude'] ?? '未知'}, ${report.data['longitude'] ?? '未知'}'),
                      Text(
                          '${report.validationLabel}；${report.identityVerified ? '依唯一裝置登記對應姓名' : '身分尚未確認'}。回報位置並非即時定位。'),
                      MeshHandling(report: report),
                      for (final w in report.data['warnings'] as List? ?? [])
                        Text('$w',
                            style: const TextStyle(color: Colors.deepOrange)),
                      TextButton(
                          onPressed: () => showMeshDetail(context, report),
                          child: const Text('詳情／Handle公告入口'))
                    ])))
      ]);
}
