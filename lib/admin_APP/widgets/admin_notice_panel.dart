import '../../core/presentation_mode.dart';
import 'notice_recipients.dart';
import 'page_header.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/api_config.dart';
import '../services/admin_api_client.dart';
import '../services/admin_notice/notice_wire.dart';
import '../services/admin_notice/notice_repository.dart';
import '../services/admin_notice/notice_compose.dart';
import '../services/admin_notice/notice_key_picker.dart';
import '../../core/taiwan_time.dart';

class AdminNoticePanel extends StatefulWidget {
  final NoticeRepository? repository;
  final String? initialHandle;
  final Widget? legacyHistory;
  final List<String> initialUids;
  final String initialContent, initialTitle;
  final Map<String, String> initialNames;
  final bool composeOnly;
  const AdminNoticePanel(
      {super.key,
      this.repository,
      this.initialHandle,
      this.legacyHistory,
      this.initialUids = const [],
      this.initialContent = '',
      this.initialTitle = '',
      this.initialNames = const {},
      this.composeOnly = false});
  @override
  State<AdminNoticePanel> createState() => _AdminNoticePanelState();
}

class _AdminNoticePanelState extends State<AdminNoticePanel>
    with SingleTickerProviderStateMixin {
  late final TabController tabs;
  bool legacy = false;
  late final repo = widget.repository ?? NoticeRepository();
  final title = TextEditingController(),
      content = TextEditingController(),
      uids = TextEditingController(),
      handles = TextEditingController();
  NoticeSigningKey? key;
  bool targeted = true, busy = false, composeOpen = false;
  int level = 1, hours = 1;
  String? error, success, replaces;
  Map<String, dynamic>? original;
  List<Map<String, dynamic>> records = [], pending = [];
  List<String> warnings = [];
  List<Map<String, dynamic>> devices = [];
  @override
  void initState() {
    super.initState();
    tabs = TabController(length: 2, vsync: this);
    tabs.addListener(() {
      if (tabs.index != 0 && key != null) {
        key?.clear();
        key = null;
        if (mounted) setState(() {});
      }
    });
    if (widget.initialHandle != null) {
      targeted = true;
      handles.text = widget.initialHandle!;
    }
    uids.text = widget.initialUids.join(',');
    content.text = widget.initialContent;
    title.text = widget.initialTitle;
    AdminSession.instance.addListener(sessionChanged);
    if (!widget.composeOnly) load();
  }

  void sessionChanged() {
    key?.clear();
    key = null;
    pending = [];
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AdminSession.instance.removeListener(sessionChanged);
    key?.clear();
    tabs.dispose();
    repo.close();
    title.dispose();
    content.dispose();
    uids.dispose();
    handles.dispose();
    super.dispose();
  }

  List<String> values(TextEditingController c) => c.text
      .split(RegExp(r'[,，\s]+'))
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();
  String failure(Object e) {
    final code = '$e';
    if (code.contains('NOTICE_HANDLE_AMBIGUOUS'))
      return '回報代號有多個帳號宣稱，請先核對裝置登記；整批未發布。';
    if (code.contains('NOTICE_RECIPIENT_HAS_NO_DEVICE'))
      return '所選對象沒有有效接收公鑰，整批未發布。';
    if (code.contains('NOTICE_ADMIN_REQUIRED') ||
        code.contains('NOTICE_LOGIN_REQUIRED')) return '登入或管理員身分驗證失敗，請重新登入。';
    if (code.contains('NOTICE_KEY')) return '簽章金鑰無效或未載入，請確認與已登記公鑰相符。';
    if (code.contains('NOTICE_CREATE_CONFLICT') ||
        code.contains('NOTICE_REPLACE')) return '此通知已變更，請重新整理後核對。';
    return '通知服務未確認操作，請稍後重試；診斷代碼：$e';
  }

  Future<void> load() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      records = await repo.history();
      error = null;
    } catch (e) {
      error = failure(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> selectKey() async {
    key?.clear();
    key = null;
    try {
      final epoch = AdminSession.instance.generation;
      final text = await pickNoticeKey();
      if (text == null) return;
      final candidate = await NoticeSigningKey.load(text, 1, repo.publicKeys);
      if (!mounted || epoch != AdminSession.instance.generation) {
        candidate.clear();
        return;
      }
      key = candidate;
      error = null;
    } catch (e) {
      error = failure(e);
    }
    if (mounted) setState(() {});
  }

  Future<bool> confirm(String title, String summary) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                  title: Text(title),
                  content: SingleChildScrollView(child: Text(summary)),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c, false),
                        child: const Text('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('確認發布'))
                  ])) ??
      false;
  String get noticeText => title.text.trim().isEmpty
      ? content.text
      : '${title.text.trim()}\n${content.text}';
  bool get recipientReady =>
      !targeted || values(uids).isNotEmpty || values(handles).isNotEmpty;
  Future<void> prepare() async {
    if (ApiConfig.noticeWritesDisabled || busy) return;
    setState(() => busy = true);
    try {
      if (key == null) throw const NoticeError('NOTICE_KEY_REQUIRED');
      final targets = targeted
          ? await repo.resolve(values(uids), values(handles))
          : (devices: <Map<String, dynamic>>[], warnings: <String>[]);
      devices = targets.devices;
      warnings = targets.warnings;
      if (warnings.any((w) => w.contains('多個帳號宣稱')))
        throw const NoticeError('NOTICE_HANDLE_AMBIGUOUS');
      var expiry = DateTime.now().add(Duration(hours: hours));
      final oldExpiry = original?['expiresAt'];
      if (oldExpiry is DateTime && expiry.isBefore(oldExpiry))
        expiry = oldExpiry;
      pending = await key!.useOnce((signingKey) => composeNotices(
          repo: repo,
          key: signingKey,
          level: level,
          content: noticeText,
          expiry: expiry,
          targeted: targeted,
          uids: values(uids),
          handles: values(handles),
          devices: devices,
          replaces: replaces,
          publicKeys: repo.publicKeys));
      key = null;
      if (!mounted) {
        return;
      }
      final ok = await confirm(
          '預覽訊息通知',
          '${targeted ? '指定通知' : '全體廣播'}・${[
            '一般',
            '重要',
            '緊急'
          ][level - 1]}\n${noticeText}\nUTF-8：${utf8.encode(noticeText).length}/300 bytes\n裝置：${devices.length}；公告：${pending.length} 則\n有效至：${taiwanTime(expiry.toIso8601String())}\n${warnings.join('\n')}\n只代表發布，不能保證手機送達。');
      if (!ok) {
        pending = [];
        return;
      }
      await repo.publish(pending,
          replaced: replaces == null ? [] : [replaces!]);
      pending = [];
      success = '已建立簽章公告；手機送達／已讀需另查回條';
      error = null;
      records = await repo.history();
    } catch (e) {
      error = '${failure(e)}（提交未確認時，請保留本頁重試相同批次）';
    } finally {
      key?.clear();
      key = null;
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> retry() async {
    if (busy || pending.isEmpty || ApiConfig.noticeWritesDisabled) return;
    setState(() => busy = true);
    try {
      await repo.publish(pending,
          replaced: replaces == null ? [] : [replaces!]);
      pending = [];
      success = '相同批次已確認發布';
      error = null;
      records = await repo.history();
    } catch (e) {
      error = failure(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool replaced(Map r) =>
      r['replacement'] != null || records.any((n) => n['replaces'] == r['id']);
  String status(Map r) => r['content'] == ''
      ? '撤回公告'
      : replaced(r)
          ? (r['replacement']?['withdrawal'] == true ? '已撤回' : '已更正')
          : r['expiresAt'] is DateTime &&
                  (r['expiresAt'] as DateTime).isBefore(DateTime.now())
              ? '已過期'
              : '有效';
  Future<void> receipt(Map r) async {
    try {
      final rows = await repo.receipts(r['id']);
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('收件者回報（最多100筆，非每裝置證明）'),
                  content: SizedBox(
                      width: 520,
                      child: SingleChildScrollView(
                          child: Text(rows.isEmpty
                              ? '尚無回條，不代表手機未收到'
                              : [
                                  for (final row in rows)
                                    'UID：${row['id']}\n送達：${taiwanTime((row['deliveredAt'] as DateTime?)?.toIso8601String())}\n已讀：${taiwanTime((row['readAt'] as DateTime?)?.toIso8601String())}；途徑：${row['via']}'
                                ].join('\n\n')))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('關閉'))
                  ]));
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void correct(Map<String, dynamic> r) {
    key?.clear();
    key = null;
    original = r;
    replaces = r['id'];
    title.clear();
    content.text = r['content'];
    targeted = r['kind'] == 'targeted';
    level = ['info', 'important', 'urgent'].indexOf(r['level']) + 1;
    uids.text = (r['recipientUids'] as List? ?? []).join(',');
    handles.text = (r['recipientHandles'] as List? ?? []).join(',');
    pending = [];
    tabs.animateTo(0);
    composeOpen = true;
    setState(() {});
  }

  Future<void> revoke(Map<String, dynamic> r, {bool batch = false}) async {
    if (ApiConfig.noticeWritesDisabled || busy) return;
    setState(() => busy = true);
    try {
      final originals = batch ? await repo.batchRecords(r['batchId']) : [r];
      if (!mounted) {
        return;
      }
      if (originals.any((n) => replaced(n) || n['content'] == '')) {
        setState(() => error = '原公告已有更正／撤回，不可重複操作');
        return;
      }
      if (key == null) await selectKey();
      if (key == null || !mounted) return;
      final all = await key!.useOnce((signingKey) async {
        final signed = <Map<String, dynamic>>[];
        for (final old in originals) {
          var expiry = old['expiresAt'] as DateTime;
          final minimum = DateTime.now().add(const Duration(hours: 1));
          if (expiry.isBefore(minimum)) expiry = minimum;
          signed.addAll(await composeNotices(
              repo: repo,
              key: signingKey,
              level: ['info', 'important', 'urgent'].indexOf(old['level']) + 1,
              content: '',
              expiry: expiry,
              targeted: false,
              replaces: old['id'],
              publicKeys: repo.publicKeys));
        }
        return signed;
      });
      key = null;
      if (!mounted) {
        return;
      }
      if (!await confirm('撤回公告', '將以 ${all.length} 則簽章空白廣播撤回，全部原子發布；不刪除原公告。'))
        return;
      await repo.publish(all,
          replaced: originals.map((n) => n['id'] as String).toList());
      success = '撤回公告已發布，需手機收到才能更新';
      records = await repo.history();
      error = null;
    } catch (e) {
      error = failure(e);
    } finally {
      key?.clear();
      key = null;
      if (mounted) setState(() => busy = false);
    }
  }

  String get environment => ApiConfig.noticeWritesDisabled
      ? '唯讀環境：通知發布、更正與撤回停用。'
      : '本機合成展示・僅使用測試金鑰；發布不代表手機已送達。';
  Widget card(Widget child) => Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0))),
      child: child);
  Widget audience(bool value, IconData icon, String label) => Expanded(
      child: InkWell(
          onTap: busy || pending.isNotEmpty
              ? null
              : () => setState(() => targeted = value),
          borderRadius: BorderRadius.circular(12),
          child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: targeted == value
                      ? const Color(0xFF2563EB)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0))),
              child: Column(children: [
                Icon(icon,
                    color: targeted == value
                        ? Colors.white
                        : const Color(0xFF64748B)),
                const SizedBox(height: 6),
                Text(label,
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: targeted == value
                            ? Colors.white
                            : const Color(0xFF475569)))
              ]))));

  void closeCompose() {
    if (busy) return;
    key?.clear();
    key = null;
    if (widget.composeOnly) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      composeOpen = false;
      if (pending.isEmpty) {
        original = null;
        replaces = null;
      }
    });
  }

  Widget feedback() =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (error != null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(error!, style: const TextStyle(color: Colors.red))),
        if (success != null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child:
                  Text(success!, style: const TextStyle(color: Colors.green))),
        if (busy) const LinearProgressIndicator(),
      ]);
  Widget composeForm() =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Text('填寫通知內容',
                    style: TextStyle(
                        color: Color(0xFF0F172A),
                        fontSize: 16,
                        fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(
                    '收件者：${targeted ? (widget.initialNames.isNotEmpty ? widget.initialNames.values.join('、') : '已選 ${values(uids).length} 人${values(handles).isNotEmpty ? '／來源裝置' : ''}') : '全體廣播'}',
                    style: const TextStyle(
                        color: Color(0xFF64748B), fontSize: 12.5)),
              ])),
          IconButton(
              tooltip: '關閉通知內容',
              onPressed: busy ? null : closeCompose,
              icon: const Icon(Icons.close, size: 20, color: Color(0xFF94A3B8)))
        ]),
        const Divider(height: 24, color: Color(0xFFE5E7EB)),
        if (ApiConfig.noticeWritesDisabled)
          Text(environment, style: const TextStyle(color: Color(0xFF92400E))),
        const Text('標題',
            style: TextStyle(
                color: Color(0xFF475569), fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        TextField(
            controller: title,
            maxLength: 40,
            enabled: !busy && pending.isEmpty,
            onChanged: (_) => setState(() {}),
            decoration: field('例如：物資領取通知')),
        const Text('內容',
            style: TextStyle(
                color: Color(0xFF475569), fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        TextField(
            controller: content,
            maxLines: 4,
            enabled: !busy && pending.isEmpty,
            onChanged: (_) => setState(() {}),
            decoration: field('例如：請至社區管理中心領取。').copyWith(
                labelText: '通知內容',
                counterText:
                    '${utf8.encode(noticeText).length}/300 UTF-8 bytes')),
        Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('通知等級'),
              DropdownButton<int>(
                  value: level,
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('一般')),
                    DropdownMenuItem(value: 2, child: Text('重要')),
                    DropdownMenuItem(value: 3, child: Text('緊急'))
                  ],
                  onChanged: busy || pending.isNotEmpty
                      ? null
                      : (v) => setState(() => level = v!)),
              const Text('有效期限'),
              DropdownButton<int>(
                  value: hours,
                  items: [
                    for (final h in [1, 2, 6, 12, 24])
                      DropdownMenuItem(value: h, child: Text('$h 小時'))
                  ],
                  onChanged: busy || pending.isNotEmpty
                      ? null
                      : (v) => setState(() => hours = v!)),
            ]),
        if (replaces != null) const Text('正在更正既有通知，沿用原收件對象。'),
        ExpansionTile(
            title: const Text('安全簽章設定'),
            subtitle: Text(key == null ? '尚未載入簽章金鑰，無法發布' : '簽章公鑰驗證通過'),
            children: [
              const Text('私鑰只留在本分頁記憶體，不會傳送至後端；操作結束或離開後清除。'),
              OutlinedButton(
                  onPressed:
                      ApiConfig.noticeWritesDisabled || busy ? null : selectKey,
                  child:
                      Text(key == null ? '選取私鑰（僅本頁記憶體）' : 'keyId 01 公鑰驗證通過')),
            ]),
        feedback(),
        const SizedBox(height: 8),
        SizedBox(
            height: 46,
            child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white),
                onPressed: ApiConfig.noticeWritesDisabled ||
                        busy ||
                        key == null ||
                        pending.isNotEmpty ||
                        !recipientReady ||
                        content.text.trim().isEmpty ||
                        utf8.encode(noticeText).length > 300
                    ? null
                    : prepare,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: const Text('發送通知'))),
        if (pending.isNotEmpty)
          OutlinedButton(
              onPressed: busy ? null : retry, child: const Text('重試相同批次')),
      ]);
  InputDecoration field(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFE5E7EB))));
  Widget composeOverlay() => Positioned.fill(
          child: BlockSemantics(
        child: GestureDetector(
            onTap: closeCompose,
            child: Container(
              color: Colors.black.withValues(alpha: .35),
              child: Center(
                  child: GestureDetector(
                      onTap: () {},
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                            maxWidth: 480,
                            maxHeight: (MediaQuery.sizeOf(context).height - 100)
                                .clamp(280, 700)),
                        child: Container(
                            margin: const EdgeInsets.all(12),
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: .20),
                                      blurRadius: 30,
                                      offset: const Offset(0, 12))
                                ]),
                            child: SingleChildScrollView(child: composeForm())),
                      ))),
            )),
      ));
  Widget composeTab() => Stack(children: [
        Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (ApiConfig.noticeWritesDisabled ||
                      !PresentationMode.enabled)
                    Text(environment,
                        style: const TextStyle(
                            color: Color(0xFF92400E), fontSize: 12)),
                  feedback(),
                  const SizedBox(height: 16),
                  const Row(children: [
                    CircleAvatar(
                        radius: 12,
                        backgroundColor: Color(0xFF2563EB),
                        child: Text('1',
                            style:
                                TextStyle(color: Colors.white, fontSize: 13))),
                    SizedBox(width: 10),
                    Text('選擇發送對象',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800))
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    audience(true, Icons.person_outline, '單一使用者'),
                    const SizedBox(width: 12),
                    audience(false, Icons.campaign_outlined, '全體廣播')
                  ]),
                  const SizedBox(height: 16),
                  Expanded(
                      child: targeted
                          ? NoticeRecipients(
                              selected: values(uids).toSet(),
                              enabled: !busy && pending.isEmpty,
                              expand: true,
                              onChanged: (v) =>
                                  setState(() => uids.text = v.join(',')))
                          : const Center(
                              child: Text('全體廣播將傳送至可接收的裝置。發布不代表已送達。'))),
                  const SizedBox(height: 16),
                  SizedBox(
                      height: 46,
                      child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
                              foregroundColor: Colors.white),
                          onPressed: busy || !recipientReady
                              ? null
                              : () => setState(() => composeOpen = true),
                          icon: const Icon(Icons.edit_note_rounded, size: 20),
                          label: Text(recipientReady
                              ? '填寫通知內容${targeted ? (values(uids).isEmpty && values(handles).isNotEmpty ? '（已選來源裝置）' : '（已選 ${values(uids).length} 人）') : ''}'
                              : '請先選擇收件者（可複選，最多100人）'))),
                ])),
        if (composeOpen) composeOverlay()
      ]);
  Future<void> historyDetail(Map<String, dynamic> r) async {
    await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('通知詳情'),
                content: SizedBox(
                    width: 560,
                    child: SingleChildScrollView(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(r['content'] == ''
                              ? '此通知為撤回通知'
                              : PresentationMode.display(r['content'])),
                          const SizedBox(height: 12),
                          Text(
                              '發送對象：${r['kind'] == 'targeted' ? '個別通知' : '全體廣播'}'),
                          Text('狀態：${status(r)}'),
                          Text('發布：${taiwanTime(r['issuedAt'])}'),
                          Text('有效至：${taiwanTime(r['expiresAt'])}'),
                          if (r['kind'] == 'targeted')
                            TextButton(
                                onPressed: () => receipt(r),
                                child: const Text('送達／已讀回條')),
                          const Text('發布、送達與已讀分別記錄；尚無回條不代表未收到。'),
                          ExpansionTile(title: const Text('通知識別資訊'), children: [
                            SelectableText(
                                '通知編號：${r['id']}\n批次：${r['batchId']}\n取代：${r['replaces'] ?? '無'}')
                          ]),
                        ]))),
                actions: [
                  if (r['content'] != '' && !replaced(r)) ...[
                    TextButton(
                        onPressed: ApiConfig.noticeWritesDisabled ||
                                busy ||
                                pending.isNotEmpty
                            ? null
                            : () {
                                Navigator.pop(c);
                                correct(r);
                              },
                        child: const Text('更正')),
                    TextButton(
                        onPressed: ApiConfig.noticeWritesDisabled ||
                                busy ||
                                pending.isNotEmpty
                            ? null
                            : () async {
                                await revoke(r);
                                if (c.mounted) Navigator.pop(c);
                              },
                        child: const Text('撤回')),
                    TextButton(
                        onPressed: ApiConfig.noticeWritesDisabled ||
                                busy ||
                                pending.isNotEmpty
                            ? null
                            : () async {
                                await revoke(r, batch: true);
                                if (c.mounted) Navigator.pop(c);
                              },
                        child: const Text('整批撤回')),
                  ],
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('關閉')),
                ]));
  }

  Widget historyTab() => Column(children: [
        Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
                spacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('紀錄來源'),
                  DropdownButton<bool>(
                      value: legacy,
                      items: const [
                        DropdownMenuItem(value: false, child: Text('簽章通知')),
                        DropdownMenuItem(value: true, child: Text('舊版通知（非簽章）'))
                      ],
                      onChanged: (v) => setState(() => legacy = v!)),
                  const Text('最新100筆；非全庫總數',
                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                ])),
        feedback(),
        Expanded(
            child: legacy
                ? widget.legacyHistory ??
                    const Center(child: Text('此視窗未載入舊版紀錄，請至訊息通知頁查閱。'))
                : historyTable()),
      ]);
  Widget historyTable() => Padding(
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(builder: (c, size) {
        return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: size.maxWidth < 600 ? 600 : size.maxWidth,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE5E7EB))),
                child: Column(children: [
                  Container(
                      color: const Color(0xFFF8FAFC),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      child: const Row(children: [
                        Expanded(flex: 4, child: Text('標題／內容')),
                        Expanded(flex: 2, child: Text('收件人')),
                        Expanded(flex: 2, child: Text('等級')),
                        Expanded(flex: 2, child: Text('狀態')),
                        Expanded(flex: 3, child: Text('發送時間')),
                      ])),
                  const Divider(height: 1),
                  Expanded(
                      child: records.isEmpty && !busy
                          ? const Center(child: Text('目前沒有發送紀錄'))
                          : ListView.separated(
                              itemCount: records.length,
                              separatorBuilder: (_, __) => const Divider(
                                  height: 1, color: Color(0xFFF1F5F9)),
                              itemBuilder: (c, i) {
                                final r = records[i];
                                return InkWell(
                                    onTap: () => historyDetail(r),
                                    child: Container(
                                      color: i.isEven
                                          ? Colors.white
                                          : const Color(0xFFF8FAFC),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 16),
                                      child: Row(children: [
                                        Expanded(
                                            flex: 4,
                                            child: Text(
                                                r['content'] == ''
                                                    ? '撤回通知'
                                                    : PresentationMode.display(
                                                        r['content']),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontWeight:
                                                        FontWeight.w700))),
                                        Expanded(
                                            flex: 2,
                                            child: Text(r['kind'] == 'targeted'
                                                ? '個別通知'
                                                : '全體廣播')),
                                        Expanded(
                                            flex: 2,
                                            child: Text(const {
                                                  'info': '一般',
                                                  'important': '重要',
                                                  'urgent': '緊急'
                                                }[r['level']] ??
                                                '未提供')),
                                        Expanded(
                                            flex: 2, child: Text(status(r))),
                                        Expanded(
                                            flex: 3,
                                            child: Text(
                                                taiwanTime(r['issuedAt']),
                                                style: const TextStyle(
                                                    fontSize: 13))),
                                      ]),
                                    ));
                              },
                            )),
                ]),
              ),
            ));
      }));
  @override
  Widget build(BuildContext context) {
    if (widget.composeOnly)
      return SingleChildScrollView(
          padding: const EdgeInsets.all(20), child: composeForm());
    return Scaffold(
        backgroundColor: const Color(0xFFF5F7FA),
        body: Column(children: [
          PageHeader(
              title: '訊息通知',
              subtitle: 'NOTIFICATION MANAGEMENT',
              actions: [
                PageHeaderButton(
                    icon: Icons.refresh_rounded,
                    tooltip: '重新整理',
                    onPressed: busy ? null : load)
              ]),
          Container(
              color: Colors.white,
              child: TabBar(
                  controller: tabs,
                  labelColor: const Color(0xFF2563EB),
                  indicatorColor: const Color(0xFF2563EB),
                  tabs: const [
                    Tab(
                        height: 48,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.campaign_outlined),
                          SizedBox(width: 8),
                          Text('發送通知')
                        ])),
                    Tab(
                        height: 48,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.history_rounded),
                          SizedBox(width: 8),
                          Text('發送紀錄')
                        ]))
                  ])),
          Expanded(
              child: TabBarView(
                  controller: tabs, children: [composeTab(), historyTab()])),
        ]));
  }
}

Future<void> showRecipientNoticeComposer(BuildContext context,
    {required String uid,
    required String name,
    required String content}) async {
  await showDialog<void>(
      context: context,
      builder: (c) => Dialog(
            backgroundColor: Colors.white,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: 480,
                  maxHeight:
                      (MediaQuery.sizeOf(c).height - 100).clamp(280, 700)),
              child: SizedBox(
                  width: 480,
                  child: AdminNoticePanel(
                    composeOnly: true,
                    initialUids: [uid],
                    initialNames: {uid: name},
                    initialTitle: '捐贈收貨通知',
                    initialContent: content,
                  )),
            ),
          ));
}
