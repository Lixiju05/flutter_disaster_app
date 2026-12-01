import '../../core/models/mesh_report.dart';
import '../widgets/mesh_handling.dart';
import '../widgets/mesh_reports_panel.dart';
import '../../core/api_config.dart';
import '../widgets/admin_list_style.dart';
import '../widgets/sos_action_history.dart';
import '../widgets/rescue_confirmation_dialog.dart';
import '../widgets/mutual_aid_summary.dart';
import '../../core/taiwan_time.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import '../services/admin_api_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/page_header.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/user_avatar.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_disaster_app/core/models/cloud_admin_models.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewmodel.dart';

const Color _kBg = Color(0xFFF5F7FA);
const Color _kCardBg = Color(0xFFFFFFFF);
const Color _kBorder = Color(0xFFE5E7EB);
const Color _kBlue = Color(0xFF2563EB);
const Color _kGreen = Color(0xFF16A34A);
const Color _kOrange = Color(0xFFF59E0B);
const Color _kRed = Color(0xFFDC2626);
const Color _kTextMain = Color(0xFF0F172A);
const Color _kTextSub = Color(0xFF475569);

// ══════════════════════════════════════════════════════════
//  EMERGENCY PAGE
// ══════════════════════════════════════════════════════════
class EmergencyPage extends StatefulWidget {
  const EmergencyPage({super.key});

  @override
  State<EmergencyPage> createState() => _EmergencyPageState();
}

