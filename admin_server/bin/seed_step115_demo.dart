import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import '../tool/seed_mesh_demo.dart' as mesh;

/// Fixed synthetic IDs, create-if-absent only. Does not replace the puli dataset.
Future<void> main() async {
  if (Platform.environment['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099' ||
      Platform.environment['LOCAL_MESH_DEMO_SEED'] != 'puli-demo' ||
      Platform.environment['LOCAL_MESH_DEMO_VARIANT'] != 'step115')
    throw StateError('LOCAL_STEP115_SCOPE_REQUIRED');
  const root = 'projects/demo-hucares-sos/databases/puli-demo/documents';
  final now = DateTime.now().toUtc(), client = http.Client();
  const request = '11500000-0000-4000-8000-000000000001',
      pledge = '11500000-0000-4000-8000-000000000002';
  final docs = <String, Map<String, Object?>>{};
  for (final role in ['sos', 'health']) {
    final uid = 'puli-step115-$role';
    docs['users/$uid'] = {
      'name': role == 'sos' ? '總審求救居民（合成）' : '總審健康居民（合成）',
      'area': '南投縣埔里鎮',
      'phone': '09XX-115-00（示意）',
      'registeredAt': now,
    };
    docs['health_reports/$uid'] = {
      'id': 'puli-step115-$role-report',
      'reporterId': uid,
      'name': docs['users/$uid']!['name'],
      'status': role == 'sos' ? '重傷' : '輕傷',
      'sos': role == 'sos',
      'lat': role == 'sos' ? null : 23.9625,
      'lng': role == 'sos' ? null : 120.965,
      'reportTime': now,
      'description': '僅限本機合成資料，供總審操作驗收',
      'taskStatus': 'waiting',
    };
  }
  docs['sos_events/puli-step115-sos-report'] = {
    'schemaVersion': 1,
    'sosEventId': 'puli-step115-sos-report',
    'reporterUid': 'puli-step115-sos',
    'name': '總審求救居民（合成）',
    'createdAt': now,
    'resident': {
      'state': 'active',
      'reportedAt': now,
      'healthStatus': '重傷',
      'location': null,
      'description': '合成求救；GPS 未提供',
    },
    'handling': {'status': 'pending', 'version': 0},
  };
  docs['supply_items/puli-step115-water'] = {
    'name': '總審驗收飲水（合成）',
    'unit': '瓶',
    'category': '食品飲水',
    'inventoryQty': 12,
    'totalRequestedQty': 4,
    'totalPledgedQty': 5,
  };
  docs['supply_requests/$request'] = {
    'userId': 'puli-step115-sos',
    'userName': '總審求救居民（合成）',
    'itemId': 'puli-step115-water',
    'itemName': '總審驗收飲水（合成）',
    'unit': '瓶',
    'quantity': 4,
    'status': 'pending',
    'createdAt': now,
    'updatedAt': now,
  };
  docs['supply_pledges/$pledge'] = {
    'userId': 'puli-step115-health',
    'userName': '總審健康居民（合成）',
    'itemId': 'puli-step115-water',
    'itemName': '總審驗收飲水（合成）',
    'unit': '瓶',
    'qty': 5,
    'status': 'delivered',
    'pledgedAt': now,
    'updatedAt': now,
  };
  for (var n = 0; n < 2; n++) {
    final id = '1150000000004000800000000000001$n';
    docs['mesh_supply_packets/$id'] = {
      'schemaVersion': 1,
      'packetId': id,
      'exchangeId': (n == 0 ? request : pledge).replaceAll('-', ''),
      'action': n == 0 ? 'request' : 'offer',
      'originPeerId': '115a000000000001',
      'itemId': 'puli-step115-water',
      'itemName': '總審驗收飲水（合成）',
      'quantity': n == 0 ? 4 : 5,
      'unit': '瓶',
      'createdAt': now,
      'uploadedAt': now,
      'gatewayUid': 'puli-step115-synthetic-gateway',
    };
  }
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
          'content-type': 'application/json',
        },
        body: jsonEncode({'writes': writes}),
      );
      if (r.statusCode != 200) throw StateError('LOCAL_CREATE_NOT_CONFIRMED');
    }
    stdout.writeln(
      jsonEncode({
        'environment': 'local_emulator',
        'project': 'demo-hucares-sos',
        'database': 'puli-demo',
        'created': writes.length,
        'existingPreserved': true,
        'paths': docs.keys.toList(),
      }),
    );
  } finally {
    client.close();
  }
  await mesh.main();
}
