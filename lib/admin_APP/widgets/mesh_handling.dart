import '../../core/presentation_mode.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../../core/api_config.dart';
import '../../core/hosted_capability.dart';
import '../../core/models/mesh_report.dart';
import '../../core/models/cloud_admin_models.dart';
import '../../core/taiwan_time.dart';
import '../services/admin_api_client.dart';
import 'admin_list_style.dart';
import 'rescue_confirmation_dialog.dart';

/// Never routes a Handle/snapshot through the resident SOS event APIs.
class MeshHandling extends StatefulWidget {
  final MeshReport report;
  final bool compact;
  final VoidCallback? onDetails;
  final Future<void> Function()? onChanged;
  const MeshHandling(
      {super.key,
      required this.report,
      this.compact = false,
      this.onDetails,
      this.onChanged});
  @override
  State<MeshHandling> createState() => _MeshHandlingState();
}

class _MeshHandlingState extends State<MeshHandling> {
  static const localRequested =
      bool.fromEnvironment('LOCAL_MESH_HANDLING_ENABLED');
  bool get local =>
      (localRequested && !ApiConfig.staging && !ApiConfig.liveReadonly) ||
      HostedCapability.module('mesh');
  Map<String, dynamic>? state, retry;
  List<dynamic> history = [];
  String? error, next;
  bool busy = false;
  int readEpoch = 0;
  String get status =>
      state?['handling']?['status'] ??
      widget.report.data['handling']?['status'] ??
      'unknown';
  bool get eligible =>
      widget.report.verified &&
      widget.report.data['requiresAssistance'] == true;
  @override
  void initState() {
    super.initState();
    if ((local || ApiConfig.productionSources) && eligible) load();
  }

  @override
  void didUpdateWidget(covariant MeshHandling old) {
    super.didUpdateWidget(old);
    if (!busy &&
        (old.report.key != widget.report.key ||
            old.report.data['handlingSnapshotKey'] !=
                widget.report.data['handlingSnapshotKey'] ||
            old.report.verified != widget.report.verified ||
            old.report.data['handling']?['version'] !=
                widget.report.data['handling']?['version'])) {
      state = null;
      history = [];
      retry = null;
      if ((local || ApiConfig.productionSources) && eligible) load();
    }
  }

  Future<void> load({bool more = false}) async {
    final epoch = ++readEpoch,
        handle = widget.report.handle,
        key = widget.report.data['handlingSnapshotKey'];
    try {
      final a = await AdminApiClient.shared.post({
        'type': 'getMeshReportHandling',
        'reporterHandle': widget.report.handle
      });
      final b = widget.compact
          ? <String, dynamic>{
              'data': {'actions': <Object>[], 'nextPageToken': null}
            }
          : await AdminApiClient.shared.post({
              'type': 'getMeshReportActions',
              'reporterHandle': widget.report.handle,
              if (more && next != null) 'pageToken': next
            });
      if (mounted &&
          epoch == readEpoch &&
          handle == widget.report.handle &&
          key == widget.report.data['handlingSnapshotKey'])
        setState(() {
          state = Map<String, dynamic>.from(a['data']);
          history = more
              ? [...history, ...b['data']['actions']]
              : b['data']['actions'];
          next = b['data']['nextPageToken'];
          error = null;
        });
    } catch (e) {
      if (mounted && epoch == readEpoch) setState(() => error = '$e');
    }
  }

  Future<void> act() async {
    if (busy ||
        !local ||
        !eligible ||
        ApiConfig.businessWritesDisabled ||
        state == null) return;
    final complete = status == 'processing';
    final snapshotKey = state!['snapshotKey'],
        version = state!['handling']['version'];
    final handle = widget.report.handle;
    setState(() => busy = true);
    final confirmation =
        complete ? await confirmRescueCompletion(context) : null;
    if (!mounted) return;
    if (complete && confirmation == null) {
      setState(() => busy = false);
      return;
    }
    retry ??= {
      'type': complete
          ? 'completeMeshReportProcessing'
          : 'startMeshReportProcessing',
      'reporterHandle': handle,
      'snapshotKey': snapshotKey,
      'expectedVersion': version,
      'clientRequestId': const Uuid().v4(),
      if (confirmation != null) ...confirmation
    };
    try {
      await AdminApiClient.shared.post(retry!);
      retry = null;
      await load();
      await widget.onChanged?.call();
    } catch (e) {
      if (e is AdminApiError && [400, 409].contains(e.status)) {
        retry = null;
        await load();
      }
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reason = !local
        ? '此來源尚未核准完整求救週期；僅本機合成回報可試行處理'
        : ApiConfig.businessWritesDisabled
            ? '目前環境唯讀'
            : !eligible
                ? '回報未通過驗章或無協助需求'
                : state == null
                    ? '處理進度尚未載入'
                    : null;
    final controls = Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          AdminStatusTag(sosHandlingLabel(status), status: status),
          if (widget.onDetails != null)
            AdminListAction('詳情', onPressed: widget.onDetails),
          if (status != 'completed' &&
              widget.report.data['requiresAssistance'] == true)
            Tooltip(
                message: reason ?? '只記錄這份回報；不代表手機已收到進度',
                child: AdminListAction(status == 'processing' ? '完成處理' : '開始處理',
                    filled: status == 'processing',
                    color: status == 'processing'
                        ? const Color(0xFF16A34A)
                        : const Color(0xFF2563EB),
                    onPressed: reason != null || busy ? null : act))
        ]);
    if (widget.compact)
      return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            controls,
            if (error != null)
              const Text('進度讀取／更新失敗，請重試',
                  style: TextStyle(color: Colors.red, fontSize: 12))
          ]);
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(),
          const Text('管理端回報處理', style: TextStyle(fontWeight: FontWeight.bold)),
          controls,
          Text(reason ??
              (PresentationMode.enabled
                  ? '處理此份回報；新回報需重新確認，手機尚無進度同步。'
                  : '處理此份已驗簽回報；新回報需重新確認，手機尚無進度同步。')),
          for (final h in history)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: SelectableText(
                    '${taiwanTime(h['createdAt'])} ${h['action'] == 'startMeshReportProcessing' ? '開始處理' : '完成處理'}\n管理員 UID：${h['actorFirebaseUid']}\n${h['note'] ?? ''}')),
          if (next != null)
            TextButton(
                onPressed: () => load(more: true), child: const Text('更多操作紀錄')),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.red))
        ]);
  }
}