class _EmergencyPageState extends State<EmergencyPage> {
  String _filter = '全部';
  String _searchQuery = '';
  String _source = 'all';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final vm = context.read<EmergencyViewModel>();
    Future.microtask(() {
      if (mounted) vm.loadEmergencies();
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openMap(double lat, double lng) async {
    final uri =
        Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  /// 確認後改狀態，並提示成功 / 失敗
  Future<void> _confirmStatus(
    SosCase e,
    EmergencyViewModel vm, {
    required String title,
    required String message,
    required String confirmText,
    required Color color,
    required Future<bool> Function() action,
    required String successText,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .35),
      builder: (_) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Text(title,
            style: const TextStyle(
                color: _kTextMain, fontSize: 17, fontWeight: FontWeight.w800)),
        content: Text(message,
            style: const TextStyle(color: _kTextMain, fontSize: 15)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消',
                style: TextStyle(color: _kTextSub, fontSize: 15)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: color,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: Text(confirmText,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await action();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      backgroundColor: ok ? _kGreen : _kRed,
      content: Text(ok ? successText : (vm.errorMessage ?? '操作未確認，請重新查詢'),
          style: const TextStyle(fontWeight: FontWeight.w600)),
    ));
  }

  Future<void> _showActions(SosCase event, {String? token}) async {
    try {
      final r = await AdminApiClient.shared.post({
        'type': event.data['sourceCollection'] == 'health_reports' &&
                event.data['linkedSosEventId'] == null
            ? 'getHealthReportActions'
            : 'getSosEventActions',
        if (event.data['sourceCollection'] == 'health_reports' &&
            event.data['linkedSosEventId'] == null)
          'uid': event.userId
        else
          'sosEventId': event.data['linkedSosEventId'] ?? event.emergencyId,
        if (token != null) 'pageToken': token
      });
      if (!mounted) return;
      final data = r['data'] as Map;
      await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('案件操作歷史'),
                  content: SizedBox(
                      width: 520,
                      child: SingleChildScrollView(
                          child: Column(children: [
                        for (final row in data['actions'] as List)
                          SelectableText(
                              '${taiwanTime(row['actedAt'] ?? row['createdAt'])} ${row['action']}\n管理員 UID：${row['actorFirebaseUid'] ?? row['actorAdminId'] ?? '未提供'}${row['note'] == null ? '' : '\n備註：${row['note']}'}'),
                        if ((data['actions'] as List).isEmpty)
                          const Text('尚無操作紀錄'),
                        if (data['nextPageToken'] != null)
                          TextButton(
                              onPressed: () => _showActions(event,
                                  token: data['nextPageToken'] as String),
                              child: const Text('下一頁')),
                      ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('關閉'))
                  ]));
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  String _nameOf(SosCase e) => e.userName.isNotEmpty ? e.userName : e.userId;

  Future<void> _confirmProcessing(SosCase e, EmergencyViewModel vm) =>
      _confirmStatus(
        e,
        vm,
        title: '開始處理',
        message: '將「${_nameOf(e)}」的求救事件改為「處理中」？',
        confirmText: '開始處理',
        color: _kBlue,
        action: () => vm.markProcessing(e),
        successText: '已改為處理中',
      );

  Future<void> _confirmHandle(SosCase e, EmergencyViewModel vm) async {
    final confirmation = await confirmRescueCompletion(context);
    if (!mounted || confirmation == null) return;
    final ok = await vm.markHandled(e, confirmation: confirmation);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '已確認完成處理' : vm.errorMessage ?? '操作未確認，請重新查詢')));
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<EmergencyViewModel>();
    final all = vm.emergencies;
    final pending = all.where((e) => e.displayStatus == 'pending').length;
    final processing = all.where((e) => e.displayStatus == 'processing').length;
    final resolved = all.where((e) => e.displayStatus == 'completed').length;
    final q = _searchQuery.trim().toLowerCase();
    final filtered = all.where((e) {
      if (_source == 'online' && e.isMesh || _source == 'mesh' && !e.isMesh)
        return false;
      if (_filter == '待處理') {
        if (e.displayStatus != 'pending') return false;
      } else if (_filter == '處理中') {
        if (e.displayStatus != 'processing') return false;
      } else if (_filter == '已完成') {
        if (e.displayStatus != 'completed') return false;
      } else if (_filter == '已撤回') {
        if (e.displayStatus != 'withdrawn') return false;
      }
      if (q.isEmpty) return true;
      return (e.isMesh &&
              (e.mesh?['reporterHandle'] as String? ?? '')
                  .toLowerCase()
                  .contains(q)) ||
          e.emergencyId.toLowerCase().contains(q) ||
          e.userName.toLowerCase().contains(q) ||
          e.userId.toLowerCase().contains(q) ||
          e.phone.toLowerCase().contains(q);
    }).toList()
      // 未完成的排前面，同狀態依時間新到舊
      ..sort((a, b) {
        final ra = a.status == 'completed' ? 1 : 0;
        final rb = b.status == 'completed' ? 1 : 0;
        if (ra != rb) return ra.compareTo(rb);
        return (b.sentAt?.millisecondsSinceEpoch ?? -1)
            .compareTo(a.sentAt?.millisecondsSinceEpoch ?? -1);
      });

    return Container(
      color: _kBg,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(vm, pending),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Wrap(spacing: 12, children: [
                  DropdownButton<String>(
                      value: _source,
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('所有來源')),
                        DropdownMenuItem(value: 'online', child: Text('一般網路')),
                        DropdownMenuItem(value: 'mesh', child: Text('離線中繼'))
                      ],
                      onChanged: (v) => setState(() => _source = v!)),
                  if (vm.meshReports.any((r) => r.abnormal))
                    TextButton(
                        onPressed: () =>
                            showMeshReports(context, abnormalOnly: true),
                        child: const Text('異常回報紀錄')),
                  if (vm.meshNextPage != null)
                    TextButton(
                        onPressed: () => vm.loadEmergencies(more: true),
                        child: const Text('載入更多離線回報')),
                  if (vm.meshError != null)
                    Text('離線資料讀取失敗：${vm.meshError}',
                        style: const TextStyle(color: Colors.red)),
                  const Text('統計為已載入紀錄；跨來源未證實同一求救週期時分別保留。'),
                ])),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 統計格同時是篩選（點一下就只看該狀態）
                  if (ApiConfig.productionSources &&
                      all.every((e) =>
                          !e.isMesh && e.data['handlingSupported'] != true))
                    Text('已載入 ${all.length} 筆健康 SOS 回報；處理狀態未接入')
                  else
                    _buildStatsBar(
                        all.length,
                        pending,
                        processing,
                        resolved,
                        all
                            .where((e) => e.displayStatus == 'withdrawn')
                            .length),
                  const SizedBox(height: 12),
                  _buildSearchBar(),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                child: Align(
                    alignment: Alignment.topCenter,
                    child: _buildList(vm, filtered)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(EmergencyViewModel vm, int pending) {
    return PageHeader(
      title: ApiConfig.liveReadonly ? '緊急事件（健康 SOS 唯讀）' : '緊急事件',
      subtitle: 'EMERGENCY MANAGEMENT',
      badges: [
        if (pending > 0) _tag('待處理 $pending 件', _kOrange),
        if (vm.nextPage != null)
          TextButton(
              onPressed:
                  vm.isLoading ? null : () => vm.loadEmergencies(more: true),
              child: const Text('下一頁')),
      ],
      actions: [
        PageHeaderButton(
            icon: Icons.refresh_rounded,
            tooltip: '重新整理',
            onPressed: vm.loadEmergencies),
      ],
    );
  }

  Widget _buildStatsBar(
      int total, int pending, int processing, int resolved, int withdrawn) {
    return Container(
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(children: [
        _tapStatCell(Icons.list_alt_rounded, '$total', '全部', _kBlue, '全部'),
        _divider(),
        _tapStatCell(
            Icons.warning_amber_rounded, '$pending', '待處理', _kOrange, '待處理'),
        _divider(),
        _tapStatCell(Icons.sync_rounded, '$processing', '處理中', _kBlue, '處理中'),
        _divider(),
        _tapStatCell(
            Icons.check_circle_outline, '$resolved', '已完成', _kGreen, '已完成'),
        _divider(),
        _tapStatCell(Icons.undo, '$withdrawn', '已撤回', _kTextSub, '已撤回'),
      ]),
    );
  }

  /// 統計格：選中時淡底色 + 底部色條（同災民管理）
  Widget _tapStatCell(
      IconData icon, String val, String label, Color color, String filter) {
    final sel = _filter == filter;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _filter = filter),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: sel ? color.withValues(alpha: .06) : Colors.transparent,
            border: Border(
                bottom: BorderSide(
                    color: sel ? color : Colors.transparent, width: 3)),
          ),
          child: Row(children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(val,
                  style: TextStyle(
                      color: color,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      height: 1.15)),
              Text(label,
                  style: TextStyle(
                      color: sel ? _kTextMain : _kTextSub,
                      fontSize: 14,
                      fontWeight: sel ? FontWeight.w700 : FontWeight.w500)),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _divider() => Container(width: 1, height: 32, color: _kBorder);

  Widget _buildSearchBar() {
    return Container(
      height: 46,
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      child: TextField(
        controller: _searchCtrl,
        style: const TextStyle(color: _kTextMain, fontSize: 16),
        decoration: InputDecoration(
          hintText: '搜尋已載入姓名或案件 ID…',
          hintStyle: const TextStyle(color: _kTextSub, fontSize: 15),
          prefixIcon:
              const Icon(Icons.search_rounded, color: _kTextSub, size: 20),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded,
                      color: _kTextSub, size: 18),
                  onPressed: () => setState(() {
                    _searchCtrl.clear();
                    _searchQuery = '';
                  }),
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 13),
        ),
        onChanged: (v) => setState(() => _searchQuery = v),
      ),
    );
  }

