import 'admin_notice_panel.dart';
import '../../core/api_config.dart';
import '../../core/repositories/cloud_admin_repository.dart';
import 'mesh_supply_panel.dart';
import 'user_avatar.dart';
import 'admin_list_style.dart';
import '../../core/taiwan_time.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../services/admin_api_client.dart';

String supplyActionLabel(Object? value) => switch (value) {
      'addInventory' => '建立品項並入庫',
      'updateStock' => '補貨入庫',
      'issueInventory' => '實際出庫',
      'confirmSupplyPledgeReceipt' => '捐贈收貨入庫',
      'startSupplyRequestProcessing' => '開始處理',
      'completeSupplyRequestProcessing' => '完成處理',
      _ => '其他操作'
    };
String supplyHandlingLabel(Object? value) => switch (value) {
      'pending' => '待處理',
      'processing' => '處理中',
      'completed' => '已完成',
      'cancelled' => '已取消',
      'resident_closed' => '用戶已結案',
      _ => '未知狀態',
    };
String supplyResidentLabel(Object? value) => switch (value) {
      'pending' => '申請中',
      'fulfilled' => '用戶已結案',
      'cancelled' => '已取消',
      'pledged' => '承諾捐贈',
      'delivered' => '居民自報送達',
      _ => '未知狀態',
    };

/// Keeps material cards/table styling, with source-page paging and no local fake writes.
class CloudSupplyPanel extends StatefulWidget {
  final bool pledges;
  final VoidCallback? onInventoryChanged;
  const CloudSupplyPanel(
      {super.key, this.pledges = false, this.onInventoryChanged});
  @override
  State<CloudSupplyPanel> createState() => CloudSupplyPanelState();
}

