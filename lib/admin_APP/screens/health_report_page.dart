import '../../core/models/mesh_report.dart';
import '../widgets/mesh_handling.dart';
import '../widgets/admin_list_style.dart';
import '../widgets/mesh_reports_panel.dart';
import 'package:provider/provider.dart';
import '../viewModels/emergency_viewmodel.dart';
import '../../core/taiwan_time.dart';
import '../widgets/health_assistance.dart';
import '../services/admin_api_client.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import '../../core/models/cloud_admin_models.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_disaster_app/admin_APP/widgets/page_header.dart';

import 'full_map_page.dart';

// ── 色系（與 dashboard 統一）────────────────────────────
const Color _kBg = Color(0xFFF5F7FA);
const Color _kCardBg = Color(0xFFFFFFFF);
const Color _kCardBg2 = Color(0xFFF8FAFC);
const Color _kBorder = Color(0xFFE5E7EB);
const Color _kBlue = Color(0xFF2563EB);
const Color _kGreen = Color(0xFF16A34A);
const Color _kCritical = Color(0xFFDC2626); // 重傷（紅色）
const Color _kOrange = Color(0xFFD97706); // 輕傷（橘色）
const Color _kRed = Color(0xFFDC2626); // 錯誤 / 緊急警示
const Color _kTextMain = Color(0xFF0F172A);
const Color _kTextSub = Color(0xFF475569);

class HealthReportPage extends StatefulWidget {
  const HealthReportPage({super.key, this.showSearch = false});
  final bool showSearch;

  @override
  State<HealthReportPage> createState() => _HealthReportPageState();
}

class _HealthReportPageState extends State<HealthReportPage> {
  Timer? _refreshTimer;

  List<CloudHealthReport> _allReports = [];
  List<CloudHealthReport> _reports = [];

