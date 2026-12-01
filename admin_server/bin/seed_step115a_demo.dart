import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import '../tool/seed_mesh_demo.dart' as mesh;

Future<void> main() async {
  if (Platform.environment['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099' ||
      Platform.environment['LOCAL_MESH_DEMO_SEED'] != 'puli-demo' ||
      Platform.environment['LOCAL_MESH_DEMO_VARIANT'] != 'step115a')
    throw StateError('LOCAL_STEP115A_SCOPE_REQUIRED');
  final receiptNoticeDemo =
      Platform.environment['LOCAL_RECEIPT_NOTICE_DEMO'] == 'true';
  if (!receiptNoticeDemo) await mesh.main();
  const root = 'projects/demo-hucares-sos/databases/puli-demo/documents';
  final client = http.Client(), now = DateTime.now().toUtc();
  final docs = <String, Map<String, Object?>>{
    'supply_items/puli-step115a-water': {
      'name': '展示飲水（合成）',
      'unit': '瓶',
      'category': '食品飲水',
      'inventoryQty': 20,
      'totalRequestedQty': 4,
      'totalPledgedQty': 8,
    },
    'supply_requests/115a0000-0000-4000-8000-000000000001': {
      'userId': 'puli-step115a-lin',
      'userName': '林予安（合成）',
      'itemId': 'puli-step115a-water',
      'itemName': '展示飲水（合成）',
      'unit': '瓶',
      'quantity': 4,
      'status': 'pending',
      'createdAt': now,
      'updatedAt': now,
    },
    for (final n in [1, 2])
      'supply_pledges/115a0000-0000-4000-8000-00000000000${n + 1}': {
        'userId': 'puli-step115a-chen',
        'userName': '陳映蓉（合成）',
        'itemId': 'puli-step115a-water',
        'itemName': '展示飲水（合成）',
        'unit': '瓶',
        'qty': n == 1 ? 5 : 3,
        'status': n == 1 ? 'pledged' : 'delivered',
        'pledgedAt': now,
        'updatedAt': now,
      },
    if (receiptNoticeDemo)
      'supply_items/puli-step115ap-water': {
        'name': '瓶裝水（合成）',
        'unit': '瓶',
        'category': '食品飲水',
        'inventoryQty': 0,
        'totalRequestedQty': 0,
        'totalPledgedQty': 5,
      },
    if (receiptNoticeDemo)
      'supply_pledges/115a0000-0000-4000-8000-000000000004': {
        'userId': 'puli-step115a-chen',
        'userName': '陳映蓉（合成）',
        'itemId': 'puli-step115ap-water',
        'itemName': '瓶裝水（合成）',
        'unit': '瓶',
        'qty': 5,
        'status': 'pledged',
        'pledgedAt': now,
        'updatedAt': now,
      },
  };
  for (final role in ['online', 'health']) {
    final uid = 'puli-step115a-$role';
    docs['users/$uid'] = {
      'name': role == 'online' ? '許芷晴（合成）' : '楊庭妤（合成）',
      'area': '南投縣埔里鎮',
      'phone': '09XX-115-A01（示意）',
      'bloodType': 'A',
      'medicalInfo': '無特殊病史（合成）',
      'emergencyContactName': '合成緊急聯絡人',
      'emergencyContactPhone': '09XX-115-A02（示意）',
      'emergencyContactRelation': '家人',
      'registeredAt': now,
    };
    docs['health_reports/$uid'] = {
      'id': '$uid-report',
      'reporterId': uid,
      'name': (docs['users/$uid']!)['name'],
      'status': role == 'online' ? '重傷' : '輕傷',
      'sos': role == 'online',
      'lat': role == 'online' ? null : 23.965,
      'lng': role == 'online' ? null : 120.963,
      'reportTime': now,
      'description': '本機合成案例，保留健康與管理進度獨立',
      'taskStatus': 'waiting',
    };
  }
  docs['health_report_sensitive/puli-step115a-online'] = {
    'reporterId': 'puli-step115a-online',
    'phone': '09XX-115-A03（示意）',
    'bloodType': 'B',
    'medicalInfo': '健康回報記錄過敏（合成）',
    'emergencyContactName': '合成緊急聯絡人',
    'emergencyContactPhone': '09XX-115-A02（示意）',
  };
  docs['sos_events/puli-step115a-online-report'] = {
    'schemaVersion': 1,
    'sosEventId': 'puli-step115a-online-report',
    'reporterUid': 'puli-step115a-online',
    'name': '許芷晴（合成）',
    'createdAt': now,
    'resident': {
      'state': 'active',
      'reportedAt': now,
      'healthStatus': '重傷',
      'location': null,
      'description': '本機合成案例，未提供 GPS',
    },
    'handling': {'status': 'pending', 'version': 0},
  };
  final writes = <Map<String, Object?>>[];
  try {
    for (final d in docs.entries) {
      final r = await client.get(
        Uri.parse('http://127.0.0.1:9099/v1/$root/${d.key}'),
        headers: {'Authorization': 'Bearer owner'},
      );
      if (r.statusCode == 200) continue;
      if (r.statusCode != 404) throw StateError('LOCAL_PREFLIGHT_FAILED');
      writes.add({
        'update': {
          'name': '$root/${d.key}',
          'fields': encodeFirestoreFields(d.value),
        },
        'currentDocument': {'exists': false},
      });
    }
    if (writes.isNotEmpty) {
      final r = await client.post(
        Uri.parse('http://127.0.0.1:9099/v1/$root:commit'),
        headers: {
          'Authorization': 'Bearer owner',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'writes': writes}),
      );
      if (r.statusCode != 200)
        throw StateError('LOCAL_ATOMIC_SEED_NOT_CONFIRMED');
    }
    print(
      jsonEncode({
        'project': 'demo-hucares-sos',
        'database': 'puli-demo',
        'newSupplyDocuments': writes.length,
        'existingPreserved': true,
        'residentStatusesNotConverted': true,
      }),
    );
  } finally {
    client.close();
  }
}
