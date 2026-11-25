import 'dart:convert';
import 'package:http/http.dart' as http;
import 'staging_acceptance.dart';

/// Caller must first verify the resident's ID token and absence of admin role.
/// The scoped resident client uses the ID token, never service-account OAuth.
Future<Map<String, Object?>> stagingRulesCheck(
  http.Client reader,
  http.Client resident,
  StagingManifest manifest,
) async {
  if (manifest.state != 'passed') {
    throw const StagingFailure('STAGING_WRITER_RUN_REQUIRED');
  }
  final own = await resident.get(
    stagingUri('/documents/sos_events/${manifest.event}'),
  );
  if (own.statusCode != 200) {
    throw const StagingFailure('STAGING_RULES_OWNER_READ_FAILED');
  }
  for (final entry in {
    'sos_events/${manifest.event}': (
      'handling.status',
      {
        'handling': {
          'mapValue': {
            'fields': {
              'status': {'stringValue': 'processing'},
            },
          },
        },
      },
    ),
    'supply_request_handling/${manifest.request}': (
      'status',
      {
        'status': {'stringValue': 'processing'},
      },
    ),
    'supply_items/${manifest.item}': (
      'inventoryQty',
      {
        'inventoryQty': {'integerValue': '999'},
      },
    ),
  }.entries) {
    final response = await resident.patch(
      stagingUri(
        '/documents/${entry.key}',
      ).replace(queryParameters: {'updateMask.fieldPaths': entry.value.$1}),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'fields': entry.value.$2}),
    );
    var denied = false;
    try {
      final raw = jsonDecode(response.body) as Map;
      final error = raw['error'] as Map;
      final details = error['details'];
      denied =
          response.statusCode == 403 &&
          error['status'] == 'PERMISSION_DENIED' &&
          !(details is List &&
              details.any(
                (e) =>
                    e is Map &&
                    {
                      'SERVICE_DISABLED',
                      'API_DISABLED',
                      'ACCESS_TOKEN_SCOPE_INSUFFICIENT',
                    }.contains(e['reason']),
              ));
    } catch (_) {
      /* An unexplained 403 is not proof of Rules enforcement. */
    }
    if (!denied) {
      manifest.state = 'failed';
      if (response.statusCode == 200) {
        try {
          final ack = jsonDecode(response.body) as Map;
          final doc = await stagingGet(reader, entry.key);
          if (doc != null &&
              ack['updateTime'] is String &&
              doc['updateTime'] == ack['updateTime']) {
            manifest.created[entry.key] = ack['updateTime'] as String;
          }
        } catch (_) {
          /* Unknown writes require manual reconciliation. */
        }
      }
      throw const StagingFailure('STAGING_RULES_PROTECTED_WRITE_NOT_DENIED');
    }
  }
  return {
    'status': 'passed',
    'verification': 'resident_id_token_rules',
    'ownerRead': true,
    'protectedWritesDenied': 3,
    'iamNotUsedForRules': true,
  };
}