  final _cloudRepo = CloudAdminRepository();
  String? _nextToken, _meshNext, _meshError;
  List<MeshReport> _mesh = [];
  String _source = 'all';
  bool _isLoading = false;
  String _errorMessage = '';
  String _filter = 'all';
  String _assistanceFilter = 'all';
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadReports();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _loadReports(showLoading: false),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  // ── API ──────────────────────────────────────────────
  Future<void> _loadReports(
      {bool showLoading = true, bool more = false}) async {
    if (showLoading && mounted) setState(() => _isLoading = true);
    try {
      final page = more && _nextToken == null
          ? CloudPage<CloudHealthReport>([], null)
          : await _cloudRepo.health(pageToken: more ? _nextToken : null);
      for (var offset = 0; offset < page.rows.length; offset += 3) {
        await Future.wait(page.rows.skip(offset).take(3).map((r) async {
          try {
            r.data['assistance'] = (await AdminApiClient.shared.post({
              'type': 'getHealthReportHandling',
              'uid': r.reporterId
            }))['data'];
            if (r.data['assistance'] is! Map ||
                r.data['assistance']['handling'] is! Map)
              throw const FormatException('無效的協助進度回應');
          } catch (e) {
            r.data.remove('assistance');
            r.data['assistanceError'] = e.toString();
          }
        }));
      }
      final online = more
          ? [..._allReports.where((r) => !r.isMesh), ...page.rows]
          : page.rows;
      try {
        if (!more || _meshNext != null) {
          final m = await AdminApiClient.shared.post({
            'type': 'getMeshReports',
            'limit': 25,
            if (more && _meshNext != null) 'pageToken': _meshNext
          });
          _mesh = mergeMeshReports(
              more ? _mesh : [],
              (m['data'] as List)
                  .map((r) => MeshReport(Map<String, dynamic>.from(r)))
                  .toList());
          _meshNext = m['nextPageToken'];
          _meshError = null;
        }
      } catch (e) {
        _meshError = '$e';
      }
      for (final report in online) {
        report.data['meshSources'] = [
          for (final m in _mesh)
            if (meshMatchesVisibleCloud(m, report.data)) m.data
        ];
      }
      final offline = _mesh
          .where((r) =>
              r.verified &&
              !online.any((c) => meshMatchesVisibleCloud(r, c.data)))
          .map((r) => CloudHealthReport({
                ...r.data,
                'sourceCollection': 'mesh_reports',
                'mesh': r.data,
                'uid': r.handle,
                'name': r.displayName
              }));
      if (!mounted) return;
      setState(() {
        _allReports = [
          ...{for (final r in online) r.reporterId: r}.values,
          ...offline
        ];
        _nextToken = page.next;
        _errorMessage = '';
      });
      _applyFilters();
    } catch (e) {
      if (mounted) setState(() => _errorMessage = e.toString());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handlingChanged() async {
    await _loadReports(showLoading: false);
    if (!mounted) return;
    try {
      await context.read<EmergencyViewModel>().loadEmergencies();
    } on ProviderNotFoundException {/* Standalone page without dashboard. */}
  }

  // ── 篩選 ─────────────────────────────────────────────
  void _applyFilters() {
    List<CloudHealthReport> result = _allReports
        .where((r) =>
            _source == 'all' ||
            (_source == 'mesh' ? r.hasMeshSource : !r.isMesh))
        .toList();
    if (_assistanceFilter != 'all')
      result = result
          .where((r) =>
              r.data['assistance'] is Map &&
              healthEffectiveStatus(r.data['assistance']) == _assistanceFilter)
          .toList();
    if (_filter != 'all') {
      result = result
          .where((r) => _filter == 'undeclared'
              ? r.status == '未宣告' && r.data['sos'] == true
              : _filter == 'unknown'
                  ? !{'safe', 'injured', 'critical'}
                          .contains(_normalizeStatus(r.status)) &&
                      !(r.status == '未宣告' && r.data['sos'] == true)
                  : _normalizeStatus(r.status) == _filter)
          .toList();
    }
    final q = _searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      result = result.where((r) {
        return r.name.toLowerCase().contains(q) ||
            r.reporterId.toLowerCase().contains(q);
      }).toList();
    }
    if (mounted) setState(() => _reports = result);
  }

  // ════════════════════════════════════════════════════
  //  BUILD
  // ════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final safeCount =
        _allReports.where((r) => _normalizeStatus(r.status) == 'safe').length;
    final injuredCount = _allReports
        .where((r) => _normalizeStatus(r.status) == 'injured')
        .length;
    final criticalCount = _allReports
        .where((r) => _normalizeStatus(r.status) == 'critical')
        .length;
    final urgentCount = injuredCount + criticalCount;
    final undeclaredCount = _allReports
        .where((r) => r.status == '未宣告' && r.data['sos'] == true)
        .length;
    final unknownCount = _allReports.length -
        safeCount -
        injuredCount -
        criticalCount -
        undeclaredCount;

    return Container(
      color: _kBg,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 固定頂部（不隨清單滾動）──────────────
            if (widget.showSearch) _buildPageHeader(urgentCount),
            Padding(
              padding:
                  EdgeInsets.fromLTRB(24, widget.showSearch ? 16 : 14, 24, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 統計格同時是篩選（點一下就只看該狀態）
                  _buildStatsRow(
                    total: _allReports.length,
                    safe: safeCount,
                    injured: injuredCount,
                    critical: criticalCount,
                    undeclared: undeclaredCount,
                    unknown: unknownCount,
                    onRefresh: widget.showSearch ? null : _loadReports,
                  ),
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                          '已載入 ${_allReports.length} 份一般／離線回報（非全庫），含 $undeclaredCount 筆未宣告求救；目前顯示 ${_reports.length} 筆。傷患回報＝重傷＋輕傷。${_nextToken != null ? '尚有下一頁。' : ''}',
                          style:
                              const TextStyle(color: _kTextSub, fontSize: 12))),
                  if (widget.showSearch) ...[
                    const SizedBox(height: 12),
                    _buildSearchBar(),
                  ],
                  Wrap(spacing: 12, runSpacing: 4, children: [
                    if (_mesh.any((r) => r.abnormal))
                      TextButton(
                          onPressed: () =>
                              showMeshReports(context, abnormalOnly: true),
                          child: Text(
                              '異常回報紀錄 ${_mesh.where((r) => r.abnormal).length}')),
                    DropdownButton<String>(
                        value: _source,
                        items: const [
                          DropdownMenuItem(value: 'all', child: Text('所有來源')),
                          DropdownMenuItem(
                              value: 'online', child: Text('一般網路')),
                          DropdownMenuItem(value: 'mesh', child: Text('離線中繼'))
                        ],
                        onChanged: (v) {
                          setState(() => _source = v!);
                          _applyFilters();
                        }),
                    if (_meshNext != null)
                      TextButton(
                          onPressed: () => _loadReports(more: true),
                          child: const Text('載入更多離線回報')),
                    if (_meshError != null)
                      Text('離線回報讀取失敗：$_meshError',
                          style: const TextStyle(color: Colors.red)),
                    DropdownButton<String>(
                        value: _assistanceFilter,
                        items: [
                          const DropdownMenuItem(
                              value: 'all', child: Text('全部協助進度')),
                          for (final status in [
                            'pending',
                            'processing',
                            'completed',
                            'withdrawn',
                            'not_required',
                            'unknown'
                          ])
                            DropdownMenuItem(
                                value: status,
                                child: Text(sosHandlingLabel(status))),
                        ],
                        onChanged: (v) {
                          setState(() => _assistanceFilter = v!);
                          _applyFilters();
                        }),
                    if (unknownCount > 0)
                      TextButton(
                          onPressed: () {
                            setState(() => _filter = 'unknown');
                            _applyFilters();
                          },
                          child: Text('狀態待確認 $unknownCount 筆')),
                    if (undeclaredCount > 0)
                      TextButton(
                          onPressed: () {
                            setState(() => _filter = 'undeclared');
                            _applyFilters();
                          },
                          child: Text('僅有求救資訊 $undeclaredCount 筆')),
                  ]),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            // ── 可滾動清單 ──────────────────────────
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                child:
                    Align(alignment: Alignment.topCenter, child: _buildList()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── 搜尋列 ───────────────────────────────────────────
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
          hintText: '搜尋已載入姓名或 ID…',
          hintStyle: const TextStyle(color: _kTextSub, fontSize: 15),
          prefixIcon:
              const Icon(Icons.search_rounded, color: _kTextSub, size: 20),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded,
                      color: _kTextSub, size: 18),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _searchQuery = '');
                    _applyFilters();
                  },
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 13),
        ),
        onChanged: (v) {
          setState(() => _searchQuery = v);
          _applyFilters();
        },
      ),
    );
  }

  // ── 完整頁面標題（管理員側欄使用）──────────────────────
  Widget _buildPageHeader(int urgentCount) {
    return PageHeader(
      title: '健康回報',
      subtitle: 'HEALTH REPORT MANAGEMENT',
      badges: [
        if (_nextToken != null)
          TextButton(
              onPressed: () => _loadReports(more: true),
              child: const Text('載入下一頁')),
        if (urgentCount > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: _kRed.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: _kRed.withValues(alpha: .18)),
            ),
            child: Text('已載入傷患回報 $urgentCount 筆',
                style: const TextStyle(
                    color: _kRed, fontSize: 12, fontWeight: FontWeight.w700)),
          ),
      ],
      actions: [
        PageHeaderButton(
            icon: Icons.refresh_rounded,
            tooltip: '重新整理',
            onPressed: _loadReports),
      ],
    );
  }

  // ── 統計格（同緊急事件：點一下篩選）──────────────────────
  Widget _buildStatsRow({
    required int total,
    required int safe,
    required int injured,
    required int critical,
    required int undeclared,
    int unknown = 0,
    VoidCallback? onRefresh,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(children: [
        _tapCell('全部回報', '$total', Icons.list_alt_rounded, _kBlue, 'all'),
        _vDivider(),
        _tapCell('重傷', '$critical', Icons.warning_amber_rounded, _kCritical,
            'critical'),
        _vDivider(),
        _tapCell('輕傷', '$injured', Icons.healing_rounded, _kOrange, 'injured'),
        _vDivider(),
        _tapCell('安全', '$safe', Icons.verified_user_rounded, _kGreen, 'safe'),
        if (onRefresh != null) ...[
          _vDivider(),
          SizedBox(
            width: 48,
            child: IconButton(
              onPressed: onRefresh,
              tooltip: '重新整理',
              icon: const Icon(Icons.refresh_rounded, color: _kBlue, size: 20),
            ),
          ),
        ],
      ]),
    );
  }

  /// 統計格：選中時淡底色 + 底部色條
  Widget _tapCell(
      String label, String value, IconData icon, Color color, String filter) {
    final sel = _filter == filter;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() => _filter = filter);
          _applyFilters();
        },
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
            Flexible(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(value,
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
                ])),
          ]),
        ),
      ),
    );
  }

  Widget _vDivider() => Container(width: 1, height: 32, color: _kBorder);

  // ── 清單（白底表格，重傷 → 輕傷 → 安全，同狀態新到舊）──────────
  Widget _buildList() {
    if (_isLoading) {
      return const Center(
          child: CircularProgressIndicator(color: _kBlue, strokeWidth: 2.5));
    }
    if (_errorMessage.isNotEmpty) return _buildError();
    if (_allReports.isEmpty) return _buildEmpty('目前沒有健康回報資料');

    const rank = {'critical': 0, 'injured': 1, 'safe': 2};
    final list = List<CloudHealthReport>.from(_reports)
      ..sort((a, b) {
        final ra = rank[_normalizeStatus(a.status)] ?? 3;
        final rb = rank[_normalizeStatus(b.status)] ?? 3;
        if (ra != rb) return ra.compareTo(rb);
        return (b.reportTime?.millisecondsSinceEpoch ?? -1)
            .compareTo(a.reportTime?.millisecondsSinceEpoch ?? -1);
      });
    final filterLabel = _filter == 'all' ? '' : '・${_translateStatus(_filter)}';
    final q = _searchQuery.trim();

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
            color: _kCardBg2,
            border: Border(bottom: BorderSide(color: _kBorder)),
          ),
          child: Row(children: [
            Text('健康回報$filterLabel',
                style: const TextStyle(
                    color: _kTextMain,
                    fontSize: 16,
                    fontWeight: FontWeight.w800)),
            const Spacer(),
            Text('共 ${list.length} 筆',
                style: const TextStyle(
                    color: _kTextMain,
                    fontSize: 14,
                    fontWeight: FontWeight.w600)),
          ]),
        ),
        Flexible(
          child: list.isEmpty
              ? Center(
                  child: Text(
                      q.isNotEmpty
                          ? '找不到符合「$q」的回報'
                          : '沒有「${_translateStatus(_filter)}」的回報',
                      style: const TextStyle(color: _kTextSub, fontSize: 15)))
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: list.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: Color(0xFFF1F5F9)),
                  itemBuilder: (_, i) => _buildReportRow(list[i]),
                ),
        ),
      ]),
    );
  }

  // ── 回報列（白底、狀態標籤、右側操作按鈕）──────────────────
  Widget _buildReportRow(CloudHealthReport r) {
    final color = _statusColor(r.status);
    final desc = r.description?.trim() ?? '';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                  color: color.withValues(alpha: .32),
                  blurRadius: 10,
                  offset: const Offset(0, 3)),
            ],
          ),
          child: Icon(_statusIcon(r.status), color: Colors.white, size: 21),
        ),
        const SizedBox(width: 13),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 160,
                    child: Text(
                        r.name.isNotEmpty ? r.name : '用戶 ${r.reporterId}',
                        style: const TextStyle(
                            color: _kTextMain,
                            fontSize: 16,
                            fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                      width: 140,
                      child: Text(r.reporterId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              const TextStyle(color: _kTextSub, fontSize: 14))),
                  const SizedBox(width: 8),
                  _statusBadge(r.status),
                  AdminStatusTag(r.sourceLabel),
                  const SizedBox(width: 8),
                  Text(_fmt(r.reportTime),
                      style: const TextStyle(color: _kTextSub, fontSize: 13)),
                ]),
            const SizedBox(height: 4),
            Text(
              [
                if ((r.phone ?? '').trim().isNotEmpty) r.phone ?? '未提供',
                _locationName(r)
              ].join('　'),
              style: const TextStyle(color: _kTextSub, fontSize: 14),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (desc.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('說明：$desc',
                  style: const TextStyle(color: _kTextMain, fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ],
          ]),
        ),
        const SizedBox(width: 12),
        Expanded(
            child: Align(
                alignment: Alignment.centerRight,
                child: r.isMesh
                    ? Wrap(spacing: 8, runSpacing: 6, children: [
                        MeshHandling(
                            report: MeshReport(r.data['mesh']),
                            onDetails: () => showMeshDetail(
                                context, MeshReport(r.data['mesh'])),
                            compact: true,
                            onChanged: _handlingChanged),
                      ])
                    : HealthAssistance(
                        key: ValueKey(r.reporterId),
                        uid: r.reporterId,
                        compact: true,
                        initialData: r.data['assistance'] is Map
                            ? Map<String, dynamic>.from(r.data['assistance'])
                            : null,
                        onDetails: () => _showDetail(r),
                        onChanged: _handlingChanged))),
      ]),
    );
  }

  // ── 詳情 Dialog ──────────────────────────────────────
  Future<void> _showDetail(CloudHealthReport r) async {
    final pairedSources =
        (r.data['meshSources'] as List? ?? []).cast<Map<String, dynamic>>();
    try {
      r = CloudHealthReport(Map<String, dynamic>.from(
          (await AdminApiClient.shared.post({
        'type': 'getFirebaseHealthReportById',
        'uid': r.reporterId
      }))['data']));
      r.data['meshSources'] = [
        for (final source in pairedSources)
          if (meshMatchesVisibleCloud(MeshReport(source), r.data)) source
      ];
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      return;
    }
    try {
      r.data['profile'] = (await _cloudRepo.user(r.reporterId)).data;
    } catch (error) {
      r.data['profileError'] = error.toString();
    }
    if (!mounted) return;
    final color = _statusColor(r.status);
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .35),
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: 480,
          decoration: BoxDecoration(
            color: _kCardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _kBorder),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // 標題
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
              child: Row(children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: [
                      BoxShadow(
                          color: color.withValues(alpha: .32),
                          blurRadius: 10,
                          offset: const Offset(0, 3)),
                    ],
                  ),
                  child: Icon(_statusIcon(r.status),
                      color: Colors.white, size: 23),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.name,
                            style: const TextStyle(
                                color: _kTextMain,
                                fontSize: 17,
                                fontWeight: FontWeight.w800)),
                        const SizedBox(height: 3),
                        Row(children: [
                          _statusBadge(r.status),
                          AdminStatusTag(r.sourceLabel),
                          if (r.isMesh &&
                              r.data['signatureStatus'] != 'signature_verified')
                            const AdminStatusTag('未驗證'),
                          const SizedBox(width: 8),
                          Flexible(
                              child: Text('ID：${r.reporterId}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: _kTextSub, fontSize: 13))),
                        ]),
                      ]),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: _kTextSub, size: 18),
                ),
              ]),
            ),
            const Divider(height: 1, color: _kBorder),
            Flexible(
                child: SingleChildScrollView(
                    child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(children: [
                if (r.data['profileError'] != null)
                  Text('救援聯絡資料讀取失敗：${r.data['profileError']}',
                      style: const TextStyle(color: _kRed)),
                const Text('聯絡資訊為用戶最新填寫資料；位置為回報位置。'),
                _dialogRow('UID', r.reporterId),
                if (r.data['profile']?['medicalInfo'] != null ||
                    r.data['profileError'] != null)
                  _dialogRow(
                      '病史／過敏',
                      r.data['profileError'] != null
                          ? '讀取失敗'
                          : r.data['profile']?['medicalInfo']?.toString() ??
                              '未提供'),
                _dialogRow(
                    '聯絡電話',
                    r.data['profileError'] != null
                        ? '讀取失敗，請重新查詢'
                        : r.phone ?? '未提供'),
                if (r.data['profile']?['emergencyContactName'] != null)
                  _dialogRow(
                      '緊急聯絡人',
                      r.data['profile']?['emergencyContactName']?.toString() ??
                          '未提供'),
                if (r.data['profile']?['emergencyContactPhone'] != null)
                  _dialogRow(
                      '緊急聯絡電話',
                      r.data['profile']?['emergencyContactPhone']?.toString() ??
                          '未提供'),
                if (r.bloodType != null || r.data['profileError'] != null)
                  _dialogRow(
                      '血型',
                      r.data['profileError'] != null
                          ? '讀取失敗，請重新查詢'
                          : r.bloodType ?? '未提供'),
                _dialogRow('狀態', _translateStatus(_normalizeStatus(r.status))),
                _dialogRow('回報時間', taiwanTime(r.reportTime)),
                _dialogRow('資料來源', r.sourceLabel),
                for (final source in r.data['meshSources'] as List? ?? [])
                  TextButton(
                      onPressed: () => showMeshDetail(context,
                          MeshReport(Map<String, dynamic>.from(source))),
                      child: Text('查看離線中繼來源 ${source['reporterHandle']}')),
                HealthAssistance(
                    uid: r.reporterId, onChanged: _handlingChanged),
                _dialogRow('地點', _locationName(r)),
                _dialogRow(
                    '位置座標', r.hasCoordinates ? '${r.lat}, ${r.lng}' : '未提供'),
                _dialogRow(
                    '補充說明',
                    (r.description != null && r.description!.trim().isNotEmpty)
                        ? r.description!
                        : '無'),
                if (r.hasCoordinates) ...[
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => FullMapPage(
                                    showReferenceCircle: false,
                                    lat: r.lat!,
                                    lng: r.lng!)));
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        decoration: BoxDecoration(
                          color: _kBlue.withValues(alpha: .06),
                          borderRadius: BorderRadius.circular(8),
                          border:
                              Border.all(color: _kBlue.withValues(alpha: .2)),
                        ),
                        child: const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.map_outlined, color: _kBlue, size: 16),
                              SizedBox(width: 6),
                              Text('打開全屏地圖',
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
            ))),
          ]),
        ),
      ),
    );
  }

  Widget _dialogRow(String label, String value) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
          color: _kCardBg2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: _kBorder)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 88,
          child: Text(label,
              style: const TextStyle(
                  color: _kTextSub, fontSize: 14, fontWeight: FontWeight.w500)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value.isEmpty ? '未填寫' : value,
            style: const TextStyle(
                color: _kTextMain, fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
      ]),
    );
  }

  // ── 錯誤 / 空狀態 ──────────────────────────────────────
  Widget _buildError() {
    return Center(
      child: Container(
        width: 420,
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: _kCardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _kRed.withValues(alpha: .2)),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
                color: _kRed.withValues(alpha: .08), shape: BoxShape.circle),
            child: const Icon(Icons.error_outline, color: _kRed, size: 26),
          ),
          const SizedBox(height: 14),
          Text(_errorMessage,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _kRed, fontSize: 15)),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: () => _loadReports(),
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('重新載入'),
            style: OutlinedButton.styleFrom(
                foregroundColor: _kBlue,
                side: BorderSide(color: _kBlue.withValues(alpha: .4))),
          ),
        ]),
      ),
    );
  }

  Widget _buildEmpty(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(48),
      decoration: BoxDecoration(
          color: _kCardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _kBorder)),
      child: Column(children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
              color: _kTextSub.withValues(alpha: .06), shape: BoxShape.circle),
          child: const Icon(Icons.inbox_outlined, size: 26, color: _kTextSub),
        ),
        const SizedBox(height: 12),
        Text(text,
            style: const TextStyle(
                color: _kTextSub, fontSize: 15, fontWeight: FontWeight.w500)),
      ]),
    );
  }

  // ── 共用小元件 ─────────────────────────────────────────
  Widget _statusBadge(String status) {
    final color = _statusColor(status);
    final text = _translateStatus(_normalizeStatus(status));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
          color: color.withValues(alpha: .08),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: .2))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(text,
            style: TextStyle(
                color: color, fontSize: 13, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  // ── 工具方法 ──────────────────────────────────────────
  Color _statusColor(String status) {
    switch (_normalizeStatus(status)) {
      case 'safe':
        return _kGreen;
      case 'injured':
        return _kOrange;
      case 'critical':
        return _kCritical;
      default:
        return _kBlue;
    }
  }

  IconData _statusIcon(String status) {
    switch (_normalizeStatus(status)) {
      case 'safe':
        return Icons.verified_user_rounded;
      case 'injured':
        return Icons.healing_rounded;
      case 'critical':
        return Icons.warning_amber_rounded;
      default:
        return Icons.info_outline_rounded;
    }
  }

  String _normalizeStatus(String status) {
    final s = status.trim().toLowerCase();
    if (s == 'safe' || s == '安全') return 'safe';
    if (s == 'injured' || s == 'minor' || s == '輕傷' || s == '轻伤')
      return 'injured';
    if (s == 'critical' || s == '重傷' || s == '重伤') return 'critical';
    return s;
  }

  String _translateStatus(String s) {
    switch (s) {
      case 'safe':
        return '安全';
      case 'injured':
        return '輕傷';
      case 'critical':
        return '重傷';
      case 'undeclared':
        return '僅有求救資訊';
      case 'unknown':
        return '資料待確認';
      default:
        return s;
    }
  }

  String _fmt(DateTime? t) => taiwanTime(t);

  String _locationName(CloudHealthReport r) {
    if (r.address?.isNotEmpty == true) return r.address!;
    if (r.lat == null || r.lng == null) return '未知地點';
    return '${r.lat!.toStringAsFixed(5)}, ${r.lng!.toStringAsFixed(5)}';
  }
}
