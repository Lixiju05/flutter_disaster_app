import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'admin_list_style.dart';
import 'helper_identity.dart';
import 'rescue_confirmation_dialog.dart';
import '../services/admin_api_client.dart';
import '../../core/taiwan_time.dart';
import '../../core/models/cloud_admin_models.dart';

String healthEffectiveStatus(Map data) {
  if (data['effectiveStatus'] is String) return data['effectiveStatus'];
  final linked = data['linkedSos'];
  if (linked?['resident']?['state'] == 'withdrawn') return 'withdrawn';
  if (linked != null) return linked['handling']['status'];
  if (data['healthStatus'] == '安全') return 'not_required';
  return data['handling']?['status'] ?? 'unknown';
}

Map? healthEffectiveSos(Map data) =>
    data['effectiveSource'] == 'health' ? null : data['linkedSos'] as Map?;

class HealthAssistance extends StatefulWidget {
  final String uid;
  final bool readOnly;
  final bool compact;
  final Map<String, dynamic>? initialData;
  final VoidCallback? onDetails;
  final Future<void> Function()? onChanged;
  const HealthAssistance(
      {super.key,
      required this.uid,
      this.readOnly = false,
      this.compact = false,
      this.initialData,
      this.onDetails,
      this.onChanged});
  @override
  State<HealthAssistance> createState() => _HealthAssistanceState();
}

class _HealthAssistanceState extends State<HealthAssistance> {
  Map<String, dynamic>? data;
  String? error;
  bool busy = false;
  Map<String, dynamic>? retry;
  List<dynamic> history = [];
  String? next;
  final note = TextEditingController();
  @override
  void initState() {
    super.initState();
    data = widget.initialData;
    if (!widget.compact || data == null) load();
  }