  Widget _buildList(EmergencyViewModel vm, List<SosCase> filtered) {
    if (vm.isLoading && vm.emergencies.isEmpty) {
      return const Center(
          child: CircularProgressIndicator(color: _kBlue, strokeWidth: 2.5));
    }
    if (vm.errorMessage != null) {
      return _placeholder(
        icon: Icons.cloud_off_outlined,
        iconColor: _kRed,
        title: '資料載入失敗',
        subtitle: vm.errorMessage,
        action: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: OutlinedButton.icon(
            onPressed: vm.loadEmergencies,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('重新載入'),
          ),
        ),
      );
    }
    if (vm.emergencies.isEmpty)
      return _placeholder(
          icon: Icons.inbox_outlined, iconColor: _kTextSub, title: '暫無緊急事件');

    return Container(
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          decoration: const BoxDecoration(
            color: Color(0xFFF8FAFC),
            border: Border(bottom: BorderSide(color: _kBorder)),
          ),
          child: Row(children: [
            Text(_filter == '全部' ? '求救事件' : '求救事件・$_filter',
                style: const TextStyle(
                    color: _kTextMain,
                    fontSize: 16,
                    fontWeight: FontWeight.w800)),
            const Spacer(),
            Text('共 ${filtered.length} 筆',
                style: const TextStyle(
                    color: _kTextMain,
                    fontSize: 14,
                    fontWeight: FontWeight.w600)),
          ]),
        ),
        Flexible(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                      _searchQuery.trim().isNotEmpty
                          ? '找不到符合「${_searchQuery.trim()}」的事件'
                          : '沒有「$_filter」的事件',
                      style: const TextStyle(color: _kTextSub, fontSize: 15)))
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: Color(0xFFF1F5F9)),
                  itemBuilder: (_, i) => _buildCard(filtered[i], vm, index: i),
                ),
        ),
      ]),
    );
  }

  // ══════════════════════════════════════════════════════════
  //  事件列（白底、狀態標籤、右側操作按鈕）
  // ══════════════════════════════════════════════════════════
  Widget _buildCard(SosCase e, EmergencyViewModel vm, {required int index}) {
    final isResolved = e.displayStatus == 'completed';
    final isProcessing = e.displayStatus == 'processing';
    final color = e.displayStatus == 'withdrawn'
        ? _kTextSub
        : isResolved
            ? _kGreen
            : (isProcessing ? _kBlue : _kOrange);
    final statusLabel = sosHandlingLabel(e.displayStatus);
    final displayName = e.userName.isNotEmpty ? e.userName : '用戶 ${e.userId}';
    final address = e.address?.isNotEmpty == true
        ? e.address!
        : (e.hasCoordinates ? '有 GPS 回報位置' : 'GPS 未提供');

    return Container(
      color: index.isEven ? _kCardBg : const Color(0xFFF8FAFC),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        UserAvatar(name: displayName, index: index),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                  child: Text(displayName,
                      style: TextStyle(
                          color: isResolved ? _kTextSub : _kTextMain,
                          fontSize: 16,
                          fontWeight: FontWeight.w700),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1)),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(e.userId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _kTextSub, fontSize: 14))),
              const SizedBox(width: 8),
              _tag(e.sourceLabel, _kBlue),
              const SizedBox(width: 8),
              Text(_ago(e.sentAt),
                  style: const TextStyle(color: _kTextSub, fontSize: 13)),
            ]),
            const SizedBox(height: 4),
            Text(
              [if (e.phone.isNotEmpty) e.phone, address].join('　'),
              style: const TextStyle(color: _kTextSub, fontSize: 14),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ]),
        ),
        const SizedBox(width: 12),
        // 操作：詳情（地圖已內含在詳情裡）／ 待處理→開始處理 ／ 處理中→完成
        Flexible(
            child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (e.isMesh)
                        MeshHandling(
                            report: MeshReport(e.mesh!),
                            compact: true,
                            onDetails: () => _showEmergencyDetail(e),
                            onChanged: () => vm.loadEmergencies())
                      else ...[
                        _tag(statusLabel, color),
                        _outlineBtn(
                            '詳情', _kBlue, () => _showEmergencyDetail(e)),
                        if ({'pending', 'processing'}.contains(e.status) &&
                            e.residentState == 'active')
                          AdminListAction(isProcessing ? '完成處理' : '開始處理',
                              filled: isProcessing,
                              color: isProcessing ? _kGreen : _kBlue,
                              onPressed: vm.busy ||
                                      ApiConfig.businessWritesDisabled ||
                                      (e.data['sourceCollection'] ==
                                              'health_reports' &&
                                          e.data['handlingSupported'] != true)
                                  ? null
                                  : () => isProcessing
                                      ? _confirmHandle(e, vm)
                                      : _confirmProcessing(e, vm)),
                      ]
                    ]))),
      ]),
    );
  }

  static String _ago(DateTime? t) {
    if (t == null) return '時間未提供';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '剛剛';
    if (d.inMinutes < 60) return '${d.inMinutes} 分鐘前';
    if (d.inHours < 24) return '${d.inHours} 小時前';
    return '${d.inDays} 天前';
  }

  /// 白底外框按鈕（同用戶管理的「詳情」）
  static Widget _outlineBtn(String text, Color color, VoidCallback onTap) =>
      AdminListAction(text, color: color, onPressed: onTap);

  // ── 詳情 Dialog ─────────────────────────────────────────────
  Future<void> _showEmergencyDetail(SosCase e) async {
    if (e.isMesh) {
      await showMeshDetail(context, MeshReport(e.mesh!));
      if (mounted) await context.read<EmergencyViewModel>().loadEmergencies();
      return;
    }
    try {
      e = SosCase(Map<String, dynamic>.from((await AdminApiClient.shared.post({
        'type': ApiConfig.productionSources
            ? 'getReadonlySosReportById'
            : 'getSosEventById',
        if (ApiConfig.productionSources)
          'uid': e.emergencyId
        else
          'sosEventId': e.emergencyId
      }))['data']['event']));
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      return;
    }
    try {
      e.data['profile'] = (await CloudAdminRepository().user(e.userId)).data;
    } catch (error) {
      e.data['profileError'] = error.toString();
    }
    if (!mounted) return;
    final isResolved = e.displayStatus == 'completed';
    final isProcessing = e.displayStatus == 'processing';
    final color = e.displayStatus == 'withdrawn'
        ? _kTextSub
        : isResolved
            ? _kGreen
            : (isProcessing ? _kBlue : _kOrange);
    final statusLabel = sosHandlingLabel(e.displayStatus);

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .35),
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: 480,
          constraints: const BoxConstraints(maxHeight: 540),
          decoration: BoxDecoration(
            color: _kCardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _kBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: .10),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // ── 標題列 ──────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
              child: Row(children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                      color: color.withValues(alpha: .10),
                      borderRadius: BorderRadius.circular(11)),
                  child: Icon(
                      isResolved
                          ? Icons.check_circle_outline_rounded
                          : isProcessing
                              ? Icons.sync_rounded
                              : Icons.sos_rounded,
                      color: color,
                      size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(
                          e.userName.isNotEmpty ? e.userName : '用戶 ${e.userId}',
                          style: const TextStyle(
                              color: _kTextMain,
                              fontSize: 17,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 3),
                      Row(children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 3),
                          decoration: BoxDecoration(
                              color: color.withValues(alpha: .08),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                  color: color.withValues(alpha: .2))),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                    color: color, shape: BoxShape.circle)),
                            const SizedBox(width: 4),
                            Text(statusLabel,
                                style: TextStyle(
                                    color: color,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700)),
                          ]),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                            child: Text('ID：${e.userId}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: _kTextSub, fontSize: 13))),
                      ]),
                    ])),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: _kTextSub, size: 18),
                ),
              ]),
            ),
            const Divider(height: 1, color: _kBorder),
            // ── 詳情內容 ─────────────────────────────────
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _emSection('基本資訊'),
                      _emRow('用戶 ID', e.userId),
                      _emRow('姓名', e.userName.isNotEmpty ? e.userName : '未提供'),
                      _emRow(
                          '電話（users檔案）', e.phone.isNotEmpty ? e.phone : '未提供'),
                      if (e.data['profileError'] != null)
                        Text('${e.data['profileError']}',
                            style: const TextStyle(color: Colors.red)),
                      _emRow(
                          '緊急聯絡人',
                          e.data['profile']?['emergencyContactName']
                                  ?.toString() ??
                              '未提供'),
                      _emRow(
                          '緊急聯絡電話',
                          e.data['profile']?['emergencyContactPhone']
                                  ?.toString() ??
                              '未提供'),
                      _emRow(
                          e.data['sourceCollection'] == 'health_reports'
                              ? '健康文件 UID'
                              : 'SOS 編號',
                          e.emergencyId),
                      _emRow('用戶求救狀態', sosResidentLabel(e.residentState)),
                      TextButton(
                          onPressed: () => _showActions(e),
                          child: const Text('操作歷史')),
                      const SizedBox(height: 4),
                      _emSection('事件資訊'),
                      _emRow('管理處理狀態', statusLabel),
                      _emRow('健康狀態',
                          e.resident['healthStatus'] as String? ?? '未提供'),
                      _emRow('求救內容', e.description ?? '未提供'),
                      _emRow(
                          '位置來源',
                          e.resident['location']?['source'] as String? ??
                              '未提供'),
                      if (!e.hasCoordinates) _emRow('GPS', '未知；未以預設座標替代'),
                      _emRow('傳輸跳數（未提供）', '${e.hopCount}'),
                      _emRow('發送時間', _fmtTime(e.sentAt)),
                      MutualAidSummary(
                          uid: e.userId,
                          reportId:
                              e.data['sourceCollection'] == 'health_reports'
                                  ? (e.data['reportId'] as String? ?? '')
                                  : e.emergencyId),
                      if (e.data['lifecycleReviewRequired'] == true)
                        const Text('原回報已更新，無法確認是否同一求救；保留原處理歷史，待核對。'),
                      SosActionHistory(
                          eventId: e.data['linkedSosEventId'] as String? ??
                              e.emergencyId,
                          healthUid:
                              e.data['sourceCollection'] == 'health_reports' &&
                                      e.data['linkedSosEventId'] == null
                                  ? e.userId
                                  : null),
                      if (e.receivedAt != null)
                        _emRow('案件建立時間', _fmtTime(e.receivedAt!)),
                      const SizedBox(height: 4),
                      _emSection('位置資訊'),
                      _emRow('地址',
                          e.address?.isNotEmpty == true ? e.address! : '未提供'),
                      if (e.hasCoordinates)
                        _emRow(
                            '座標',
                            '${e.lat?.toStringAsFixed(5)}, '
                                '${e.lng?.toStringAsFixed(5)}'),
                      if (e.hasCoordinates) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: GestureDetector(
                            onTap: () {
                              Navigator.pop(context);
                              e.hasCoordinates
                                  ? _openMap(e.lat!, e.lng!)
                                  : Future<void>.value();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 11),
                              decoration: BoxDecoration(
                                color: _kBlue.withValues(alpha: .06),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: _kBlue.withValues(alpha: .2)),
                              ),
                              child: const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.map_outlined,
                                        color: _kBlue, size: 16),
                                    SizedBox(width: 6),
                                    Text('打開地圖',
                                        style: TextStyle(
                                            color: _kBlue,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600)),
                                  ]),
                            ),
                          ),
                        ),
                      ],
                    ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  static Widget _emRow(String label, String value) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kBorder),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 78,
          child: Text(label,
              style: const TextStyle(
                  color: _kTextSub, fontSize: 13, fontWeight: FontWeight.w500)),
        ),
        Expanded(
          child: Text(value.isEmpty ? '未提供' : value,
              style: const TextStyle(
                  color: _kTextMain,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
        ),
      ]),
    );
  }

  static Widget _emSection(String label) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(children: [
        Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
                color: _kBlue, borderRadius: BorderRadius.circular(99))),
        const SizedBox(width: 7),
        Text(label,
            style: const TextStyle(
                color: _kTextMain, fontSize: 14, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  static String _fmtTime(DateTime? t) => taiwanTime(t);

  // ── 共用小元件 ────────────────────────────────────────
  Widget _placeholder({
    IconData? icon,
    Color? iconColor,
    String? title,
    String? subtitle,
    Widget? action,
  }) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
              color: (iconColor ?? _kBlue).withValues(alpha: .08),
              shape: BoxShape.circle),
          child: Icon(icon, color: iconColor ?? _kBlue, size: 20),
        ),
        const SizedBox(height: 10),
        Text(title ?? '',
            style: const TextStyle(
                color: _kTextMain, fontSize: 14, fontWeight: FontWeight.w600)),
        if (subtitle != null) ...[
          const SizedBox(height: 3),
          Text(subtitle,
              style: const TextStyle(color: _kTextSub, fontSize: 13)),
        ],
        if (action != null) action,
      ]),
    );
  }

  static Widget _tag(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: color.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withValues(alpha: .18))),
        child: Text(text,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w700)),
      );
}
