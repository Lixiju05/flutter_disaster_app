import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:cryptography/dart.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';

Future<void> main() async {
  final file = File('docs/step112b_approved_manifest.json');
  final m = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  if (m['schemaVersion'] != 2 ||
      m['project'] != StagingConfig.project ||
      m['database'] != StagingConfig.database ||
      m.containsKey('seededAt'))
    throw StateError('Fresh fixed staging manifest required');
  if (m.containsKey('seedDocuments')) {
    print('EXISTING_PLAN_PRESERVED');
    return;
  }
  final run = m['runId'] as String;
  final ids = m['identities'] as Map;
  final uid = ids['residentUid'] as String, admin = ids['adminUid'] as String;
  final time = DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().millisecondsSinceEpoch ~/ 1000 * 1000,
    isUtc: true,
  );
  final seeds = <String, Map<String, Object?>>{};
  final documents = m['documents'] as List;
  void allow(
    String path,
    List<String> fields, {
    List<String> operations = const ['get', 'create', 'update'],
  }) {
    if (documents.any((e) => e['path'] == path)) return;
    documents.add({
      'path': path,
      'operations': operations,
      'allowedFields': fields,
      'identity': 'staging_writer',
      'purpose': 'bounded synthetic STEP11.2B only',
    });
  }

  void source(String path, Map<String, Object?> data) {
    seeds[path] = data;
    allow(path, data.keys.toList());
  }

  for (final i in ['main', 'withdrawn']) {
    final id = '$run-sos-$i';
    source('sos_events/$id', {
      'schemaVersion': 1,
      'sosEventId': id,
      'reporterUid': uid,
      'name': 'Staging合成居民',
      'createdAt': time,
      'resident': {
        'state': i == 'main' ? 'active' : 'withdrawn',
        'reportedAt': time,
        'description': 'Staging synthetic only',
        'location': null,
      },
      'handling': {
        'status': 'pending',
        'version': 0,
        'startedAt': null,
        'completedAt': null,
      },
      'syntheticRunId': run,
    });
    for (final op in [
      'sos-start',
      'sos-complete',
      'sos-conflict',
      'sos-withdrawn',
      'sos-concurrent-a',
      'sos-concurrent-b',
    ]) {
      allow(
        'sos_events/$id/actions/$run-$op',
        FirestoreSosEventStore.actionFields,
      );
    }
  }
  source('supply_items/$run-item', {
    'name': 'Staging合成飲水',
    'unit': '瓶',
    'category': '飲水',
    'inventoryQty': 0,
    'totalRequestedQty': 7,
    'totalPledgedQty': 10,
  });
  for (final id in ['$run-request', '$run-cancel-request']) {
    source('supply_requests/$id', {
      'userId': uid,
      'userName': 'Staging合成居民',
      'itemId': '$run-item',
      'itemName': 'Staging合成飲水',
      'unit': '瓶',
      'quantity': id.endsWith('cancel-request') ? 4 : 3,
      'status': 'pending',
      'createdAt': time,
      'updatedAt': time,
    });
    allow(
      'supply_request_handling/$id',
      supplyFields['supply_request_handling']!,
    );
    allow('supply_request_issues/$id', supplyFields['supply_request_issues']!);
  }
  for (final id in ['$run-pledge', '$run-cancel-pledge']) {
    source('supply_pledges/$id', {
      'userId': uid,
      'userName': 'Staging合成捐贈者',
      'itemId': '$run-item',
      'itemName': 'Staging合成飲水',
      'unit': '瓶',
      'qty': 5,
      'status': 'delivered',
      'pledgedAt': time,
      'updatedAt': time,
    });
    allow(
      'supply_pledge_receipts/$id',
      supplyFields['supply_pledge_receipts']!,
    );
  }
  final healthId = '$run-health';
  source('health_reports/$uid', {
    'id': healthId,
    'reporterId': uid,
    'name': 'Staging合成居民',
    'status': '重傷',
    'description': 'Staging synthetic',
    'sos': false,
    'lat': null,
    'lng': null,
    'reportTime': time.toIso8601String(),
    'taskStatus': 'accepted',
    'helperId': admin,
  });
  final eventKey = HealthHandlingService.key(uid, 'event:$healthId');
  final revision = sha256
      .convert(
        utf8.encode(
          jsonEncode([uid, healthId, time.toIso8601String(), '重傷', false]),
        ),
      )
      .toString();
  for (final key in [eventKey, HealthHandlingService.key(uid, revision)]) {
    allow(
      'health_report_handling/$key',
      supplyFields['health_report_handling']!,
    );
  }
  for (final op in ['health-start', 'health-complete', 'health-conflict']) {
    allow(
      'health_report_operations/$run-$op',
      supplyFields['health_report_operations']!,
    );
  }
  for (final op in [
    'receipt',
    'receipt-conflict',
    'receipt-cancel',
    'start',
    'complete',
    'early',
    'issue-one',
    'issue-two',
    'issue-over',
    'issue-version',
    'cancel-issue',
    'rollback',
    'atomic-collision',
    'handling-concurrent-a',
    'handling-concurrent-b',
  ]) {
    allow('supply_operations/$run-$op', supplyFields['supply_operations']!);
  }
  for (final id in [uid, admin]) {
    allow('users/$id', ['name'], operations: ['get']);
    allow(
      'admin_roles/$id',
      ['schemaVersion', 'role', 'enabled'],
      operations: ['get'],
    );
  }
  final devicePublic = <Map<String, Object?>>[];
  List<int> seed(String label) =>
      sha256.convert(utf8.encode('PUBLIC STAGING TEST ONLY/$run/$label')).bytes;
  for (var n = 0; n < 6; n++) {
    final handle = sha256.convert(seed('handle$n')).toString().substring(0, 12);
    final pair = await DartEd25519().newKeyPairFromSeed(seed('mesh$n'));
    final pub = (await pair.extractPublicKey()).bytes;
    final noisePair = await DartX25519().newKeyPairFromSeed(seed('noise$n'));
    final noise = (await noisePair.extractPublicKey()).bytes;
    final noticePair = await DartX25519().newKeyPairFromSeed(seed('notice$n'));
    final notice = (await noticePair.extractPublicKey()).bytes;
    final peer = sha256.convert(noise).bytes.sublist(0, 8);
    Future<List<int>> packet(
      int type,
      List<int> payload, {
      bool compressed = false,
    }) async {
      final blob = compressed
          ? [
              ...(ByteData(
                2,
              )..setUint16(0, payload.length)).buffer.asUint8List(),
              ...ZLibEncoder(raw: true).convert(payload),
            ]
          : payload;
      final header = ByteData(14)
        ..setUint8(0, 1)
        ..setUint8(1, type)
        ..setUint8(2, 0)
        ..setUint64(3, time.millisecondsSinceEpoch)
        ..setUint8(11, compressed ? 4 : 0)
        ..setUint16(12, blob.length);
      final body = [...header.buffer.asUint8List(), ...peer, ...blob];
      final sig = await DartEd25519().sign(
        meshSigningPadding(body),
        keyPair: pair,
      );
      body[2] = 7;
      body[11] = compressed ? 6 : 2;
      return meshSigningPadding([...body, ...sig.bytes]);
    }

    if (n < 2) {
      final health = [
        1,
        3,
        ...[
          for (var i = 0; i < 12; i += 2)
            int.parse(handle.substring(i, i + 2), radix: 16),
        ],
        n == 0 ? 2 : 1,
        0,
        ...(ByteData(4)..setUint32(0, time.millisecondsSinceEpoch ~/ 1000))
            .buffer
            .asUint8List(),
      ];
      final raw = await packet(0x30, health, compressed: n == 1);
      final ann = await packet(1, [
        1,
        9,
        ...utf8.encode('synthetic'),
        2,
        32,
        ...noise,
        3,
        32,
        ...pub,
      ]);
      source('mesh_reports/$handle', {
        'schemaVersion': 2,
        'reporterHandle': handle,
        'status': n == 0 ? '重傷' : '輕傷',
        'sos': false,
        'lat': null,
        'lng': null,
        'reportTime': time,
        'uploadedAt': time,
        'gatewayUid': admin,
        'senderPeerId': meshHex(peer),
        'rawPacket': raw,
        'announcement': ann,
      });
    }
    // Six actual test devices for one approved synthetic UID, fresh test-only keys.
    source('reporter_handles/$uid/installations/$handle', {
      'reporterHandle': handle,
      'signingPublicKey': pub,
      'noticePublicKey': notice,
      'registeredAt': time,
    });
    devicePublic.add({
      'handle': handle,
      'index': n,
      'noticePublicKeyHex': meshHex(notice),
    });
  }
  // Two immutable gateway packets for the same exchange/origin; Reader dedups.
  final exchange = sha256.convert(seed('exchange')).toString().substring(0, 32);
  for (var n = 0; n < 2; n++) {
    final packet = sha256
        .convert(seed('supply-packet$n'))
        .toString()
        .substring(0, 32);
    source('mesh_supply_packets/$packet', {
      'schemaVersion': 1,
      'packetId': packet,
      'exchangeId': exchange,
      'action': 'request',
      'originPeerId': sha256
          .convert(seed('supply-origin'))
          .toString()
          .substring(0, 16),
      'itemId': '$run-item',
      'itemName': 'Staging合成飲水',
      'quantity': 2,
      'unit': '瓶',
      'createdAt': time,
      'uploadedAt': time,
      'gatewayUid': admin,
    });
  }
  final encoded = <String, Object?>{};
  for (final e in seeds.entries) {
    final fields = encodeFirestoreFields(e.value);
    for (final key in [
      'rawPacket',
      'announcement',
      'signingPublicKey',
      'noticePublicKey',
    ]) {
      if (e.value[key] is List<int>)
        fields[key] = {'bytesValue': base64Encode(e.value[key] as List<int>)};
    }
    encoded[e.key] = fields;
  }
  m['seedDocuments'] = encoded;
  m['devices'] = devicePublic;
  m['transactions'] = [
    {
      'name': 'supply_receipt_issue_A',
      'initialStock': 0,
      'receivedQty': 5,
      'partialIssue': 1,
      'remainingIssue': 2,
      'finalStock': 2,
      'residentStatusUnchanged': true,
      'rollback': 'all document preconditions and operation histories atomic',
    },
    {
      'name': 'cancel_race',
      'allowedFields': ['status', 'updatedAt'],
      'expected': 'cancelled source rejects issue/receipt; stock unchanged',
    },
    {
      'name': 'health_sos_independent',
      'initial': 'pending',
      'transitions': ['processing', 'completed'],
      'expected': 'health/aid/resident SOS fields unchanged',
    },
    {
      'name': 'mesh',
      'expected':
          'both valid signatures; no GPS still listed; exchange dedup without stock writes',
    },
    {
      'name': 'notice',
      'identity': 'firebase_admin_id_token',
      'expected':
          'exact new IDs will be composed and appended before any publish; no SA publishing',
    },
  ];
  m['generatedAtUtc'] = time.toIso8601String();
  await file.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(m)}\n',
    flush: true,
  );
  print(
    jsonEncode({
      'status': 'planned',
      'project': StagingConfig.project,
      'seedDocuments': seeds.length,
      'exactPaths': documents.length,
      'networkRequests': 0,
      'formalKeysUsed': false,
    }),
  );
}