class CloudSupplyPanelState extends State<CloudSupplyPanel> {
  List<Map<String, dynamic>> rows = [];
  String? next, error, meshNext, meshError;
  List<Map<String, dynamic>> meshRows = [];
  bool loading = false, busy = false;
  final Map<String, Map<String, dynamic>> operations = {};
  String? handlingFilter;
  String search = '', sourceFilter = 'all';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool more = false}) async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final r = more && next == null
          ? <String, dynamic>{'data': <Object>[], 'nextPageToken': null}
          : await AdminApiClient.shared.post({
              'type': widget.pledges
                  ? 'getSupplyPledges'
                  : 'getSupplyRequestDetails',
              if (more && next != null) 'pageToken': next,
            });
      try {
        if (!more || meshNext != null) {
          final m = await AdminApiClient.shared.post({
            'type': 'getMeshSupplyPackets',
            'limit': 25,
            if (more && meshNext != null) 'pageToken': meshNext
          });
          final incoming = (m['data'] as List)
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          if (incoming
              .any((r) => r['packetId'] is! String || r['dedupKey'] is! String))
            throw const FormatException('離線物資回應格式不正確');
          meshRows = more ? [...meshRows, ...incoming] : incoming;
          meshNext = m['nextPageToken'];
          meshError = null;
        }
      } catch (e) {
        meshError = '$e';
      }
      if (!mounted) return;
      setState(() {
        final page = (r['data'] as List)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        rows = {
          for (final row in (more ? [...rows, ...page] : page))
            row[widget.pledges ? 'pledgeId' : 'requestId']: row
        }.values.toList();
        next = r['nextPageToken'] as String?;
        error = null;
      });
    } catch (e) {
      if (mounted)
        setState(() {
          error = e.toString();
          if (e is AdminApiError && [401, 403].contains(e.status)) rows = [];
        });
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> detail(Map<String, dynamic> row) async {
    try {
      final id = row[widget.pledges ? 'pledgeId' : 'requestId'] as String;
      final r = await AdminApiClient.shared.post({
        'type': widget.pledges ? 'getSupplyPledgeById' : 'getSupplyRequestById',
        widget.pledges ? 'pledgeId' : 'requestId': id
      });
      final data = Map<String, dynamic>.from(r['data']);
      final history = widget.pledges
          ? null
          : await AdminApiClient.shared
              .post({'type': 'getSupplyRequestActions', 'requestId': id});
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: const Text('物資登記詳情'),
                  content: SizedBox(
                      width: 560,
                      child: SingleChildScrollView(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            SelectableText(
                                '編號：$id\n用戶：${data['userName'] ?? '未提供'}\n物資：${data['itemName'] ?? '未提供'}\n數量：${data['qty'] ?? data['quantity'] ?? '未提供'} ${data['unit'] ?? ''}\n原始登記：${supplyResidentLabel(data['status'])}'),
                            for (final group
                                in row['_meshGroups'] as List? ?? [])
                              TextButton(
                                  onPressed: () => showMeshSupplyDetail(
                                      ctx,
                                      (group as List)
                                          .cast<Map<String, dynamic>>()),
                                  child: const Text('查看離線中繼來源／exchangeId')),
                            if (widget.pledges) ...[
                              const Text('民眾登記不等於管理中心實收；請依現場清點數量確認。'),
                              Text('中心收貨：${const {
                                    'received': '已收貨',
                                    'awaiting_receipt': '待收貨',
                                    'cancelled': '已取消'
                                  }[effective(data)] ?? '待核對'}\n承諾數量：${data['qty'] ?? '未提供'}\n實收數量：${data['receipt']?['receivedQty'] ?? '尚未驗收'}\n收貨時間：${taiwanTime(data['receipt']?['receivedAt'])}\n操作管理員：${data['receipt']?['receivedByAdminUid'] ?? '尚未'}'),
                            ] else ...[
                              Text(
                                  '管理狀態：${supplyHandlingLabel(data['handling']?['status'])}；版本：${data['handling']?['version']}'),
                              Text(
                                  '累計出庫：${data['issuance']?['issuedQty'] ?? '未知'}；剩餘需求：${data['issuance']?['remainingQty'] ?? '未知'}'),
                              const Text('開始／完成只更新處理紀錄；確認實際發放才扣庫存。'),
                              Text(
                                  '開始：${taiwanTime(data['handling']?['startedAt'])}\n完成：${taiwanTime(data['handling']?['completedAt'])}'),
                              for (final item
                                  in history?['data'] as List? ?? [])
                                SelectableText(
                                    '${taiwanTime(item['createdAt'])} ${supplyActionLabel(item['type'] ?? item['action'])} 管理員：${item['actorFirebaseUid'] ?? '未提供'}'),
                              if (history?['nextPageToken'] != null)
                                TextButton(
                                    onPressed: () => moreHistory(ctx, id,
                                        history!['nextPageToken'] as String),
                                    child: const Text('更多操作歷史')),
                            ],
                          ]))),
                  actions: [
                    if (widget.pledges &&
                        data['receipt']?['status'] == 'received')
                      TextButton(
                          onPressed: ApiConfig.noticeWritesDisabled
                              ? null
                              : () {
                                  Navigator.pop(ctx);
                                  notifyDonor(data);
                                },
                          child: const Text('發送通知')),
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('關閉'))
                  ]));
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> moreHistory(BuildContext ctx, String id, String token) async {
    try {
      final h = await AdminApiClient.shared.post({
        'type': 'getSupplyRequestActions',
        'requestId': id,
        'pageToken': token
      });
      if (!mounted || !ctx.mounted) return;
      await showDialog<void>(
          context: ctx,
          builder: (c) => AlertDialog(
                  title: const Text('操作歷史續頁'),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final row in h['data'] as List)
                      SelectableText(
                          '${taiwanTime(row['createdAt'])} ${supplyActionLabel(row['type'])} ${row['actorFirebaseUid'] ?? ''}'),
                    if (h['nextPageToken'] != null)
                      TextButton(
                          onPressed: () =>
                              moreHistory(c, id, h['nextPageToken'] as String),
                          child: const Text('下一頁')),
                  ])),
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

  Future<void> transition(Map<String, dynamic> row, bool complete) async {
    if (busy) return;
    final id = row['requestId'] as String;
    if (complete) {
      final fresh = await AdminApiClient.shared
          .post({'type': 'getSupplyRequestById', 'requestId': id});
      final current = Map<String, dynamic>.from(fresh['data']);
      if (!mounted) return;
      final remaining = current['issuance']?['remainingQty'];
      if (remaining == null || remaining > 0) {
        throw const AdminApiError(409, 'SUPPLY_REQUEST_NOT_FULLY_ISSUED');
      }
    }
    final key = '$id/$complete';
    final body = operations.putIfAbsent(
        key,
        () => {
              'type': complete
                  ? 'completeSupplyRequestProcessing'
                  : 'startSupplyRequestProcessing',
              'requestId': id,
              'expectedVersion': row['handling']['version'],
              'clientRequestId': const Uuid().v4()
            });
    setState(() => busy = true);
    try {
      await AdminApiClient.shared.post(body);
      operations.remove(key);
      await AdminApiClient.shared
          .post({'type': 'getSupplyRequestById', 'requestId': id});
      await load();
    } catch (e) {
      if (e is AdminApiError && e.status == 409) {
        operations.remove(key);
        await load();
      }
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> notifyDonor(Map<String, dynamic> data) async {
    if (ApiConfig.noticeWritesDisabled) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('唯讀環境禁止發布通知；收貨紀錄不受影響。')));
      return;
    }
    final uid = data['userId'];
    final receipt = data['receipt'];
    if (uid is! String ||
        uid.isEmpty ||
        receipt is! Map ||
        receipt['status'] != 'received' ||
        receipt['receivedQty'] is! int) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('無法確認捐贈者身分或實收紀錄，不可發送通知。')));
      return;
    }
    try {
      final user = await CloudAdminRepository().user(uid);
      if (user.uid != uid) throw const FormatException('DONOR_ID_MISMATCH');
      if (!mounted) return;
      await showRecipientNoticeComposer(context,
          uid: uid,
          name: user.data['name'] as String? ?? '捐贈者',
          content:
              '您好，管理中心已收到您捐贈的${data['itemName'] ?? '物資'}共 ${receipt['receivedQty']} ${data['unit'] ?? ''}，感謝您的愛心與協助！');
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('無法讀取捐贈者資料，請重新登入或重新查詢；收貨及庫存不受影響。')));
    }
  }

  Future<void> offerReceiptNotice(Map<String, dynamic> data) async {
    final send = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('收貨完成'),
                content: Text(
                    '已收到 ${data['itemName'] ?? '物資'} ${data['receipt']['receivedQty']} ${data['unit'] ?? ''}，並完成入庫。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('完成')),
                  FilledButton(
                      onPressed: ApiConfig.noticeWritesDisabled
                          ? null
                          : () => Navigator.pop(c, true),
                      child: const Text('發送通知'))
                ]));
    if (send == true && mounted) await notifyDonor(data);
  }

  Future<void> receive(Map<String, dynamic> row) async {
    if (busy) return;
    final id = row['pledgeId'] as String, key = 'receipt/${row['pledgeId']}';
    final pending = operations[key];
    final controller = TextEditingController(
        text: pending == null ? '' : '${pending['receivedQty']}');
    var physicallyReceived = false;
    final route = DialogRoute<int>(
        context: context,
        builder: (c) => StatefulBuilder(
            builder: (c, setDialogState) => AlertDialog(
                    title: const Text('確認收貨'),
                    content: SingleChildScrollView(
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(
                              '物資：${row['itemName'] ?? '未提供'}\n承諾：${row['qty'] ?? '未知'} ${row['unit'] ?? ''}'),
                          const Text(
                              '僅在物資確實抵達中心後確認。此筆一次驗收，實收與承諾可不同；不得同時手動補貨重複計帳。'),
                          if (pending != null)
                            const Text('前次結果未確認；本次沿用原數量與識別碼重試。'),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            value: physicallyReceived,
                            title: const Text('我已確認物資實際送達管理中心'),
                            onChanged: (value) => setDialogState(
                                () => physicallyReceived = value == true),
                          ),
                          TextField(
                              controller: controller,
                              readOnly: pending != null,
                              keyboardType: TextInputType.number,
                              decoration:
                                  const InputDecoration(labelText: '實際收到數量')),
                        ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(c),
                          child: const Text('取消')),
                      ValueListenableBuilder<TextEditingValue>(
                          valueListenable: controller,
                          builder: (_, value, __) {
                            final q = int.tryParse(value.text.trim());
                            return FilledButton(
                                onPressed: physicallyReceived &&
                                        q != null &&
                                        q > 0 &&
                                        q <= 9007199254740991
                                    ? () => Navigator.pop(c, q)
                                    : null,
                                child: const Text('確認收貨並入庫'));
                          })
                    ])));
    final confirmed = await Navigator.of(context).push(route);
    await route.completed;
    controller.dispose();
    if (confirmed == null || !mounted) return;
    final command = operations.putIfAbsent(
        key,
        () => {
              'type': 'confirmSupplyPledgeReceipt',
              'pledgeId': id,
              'receivedQty': confirmed,
              'expectedVersion': row['receipt']['version'],
              'clientRequestId': const Uuid().v4()
            });
    Map<String, dynamic>? completedReceipt;
    setState(() => busy = true);
    try {
      final committed = await AdminApiClient.shared.post(command);
      final result = committed['data'];
      completedReceipt = {
        ...row,
        'receipt': {
          'status': 'received',
          'receivedQty':
              result is Map ? result['receivedQty'] ?? confirmed : confirmed
        }
      };
      operations.remove(key);
      widget.onInventoryChanged?.call();
      await AdminApiClient.shared
          .post({'type': 'getSupplyPledgeById', 'pledgeId': id});
      await load();
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已確認實收並入庫；居民原登記未改動')));
    } catch (e) {
      if (e is AdminApiError && [400, 409].contains(e.status)) {
        operations.remove(key);
        await load();
      }
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (completedReceipt != null && mounted)
      await offerReceiptNotice(completedReceipt);
  }

  Future<void> safely(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> issue(Map<String, dynamic> row) async {
    if (busy) return;
    final id = row['requestId'] as String, key = 'issue/${row['requestId']}';
    final pending = operations[key];
    final fresh = await AdminApiClient.shared
        .post({'type': 'getSupplyRequestById', 'requestId': id});
    final data = Map<String, dynamic>.from(fresh['data']);
    if (!mounted) return;
    final remaining = data['issuance']?['remainingQty'] as int?;
    final ctrl =
        TextEditingController(text: pending == null ? '' : '${pending['qty']}');
    final route = DialogRoute<int>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('確認物資實際出庫'),
                content: SingleChildScrollView(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(
                          '${data['itemName']}；申請 ${data['quantity']} ${data['unit']}\n累計出庫 ${data['issuance']?['issuedQty']}；剩餘 $remaining'),
                      const Text('只在物資確實發放時確認；開始／完成處理不會自動出庫。'),
                      if (pending != null)
                        const Text('前次結果未確認，沿用原數量重試，避免重複出庫。'),
                      TextField(
                          controller: ctrl,
                          readOnly: pending != null,
                          keyboardType: TextInputType.number,
                          decoration:
                              const InputDecoration(labelText: '本次實際出庫數量'))
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消')),
                  ValueListenableBuilder(
                      valueListenable: ctrl,
                      builder: (_, v, __) {
                        final n = int.tryParse(v.text);
                        return FilledButton(
                            onPressed: n != null &&
                                    n > 0 &&
                                    (pending != null ||
                                        remaining != null && n <= remaining)
                                ? () => Navigator.pop(c, n)
                                : null,
                            child: const Text('確認出庫'));
                      })
                ]));
    final qty = await Navigator.of(context).push(route);
    await route.completed;
    ctrl.dispose();
    if (qty == null || !mounted) return;
    final command = operations.putIfAbsent(
        key,
        () => {
              'type': 'issueInventory',
              'requestId': id,
              'itemId': data['itemId'],
              'unit': data['unit'],
              'qty': qty,
              'expectedIssueVersion': data['issuance']['version'],
              'clientRequestId': const Uuid().v4()
            });
    setState(() => busy = true);
    try {
      await AdminApiClient.shared.post(command);
      operations.remove(key);
      widget.onInventoryChanged?.call();
      await load();
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已實際出庫並更新庫存；申請處理狀態未自動結案')));
    } catch (e) {
      if (e is AdminApiError && [400, 409].contains(e.status)) {
        operations.remove(key);
        await load();
      }
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String effective(Map r) {
    if (widget.pledges) {
      if (r['receipt']?['status'] == 'received' ||
          r['effectiveStatus'] == 'received') return 'received';
      if (r['status'] == 'cancelled') return 'cancelled';
      return {'pledged', 'delivered'}.contains(r['status'])
          ? 'awaiting_receipt'
          : 'unknown';
    }
    if (r['effectiveStatus'] is String) return r['effectiveStatus'];
    if (r['status'] == 'cancelled') return 'cancelled';
    if (r['status'] == 'fulfilled') return 'resident_closed';
    return r['handling']?['status'] ?? 'unknown';
  }

  @override
  Widget build(BuildContext context) {
    final grouped = meshSupplyGroups(meshRows)
        .where((g) => widget.pledges
            ? g.last['action'] == 'offer'
            : g.last['action'] != 'offer')
        .toList();
    final linkedIds = {
      for (final g in grouped)
        if (!meshSupplyConflict(g) &&
            g.last['onlineMatch'] == 'matched' &&
            g.last['onlineRecord'] is Map)
          g.last['onlineRecord']['id']
    };
    final combined = [
      for (final r in rows)
        {
          ...r,
          '_meshGroups': [
            for (final g in grouped)
              if (!meshSupplyConflict(g) &&
                  g.last['onlineMatch'] == 'matched' &&
                  g.last['onlineRecord']?['id'] ==
                      r[widget.pledges ? 'pledgeId' : 'requestId'])
                g
          ],
          '_source':
              linkedIds.contains(r[widget.pledges ? 'pledgeId' : 'requestId'])
                  ? '一般網路・離線中繼'
                  : '一般網路'
        },
      for (final g in grouped)
        if (meshSupplyConflict(g) ||
            g.last['onlineMatch'] != 'matched' ||
            !rows.any((r) =>
                r[widget.pledges ? 'pledgeId' : 'requestId'] ==
                g.last['onlineRecord']?['id']))
          {
            '_meshGroup': g,
            '_source': '離線中繼',
            'itemName': g.last['itemName'],
            'userName': g.last['originPeerId'],
            'status': 'unknown'
          }
    ];
    final visible = combined
        .where((r) =>
            sourceFilter == 'all' ||
            (r['_source'] as String).contains(sourceFilter))
        .where((r) =>
            search.isEmpty ||
            '${r['userName']} ${r['itemName']}'.contains(search))
        .where((r) => handlingFilter == null || effective(r) == handlingFilter)
        .toList();
    return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AdminCountStrip(
              counts: {
                'all': combined.length,
                for (final key in [
                  'pending',
                  'processing',
                  'completed',
                  'cancelled',
                  'awaiting_receipt',
                  'received',
                  'unknown',
                  'resident_closed'
                ])
                  key: rows.where((r) => effective(r) == key).length
              },
              labels: widget.pledges
                  ? {
                      'all': '全部',
                      'awaiting_receipt': '待收貨',
                      'received': '已收貨',
                      'cancelled': '已取消'
                    }
                  : {
                      'all': '全部',
                      'pending': '待處理',
                      'processing': '處理中',
                      'completed': '已完成',
                      'cancelled': '已取消'
                    },
              selected: handlingFilter,
              onSelected: (v) => setState(() => handlingFilter = v)),
          const SizedBox(height: 8),
          Text(
              '統計範圍：已載入 ${combined.length} 筆${next != null || meshNext != null ? '，尚有資料未載入' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.blueGrey)),
          const SizedBox(height: 12),
          DropdownButton<String>(
              value: sourceFilter,
              items: const [
                DropdownMenuItem(value: 'all', child: Text('所有來源')),
                DropdownMenuItem(value: '一般網路', child: Text('一般網路')),
                DropdownMenuItem(value: '離線中繼', child: Text('離線中繼'))
              ],
              onChanged: (v) => setState(() => sourceFilter = v!)),
          TextField(
              decoration: const InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white,
                  prefixIcon: Icon(Icons.search),
                  hintText: '搜尋姓名或物資',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(8)))),
              onChanged: (v) => setState(() => search = v.trim())),
          const SizedBox(height: 14),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.red)),
          if (meshError != null)
            Text('離線登記讀取失敗：$meshError',
                style: const TextStyle(color: Colors.red)),
          if (loading) const LinearProgressIndicator(),
          Flexible(
              child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE5E7EB))),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                        color: const Color(0xFFF8FAFC),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12),
                        child: Row(children: [
                          Expanded(
                              child: Text(widget.pledges ? '捐贈登記' : '物資申請',
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800))),
                          Text(
                              '${visible.length} 筆${next != null ? '（尚有下一頁）' : ''}',
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600))
                        ])),
                    const Divider(height: 1),
                    Flexible(
                        child: visible.isEmpty && !loading
                            ? Center(
                                child: Text(error == null
                                    ? (search.isEmpty
                                        ? '目前沒有資料'
                                        : '沒有符合搜尋條件的資料')
                                    : '讀取失敗，請重新整理'))
                            : ListView.separated(
                                shrinkWrap: true,
                                itemCount: visible.length,
                                separatorBuilder: (_, __) => const Divider(
                                    height: 1, color: Color(0xFFE5E7EB)),
                                itemBuilder: (_, i) =>
                                    _supplyRow(visible[i], i))),
                    if (next != null || meshNext != null)
                      Padding(
                          padding: const EdgeInsets.all(8),
                          child: TextButton(
                              onPressed:
                                  loading ? null : () => load(more: true),
                              child: const Text('載入下一頁'))),
                  ]))),
        ]));
  }

  Widget _supplyRow(Map<String, dynamic> r, int index) {
    if (r['_meshGroup'] is List) {
      final group = (r['_meshGroup'] as List).cast<Map<String, dynamic>>(),
          packet = (r['_meshGroup'] as List).last as Map;
      return Container(
          color: index.isOdd ? const Color(0xFFF8FAFC) : Colors.white,
          padding: const EdgeInsets.all(20),
          child: Row(children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    Text('裝置 ${packet['originPeerId'] ?? '未知'}',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    const AdminStatusTag('離線中繼'),
                    const AdminStatusTag('待核對')
                  ]),
                  Text(
                      '物資：${packet['itemName'] ?? '未提供'}　登記數量：${packet['quantity'] ?? '未提供'} ${packet['unit'] ?? ''}'),
                  Text(meshSupplyConflict(group)
                      ? '同 exchangeId 內容不一致，未合併數量'
                      : '尚未核定為可交易申請／捐贈；不變更庫存'),
                ])),
            AdminListAction('詳情',
                onPressed: () => showMeshSupplyDetail(context, group))
          ]));
    }
    final status = r['handling']?['status'];
    final received = r['receipt']?['status'] == 'received';
    final unit = r['unit'] ?? '';
    final actions = Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          AdminStatusTag(
              widget.pledges
                  ? const {
                        'received': '已收貨',
                        'awaiting_receipt': '待收貨',
                        'cancelled': '已取消'
                      }[effective(r)] ??
                      '狀態待確認'
                  : supplyHandlingLabel(effective(r)),
              status: effective(r)),
          AdminListAction('詳情', onPressed: () => detail(r)),
          if (widget.pledges &&
              {'pledged', 'delivered'}.contains(r['status']) &&
              r['receipt']?['status'] == 'pending')
            AdminListAction('確認收貨',
                onPressed: busy ? null : () => receive(r),
                filled: true,
                color: const Color(0xFF16A34A)),
          if (!widget.pledges &&
              r['status'] == 'pending' &&
              status == 'processing' &&
              ((r['issuance']?['remainingQty'] as int? ?? 0) > 0 ||
                  operations.containsKey('issue/${r['requestId']}')))
            AdminListAction('確認出庫',
                onPressed: busy ? null : () => safely(() => issue(r))),
          if (!widget.pledges &&
              r['status'] == 'pending' &&
              status != 'completed')
            AdminListAction(status == 'processing' ? '完成處理' : '開始處理',
                filled: status == 'processing',
                color: status == 'processing'
                    ? const Color(0xFF16A34A)
                    : const Color(0xFF2563EB),
                onPressed: busy ||
                        (status == 'processing' &&
                            r['issuance']?['remainingQty'] != 0)
                    ? null
                    : () =>
                        safely(() => transition(r, status == 'processing'))),
        ]);
    final info =
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AdminStatusTag(r['_source'] as String? ?? '一般網路'),
            Text('${widget.pledges ? '捐贈者' : '申請人'}：${r['userName'] ?? '未提供'}',
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A))),
          ]),
      const SizedBox(height: 8),
      Wrap(spacing: 20, runSpacing: 6, children: [
        if (!widget.pledges &&
            status == 'completed' &&
            (r['issuance']?['remainingQty'] as num? ?? 0) > 0)
          const Text('歷史已結案，仍有未發放數量', style: TextStyle(color: Colors.orange)),
        if (widget.pledges && received && r['status'] == 'cancelled')
          const Text('原登記已取消，已入庫紀錄需人工核對',
              style: TextStyle(color: Colors.orange)),
        Text('物資：${r['itemName'] ?? '未提供'}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(
            '${widget.pledges ? '承諾數量' : '申請數量'}：${r['qty'] ?? r['quantity'] ?? '未知'} $unit'),
        if (widget.pledges)
          Text('實收數量：${r['receipt']?['receivedQty'] ?? 0} $unit')
        else ...[
          Text('累計出庫：${r['issuance']?['issuedQty'] ?? '未知'} $unit'),
          Text('剩餘需求：${r['issuance']?['remainingQty'] ?? '未知'} $unit'),
        ],
      ]),
    ]);
    return Container(
        color: index.isEven ? Colors.white : const Color(0xFFF8FAFC),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: LayoutBuilder(
            builder: (_, box) => box.maxWidth < 900
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [info, const SizedBox(height: 12), actions])
                : Row(children: [
                    UserAvatar(name: '${r['userName'] ?? ''}', index: index),
                    const SizedBox(width: 12),
                    Expanded(child: info),
                    const SizedBox(width: 16),
                    ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 340),
                        child: actions)
                  ])));
  }
}
