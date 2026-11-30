import 'dart:convert';
import 'dart:io';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show decodeFirestoreFields;

Future<void> main(List<String> args) async {
  final m =
      jsonDecode(
            File('docs/step112d_approved_manifest.json').readAsStringSync(),
          )
          as Map;
  final cfg = StagingConfig.load(Platform.environment);
  cfg.preflight(Platform.environment['STAGING_PREFLIGHT_FILE'] ?? '');
  if (Platform.environment['STEP112D_APPROVED_RUN'] != m['runId'])
    throw StateError('D_EXACT_RUN_REQUIRED');
  final reader = await cfg.factory().createReader();
  final result = <String, dynamic>{
    'project': 'hucares-staging',
    'database': '(default)',
    'dataWrites': 0,
  };
  final cases = m['uiCases'] as Map;
  final paths = {
    'sos': 'sos_events/${cases['sosId']}',
    'health': 'health_reports/${cases['healthUid']}',
    'item': 'supply_items/${cases['itemId']}',
    'request': 'supply_requests/${cases['requestId']}',
    'pledge': 'supply_pledges/${cases['pledgeId']}',
    'receipt': 'supply_pledge_receipts/${cases['pledgeId']}',
    'handling': 'supply_request_handling/${cases['requestId']}',
    'issues': 'supply_request_issues/${cases['requestId']}',
  };
  try {
    for (final e in paths.entries) {
      if (!(m['documents'] as List).any((d) => d['path'] == e.value))
        throw StateError('D_READ_SCOPE_REQUIRED');
      final r = await reader.get(stagingUri('/documents/${e.value}'));
      if (r.statusCode == 404) {
        result[e.key] = null;
        continue;
      }
      if (r.statusCode != 200) throw StateError('D_AUDIT_READ_${r.statusCode}');
      final f = decodeFirestoreFields(jsonDecode(r.body)['fields']);
      result[e.key] = {
        for (final k in [
          'inventoryQty',
          'totalRequestedQty',
          'quantity',
          'qty',
          'status',
          'sos',
          'taskStatus',
          'version',
          'receivedQty',
          'issuedQty',
          'totalIssuedQty',
          'remainingQty',
        ])
          if (f.containsKey(k)) k: f[k],
        if (f['handling'] is Map)
          'handling': {
            'status': (f['handling'] as Map)['status'],
            'version': (f['handling'] as Map)['version'],
          },
      };
    }
    final notices = m['registeredNotices'] as Map? ?? {};
    var paired = 0, guards = 0, receipts = 0;
    for (final value in notices.values) {
      final n = jsonDecode(value as String) as Map;
      final id = n['id'];
      final wire = await reader.get(stagingUri('/documents/admin_notices/$id'));
      final record = await reader.get(
        stagingUri('/documents/admin_notice_records/$id'),
      );
      if (wire.statusCode != 200 || record.statusCode != 200)
        throw StateError('D_NOTICE_PAIR_MISSING');
      final wf = jsonDecode(wire.body)['fields'];
      if (wf['wire']['bytesValue'] != n['wireBase64'])
        throw StateError('D_NOTICE_BYTES_MISMATCH');
      final rf = jsonDecode(record.body)['fields'] as Map;
      Object? normalized(Object? v) => v is Map && v.containsKey('arrayValue')
          ? {
              'arrayValue': {
                'values': ((v['arrayValue'] as Map)['values'] as List? ?? [])
                    .map(normalized)
                    .toList(),
              },
            }
          : v is Map
          ? {
              for (final k in v.keys.map((k) => k.toString()).toList()..sort())
                k: k == 'timestampValue'
                    ? DateTime.parse(v[k]).toUtc().toIso8601String()
                    : normalized(v[k]),
            }
          : v is List
          ? v.map(normalized).toList()
          : v;
      final expected = n['recordFields'] as Map;
      if (jsonEncode(normalized({for (final k in expected.keys) k: rf[k]})) !=
          jsonEncode(normalized(expected)))
        throw StateError(
          'D_NOTICE_RECORD_MISMATCH_' +
              expected.keys
                  .where(
                    (k) =>
                        jsonEncode(normalized(rf[k])) !=
                        jsonEncode(normalized(expected[k])),
                  )
                  .join('_')
                  .toUpperCase(),
        );
      paired++;
      final replaces = expected['replaces']?['stringValue'];
      if (replaces != null) {
        final r = await reader.get(
          stagingUri(
            '/documents/admin_notice_records/$replaces/replacements/current',
          ),
        );
        if (r.statusCode != 200) throw StateError('D_NOTICE_GUARD_MISSING');
        guards++;
      }
      if (expected['kind']?['stringValue'] == 'targeted') {
        final r = await reader.get(
          stagingUri(
            '/documents/admin_notices/$id/receipts/${m['identities']['residentUid']}',
          ),
        );
        if (r.statusCode == 200)
          receipts++;
        else if (r.statusCode != 404)
          throw StateError('D_NOTICE_RECEIPT_READ_FAILED');
      }
    }
    result['notices'] = {
      'pairedAndExact': paired,
      'replacementGuards': guards,
      'syntheticReceiptDocuments': receipts,
      'phoneDeliveryClaimed': false,
    };
    final file = File('../.dart_tool/step112d/audit_${args.single}.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(result),
    );
    print(jsonEncode(result));
  } finally {
    reader.close();
  }
}