  @override
  void didUpdateWidget(covariant HealthAssistance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialData != oldWidget.initialData && !busy)
      data = widget.initialData;
  }

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final a = await AdminApiClient.shared
          .post({'type': 'getHealthReportHandling', 'uid': widget.uid});
      final linked = a['data'] is Map ? healthEffectiveSos(a['data']) : null;
      final b = await AdminApiClient.shared.post(linked == null
          ? {'type': 'getHealthReportActions', 'uid': widget.uid}
          : {'type': 'getSosEventActions', 'sosEventId': linked['sosEventId']});
      if (a['data'] is! Map ||
          a['data']['handling'] is! Map ||
          b['data'] is! Map ||
          b['data']['actions'] is! List)
        throw const FormatException('無效的協助進度回應');
      if (mounted)
        setState(() {
          data = Map<String, dynamic>.from(a['data']);
          history = b['data']['actions'];
          next = b['data']['nextPageToken'];
          error = null;
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> more() async {
    try {
      final linked = data == null ? null : healthEffectiveSos(data!);
      final r = await AdminApiClient.shared.post({
        'type':
            linked == null ? 'getHealthReportActions' : 'getSosEventActions',
        if (linked == null)
          'uid': widget.uid
        else
          'sosEventId': linked['sosEventId'],
        'pageToken': next
      });
      if (mounted)
        setState(() {
          history.addAll(r['data']['actions']);
          next = r['data']['nextPageToken'];
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> act(bool complete) async {
    if (busy || data == null) return;
    Map<String, String>? confirmation;
    if (complete && retry == null) {
      confirmation =
          await confirmRescueCompletion(context, initialNote: note.text.trim());
      if (!mounted || confirmation == null) return;
    }
    final linked = healthEffectiveSos(data!);
    final h = linked?['handling'] ?? data!['handling'];
    final body = retry ??= {
      'type': linked != null
          ? (complete
              ? 'completeSosEventProcessing'
              : 'startSosEventProcessing')
          : (complete
              ? 'completeHealthReportProcessing'
              : 'startHealthReportProcessing'),
      if (linked != null)
        'sosEventId': linked['sosEventId']
      else ...{
        'uid': widget.uid,
        'reportRevision': h['reportRevision'],
        'note': note.text.trim()
      },
      if (confirmation != null) ...confirmation,
      'expectedVersion': h['version'],
      'clientRequestId': const Uuid().v4()
    };
    setState(() => busy = true);
    try {
      await AdminApiClient.shared.post(body);
      retry = null;
      await load();
      await widget.onChanged?.call();
    } catch (e) {
      if (e is AdminApiError && [400, 409].contains(e.status)) {
        retry = null;
        await load();
        await widget.onChanged?.call();
      }
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (data == null && widget.compact)
      return Wrap(spacing: 8, children: [
        if (widget.onDetails != null)
          AdminListAction('詳情', onPressed: widget.onDetails),
        error != null
            ? const Text('進度讀取失敗', style: TextStyle(color: Colors.red))
            : const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
      ]);
    if (data == null)
      return error != null
          ? Text('協助進度讀取失敗：$error', style: const TextStyle(color: Colors.red))
          : const LinearProgressIndicator();
    final linked = healthEffectiveSos(data!);
    final h = linked?['handling'] ?? data!['handling'];
    final status = healthEffectiveStatus(data!);
    final aid = data!['mutualAid'] as Map?;
    final eligible = ['輕傷', '重傷'].contains(data!['healthStatus']);
    final allowed = !widget.readOnly &&
        (eligible || linked != null || h['status'] == 'processing') &&
        ['pending', 'processing'].contains(status) &&
        linked?['resident']?['state'] != 'withdrawn';
    final label = sosHandlingLabel(status);
    final badge = AdminStatusTag(label, status: status);
    final action = AdminListAction(
        status == 'processing' ? (widget.compact ? '完成' : '完成處理') : '開始處理',
        color: status == 'processing'
            ? const Color(0xFF16A34A)
            : const Color(0xFF2563EB),
        filled: status == 'processing',
        onPressed: busy ? null : () => act(status == 'processing'));
    if (widget.compact)
      return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  badge,
                  if (widget.onDetails != null)
                    AdminListAction('詳情', onPressed: widget.onDetails),
                  if (allowed) action,
                ]),
            if (error != null)
              SizedBox(
                  width: 260,
                  child: Text(error!,
                      style: const TextStyle(color: Colors.red, fontSize: 12))),
          ]);
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          _section('協助進度', [
            badge,
            if (linked != null) const Text('已關聯同一 SOS 案件，共用處理進度。'),
            if (status == 'not_required') const Text('此回報無需傷患處理；缺少資料不代表安全。'),
            if (linked?['resident']?['state'] == 'withdrawn')
              const Text('用戶已撤回求救，不可繼續處理。'),
            if (allowed) action
          ]),
          _section('社區互助', [
            if (aid?['applicable'] == false)
              const Text('無互助需求')
            else
              Text('互助狀態：${{
                    'waiting': '等待協助',
                    'accepted': '協助中',
                    'done': '協助完成'
                  }[aid?['taskStatus']] ?? '未提供'}'),
            HelperIdentity(aid: aid),
            if (aid?['taskStatus'] == 'done')
              const Text('協助者回報完成；管理端處理進度另行記錄。'),
          ]),
          if (h['startedAt'] != null || h['completedAt'] != null)
            _section('處理時間', [
              _value('開始時間', taiwanTime(h['startedAt'])),
              _value('完成時間', taiwanTime(h['completedAt'])),
            ]),
          if ((!widget.readOnly &&
                  eligible &&
                  linked == null &&
                  ['pending', 'processing'].contains(status)) ||
              (h['note'] is String && (h['note'] as String).trim().isNotEmpty))
            _section('處理備註', [
              if (!widget.readOnly &&
                  eligible &&
                  linked == null &&
                  status != 'completed')
                TextField(
                    controller: note,
                    maxLength: 500,
                    maxLines: 2,
                    decoration: const InputDecoration(
                        labelText: '處理備註（選填）',
                        counterText: '',
                        border: OutlineInputBorder()))
              else
                Text('${h['note'] ?? '未填寫'}'),
            ]),
          _section('操作紀錄', [
            if (history.isEmpty)
              Text(linked != null ? '尚無 SOS 處理紀錄' : '尚無處理紀錄'),
            for (final a in history)
              Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8)),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${taiwanTime(a['createdAt'] ?? a['actedAt'])}  ${[
                              'startHealthReportProcessing',
                              'startSosEventProcessing'
                            ].contains(a['action']) ? '開始處理' : '完成處理'}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        if (a['note'] != null && a['note'] != '')
                          Text('備註：${a['note']}'),
                        SelectableText(
                            '操作管理員 UID：${a['actorFirebaseUid'] ?? '未提供'}',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.blueGrey)),
                      ])),
            if (next != null)
              TextButton(onPressed: more, child: const Text('更多處理紀錄')),
          ]),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.red)),
        ]);
  }

  Widget _value(String label, String value) =>
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 88,
            child: Text(label, style: const TextStyle(color: Colors.blueGrey))),
        const SizedBox(width: 12),
        Expanded(child: Text(value))
      ]);
  Widget _section(String title, List<Widget> children) => Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFE5E7EB))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        const SizedBox(height: 10),
        for (final child in children)
          Padding(padding: const EdgeInsets.only(bottom: 8), child: child),
      ]));
}
