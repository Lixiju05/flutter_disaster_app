import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show decodeFirestoreFields;
import 'package:cryptography/cryptography.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';

Future<void> main() async {
  final file = File('docs/step112d_approved_manifest.json');
  if (await file.exists()) throw StateError('D_MANIFEST_EXISTS_PRESERVE');
  final b =
      jsonDecode(
            await File('docs/step112b_approved_manifest.json').readAsString(),
          )
          as Map;
  final time = DateTime.now().toUtc();
  final date = time
      .add(const Duration(hours: 8))
      .toIso8601String()
      .substring(0, 10)
      .replaceAll('-', '');
  final entropy = List<int>.generate(
    5,
    (_) => Random.secure().nextInt(256),
  ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final run = 'stg112d-$date-$entropy';
  final ids = {
    for (final name in [
      'sosId',
      'conflictSosId',
      'healthUid',
      'healthEventId',
      'itemId',
      'requestId',
      'pledgeId',
    ])
      name: '$run-$name',
  };
  final resident = b['identities']['residentUid'] as String;
  final seeds = <String, dynamic>{};
  final docs = <Map<String, dynamic>>[];
  void allow(
    String path,
    List<String> fields, {
    List<String> operations = const ['get', 'create'],
    List<String>? updates,
  }) {
    docs.add({
      'path': path,
      'operations': operations,
      'allowedFields': fields,
      if (updates != null) 'allowedUpdateFields': updates,
      'identity': 'explicit_step112d_synthetic',
      'initial': 'absent_or_readonly_preserve',
    });
  }

  void seed(String path, Map<String, Object?> data, {List<String>? updates}) {
    seeds[path] = encodeFirestoreFields(data);
    allow(
      path,
      data.keys.toList(),
      operations: ['get', 'create', if (updates != null) 'update'],
      updates: updates,
    );
  }

  for (final key in ['sosId', 'conflictSosId']) {
    final id = ids[key]!;
    seed(
      'sos_events/$id',
      {
        'schemaVersion': 1,
        'sosEventId': id,
        'reporterUid': ids['healthUid'],
        'name': 'STEP112D 合成求救 ${key == 'sosId' ? '主要' : '競爭'}',
        'createdAt': time,
        'resident': {
          'state': 'active',
          'reportedAt': time,
          'description': 'STEP112D browser-only synthetic case',
          'location': null,
        },
        'handling': {
          'status': 'pending',
          'version': 0,
          'startedAt': null,
          'completedAt': null,
        },
      },
      updates: ['handling'],
    );
  }
  seed('users/${ids['healthUid']}', {
    'id': ids['healthUid'],
    'name': 'STEP112D 合成居民',
    'area': 'STAGING-ONLY',
    'registeredAt': time,
    'phone': '09XX-XXX-112D',
    'email': 'step112d@example.invalid',
  });
  seed('health_reports/${ids['healthUid']}', {
    'id': ids['healthEventId'],
    'reporterId': ids['healthUid'],
    'name': 'STEP112D 合成健康',
    'status': '輕傷',
    'description': 'STEP112D synthetic abrasion',
    'sos': false,
    'lat': null,
    'lng': null,
    'reportTime': time,
    'taskStatus': 'accepted',
    'helperId': resident,
  });
  final healthDoc = SupplyDocument(
    ids['healthUid']!,
    decodeFirestoreFields(seeds['health_reports/${ids['healthUid']}']),
  );
  allow(
    'health_report_handling/${HealthHandlingService.eventKey(healthDoc)}',
    supplyFields['health_report_handling']!,
    operations: ['get', 'create', 'update'],
  );
  allow(
    'health_report_handling/${HealthHandlingService.key(healthDoc.id, HealthHandlingService.revision(healthDoc))}',
    supplyFields['health_report_handling']!,
    operations: ['get'],
  );
  allow(
    'sos_events/${ids['healthEventId']}',
    FirestoreSosEventStore.eventFields,
    operations: ['get'],
  );
  seed(
    'supply_items/${ids['itemId']}',
    {
      'name': 'STEP112D 合成飲水',
      'unit': '瓶',
      'category': '飲水',
      'inventoryQty': 0,
      'totalRequestedQty': 3,
      'totalPledgedQty': 5,
    },
    updates: ['inventoryQty'],
  );
  seed('supply_requests/${ids['requestId']}', {
    'userId': ids['healthUid'],
    'userName': 'STEP112D 合成申請人',
    'itemId': ids['itemId'],
    'itemName': 'STEP112D 合成飲水',
    'unit': '瓶',
    'quantity': 3,
    'status': 'pending',
    'createdAt': time,
    'updatedAt': time,
  });
  seed('supply_pledges/${ids['pledgeId']}', {
    'userId': resident,
    'userName': 'STEP112D 合成捐贈人',
    'itemId': ids['itemId'],
    'itemName': 'STEP112D 合成飲水',
    'unit': '瓶',
    'qty': 5,
    'status': 'delivered',
    'pledgedAt': time,
    'updatedAt': time,
  });
  for (final c in ['supply_request_handling', 'supply_request_issues']) {
    allow(
      '$c/${ids['requestId']}',
      supplyFields[c]!,
      operations: ['get', 'create', 'update'],
    );
  }
  allow(
    'supply_pledge_receipts/${ids['pledgeId']}',
    supplyFields['supply_pledge_receipts']!,
  );
  final publicKeys = <String>[];
  for (final d in b['devices']) {
    publicKeys.add(
      base64Encode([
        for (var i = 0; i < 64; i += 2)
          int.parse(d['noticePublicKeyHex'].substring(i, i + 2), radix: 16),
      ]),
    );
    allow(
      'reporter_handles/$resident/installations/${d['handle']}',
      [],
      operations: ['get'],
    );
  }
  final hash = (await Sha256().hash(
    utf8.encode('PUBLIC STEP112D TEST ONLY/$run'),
  )).bytes;
  final signer = await Ed25519().newKeyPairFromSeed(hash);
  final pub = (await signer.extractPublicKey()).bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  final deviceSeed = (await Sha256().hash(
    utf8.encode('PUBLIC STEP112D RECIPIENT ONLY/$run'),
  )).bytes;
  final device = await X25519().newKeyPairFromSeed(deviceSeed);
  final devicePub = (await device.extractPublicKey()).bytes;
  publicKeys.add(base64Encode(devicePub));
  final handle = (await Sha256().hash(
    utf8.encode('handle/$run'),
  )).bytes.take(6).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final registry =
      jsonDecode(
            jsonEncode(
              (b['seedDocuments'] as Map).entries
                  .firstWhere(
                    (e) => e.key.toString().startsWith('reporter_handles/'),
                  )
                  .value,
            ),
          )
          as Map<String, dynamic>;
  registry['noticePublicKey'] = {'bytesValue': base64Encode(devicePub)};
  registry['reporterHandle'] = {'stringValue': handle};
  registry['registeredAt'] = {'timestampValue': time.toIso8601String()};
  seeds['reporter_handles/$resident/installations/$handle'] = registry;
  allow(
    'reporter_handles/$resident/installations/$handle',
    registry.keys.toList(),
  );
  allow('admins/${b['identities']['adminUid']}', [], operations: ['get']);
  final m = {
    'schemaVersion': 2,
    'project': 'hucares-staging',
    'database': '(default)',
    'runId': run,
    'approvedBy': 'user-step112d',
    'identities': b['identities'],
    'uiCases': ids,
    'documents': docs,
    'seedDocuments': seeds,
    'noticeTestPublicKeys': {'1': pub},
    'approvedDevicePublicKeys': publicKeys,
    'targetHandle': handle,
    'safety': {
      'maxUiOperations': 24,
      'maxNotices': 16,
      'maxDocuments': 200,
      'createOnlySeed': true,
      'noDeletes': true,
      'noAuthChanges': true,
    },
    'expected': {
      'initialStock': 0,
      'pledgedQty': 5,
      'receivedQty': 4,
      'requestedQty': 3,
      'issuedPartial': 1,
      'issuedFinal': 3,
      'finalStock': 1,
      'residentStatusUnchanged': true,
      'independentHealthAndSos': true,
    },
    'registeredOperations': {},
    'registeredNotices': {},
  };
  final external = Directory(
    '${Platform.environment['USERPROFILE']}/HuCARES_Local/step112d_$run',
  );
  if (await external.exists()) throw StateError('D_EXTERNAL_ALREADY_EXISTS');
  await external.create(recursive: true);
  final keyFile = File('${external.path}/public-test-only-notice.key');
  await keyFile.writeAsString(
    hash.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    flush: true,
  );
  await file.writeAsString(
    const JsonEncoder.withIndent('  ').convert(m),
    flush: true,
  );
  await File('../.dart_tool/step112d/state.json').writeAsString(
    jsonEncode({
      'runId': run,
      'project': 'hucares-staging',
      'database': '(default)',
      'testKeyFile': keyFile.path,
      'external': external.path,
      'manifest': file.absolute.path,
    }),
  );
  print(
    jsonEncode({
      'status': 'planned',
      'seedDocuments': seeds.length,
      'boundedDocumentPaths': docs.length,
      'networkRequests': 0,
      'testKeyOutsideRepository': true,
      'runId': run,
    }),
  );
}
