import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

void main() {
  test(
    'staging draft compiles only in isolated Emulator; stock/roles/notice escalation denied',
    () async {
      final project = 'demo-stg112-${DateTime.now().microsecondsSinceEpoch}';
      final root =
          'http://127.0.0.1:9099/v1/projects/$project/databases/(default)/documents';
      final client = http.Client();
      String token(String uid) {
        String part(Map m) =>
            base64UrlEncode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
        return '${part({'alg': 'none'})}.${part({
          'sub': uid,
          'user_id': uid,
          'aud': project,
          'iss': 'https://securetoken.google.com/$project',
          'iat': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          'firebase': {'sign_in_provider': 'password'},
        })}.';
      }

      try {
        final compiled = await client.put(
          Uri.parse(
            'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules',
          ),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'rules': {
              'files': [
                {
                  'name': 'firestore.rules',
                  'content': File(
                    Platform.environment['STEP112_RULES_DRAFT'] ??
                        'docs/drafts/step112_staging.rules.example',
                  ).readAsStringSync(),
                },
              ],
            },
          }),
        );
        expect(
          compiled.statusCode,
          200,
          reason: 'Draft must compile, not merely parse locally',
        );
        final seed = await client.post(
          Uri.parse('$root:commit'),
          headers: {
            'Authorization': 'Bearer owner',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/admins/synthetic-admin',
                  'fields': {},
                },
                'currentDocument': {'exists': false},
              },
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/supply_items/synthetic-item',
                  'fields': {
                    'inventoryQty': {'integerValue': '0'},
                  },
                },
                'currentDocument': {'exists': false},
              },
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/sos_events/synthetic-event',
                  'fields': {
                    'reporterUid': {'stringValue': 'resident'},
                  },
                },
                'currentDocument': {'exists': false},
              },
            ],
          }),
        );
        expect(seed.statusCode, 200);
        final seedMore = await client.post(
          Uri.parse('$root:commit'),
          headers: {
            'Authorization': 'Bearer owner',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/health_report_sensitive/resident',
                  'fields': {
                    'surveySensitive': {
                      'mapValue': {
                        'fields': {
                          'notes': {'stringValue': 'synthetic-only'},
                        },
                      },
                    },
                  },
                },
                'currentDocument': {'exists': false},
              },
              {
                'update': {
                  'name':
                      'projects/$project/databases/(default)/documents/admin_notice_records/1234567890abcdef',
                  'fields': {
                    'synthetic': {'booleanValue': true},
                  },
                },
                'currentDocument': {'exists': false},
              },
            ],
          }),
        );
        expect(seedMore.statusCode, 200);
        final resident = {
          'Authorization': 'Bearer ${token('resident')}',
          'Content-Type': 'application/json',
        };
        final admin = {'Authorization': 'Bearer ${token('synthetic-admin')}'};
        expect(
          (await client.get(
            Uri.parse('$root/admins/synthetic-admin'),
            headers: admin,
          )).statusCode,
          200,
        );
        expect(
          (await client.get(
            Uri.parse('$root/admins/synthetic-admin'),
            headers: resident,
          )).statusCode,
          403,
        );
        expect(
          (await client.get(
            Uri.parse('$root/sos_events/synthetic-event'),
            headers: resident,
          )).statusCode,
          200,
        );
        expect(
          (await client.get(
            Uri.parse('$root/admins/synthetic-admin'),
          )).statusCode,
          403,
        );
        expect(
          (await client.get(
            Uri.parse('$root/admin_notice_records/1234567890abcdef'),
            headers: resident,
          )).statusCode,
          403,
        );
        expect(
          (await client.get(
            Uri.parse('$root/admin_notice_records/1234567890abcdef'),
            headers: admin,
          )).statusCode,
          200,
        );
        expect(
          (await client.get(
            Uri.parse('$root/health_report_sensitive/resident'),
            headers: resident,
          )).statusCode,
          200,
        );
        expect(
          (await client.get(
            Uri.parse('$root/health_report_sensitive/resident'),
            headers: admin,
          )).statusCode,
          403,
        );
        final healthUrl = Uri.parse('$root/health_reports/resident');
        expect(
          (await client.patch(
            healthUrl,
            headers: resident,
            body: jsonEncode({
              'fields': {
                'reporterId': {'stringValue': 'resident'},
                'sos': {'booleanValue': true},
                'status': {'stringValue': '重傷'},
              },
            }),
          )).statusCode,
          200,
        );
        expect(
          (await client.patch(
            healthUrl.replace(
              queryParameters: {'updateMask.fieldPaths': 'phone'},
            ),
            headers: resident,
            body: jsonEncode({
              'fields': {
                'phone': {'stringValue': '09XX-XXX-XXX'},
              },
            }),
          )).statusCode,
          403,
        );
        expect(
          (await client.patch(
            Uri.parse('$root/users/resident'),
            headers: resident,
            body: jsonEncode({
              'fields': {
                'role': {'stringValue': 'admin'},
              },
            }),
          )).statusCode,
          200,
        );
        // Profile role is NOT an authorization source; still cannot read records.
        expect(
          (await client.get(
            Uri.parse('$root/admin_notice_records/1234567890abcdef'),
            headers: resident,
          )).statusCode,
          403,
        );
        for (final path in [
          'admin_roles/resident',
          'admins/resident',
          'health_report_handling/any',
          'supply_items/synthetic-item',
          'admin_notices/1234567890abcdef',
        ]) {
          final r = await client.patch(
            Uri.parse('$root/$path'),
            headers: resident,
            body: jsonEncode({
              'fields': {
                'inventoryQty': {'integerValue': '100'},
              },
            }),
          );
          expect(r.statusCode, 403, reason: 'Resident must not modify $path');
        }
      } finally {
        client.close();
      }
    },
    skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
        ? 'Explicit isolated Emulator required'
        : false,
  );
}
