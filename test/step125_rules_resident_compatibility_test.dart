// Synthetic local Rules compatibility, not packet signature or device acceptance.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'step112c_notice_rules_test.dart' as peer;
import 'step124_production_rules_test.dart' as supply;
import 'package:flutter_disaster_app/admin_APP/services/admin_notice/notice_wire.dart';

void main() {
  supply.runSupplyRulesTests(
      rulesPath: 'admin_server/docs/drafts/step125_business.rules.candidate');
  for (final rulesPath in [
    'admin_server/docs/drafts/step124_production.rules.candidate',
    'admin_server/docs/drafts/step125_business.rules.candidate'
  ]) {
    test('$rulesPath preserves resident, mutual aid and Gateway contracts',
        () async {
      HttpOverrides.global = null;
      final project = 'demo-rule-${newNoticeId()}';
      final client = http.Client();
      final db = 'projects/$project/databases/(default)';
      final base = 'http://127.0.0.1:9099/v1/$db/documents';
      var checks = 0;
      Map field(Object? x) => x == null
          ? {'nullValue': null}
          : x is bool
              ? {'booleanValue': x}
              : x is int
                  ? {'integerValue': '$x'}
                  : x is double
                      ? {'doubleValue': x}
                      : x is DateTime
                          ? {'timestampValue': x.toUtc().toIso8601String()}
                          : x is List<int>
                              ? {'bytesValue': base64Encode(x)}
                              : {'stringValue': x};
      Map write(String path, Map<String, Object?> fields,
              {List<String>? mask, String? serverTime}) =>
          {
            'update': {
              'name': '$db/documents/$path',
              'fields': {for (final e in fields.entries) e.key: field(e.value)}
            },
            if (mask != null) 'updateMask': {'fieldPaths': mask},
            if (serverTime != null)
              'updateTransforms': [
                {'fieldPath': serverTime, 'setToServerValue': 'REQUEST_TIME'}
              ],
          };
      Future<void> put(
          String actor, String path, Map<String, Object?> fields, int status,
          {List<String>? mask, String? serverTime}) async {
        final r = await client.post(Uri.parse('$base:commit'),
            headers: {
              'content-type': 'application/json',
              'Authorization': 'Bearer ${peer.userToken(project, actor)}'
            },
            body: jsonEncode({
              'writes': [
                write(path, fields, mask: mask, serverTime: serverTime)
              ]
            }));
        expect(r.statusCode, status, reason: '$actor $path');
        checks++;
      }

      Future<void> read(String? actor, String path, int status) async {
        final r = await client.get(Uri.parse('$base/$path'), headers: {
          if (actor != null)
            'Authorization': 'Bearer ${peer.userToken(project, actor)}'
        });
        expect(r.statusCode, status);
        checks++;
      }

      try {
        final load = await client.put(
            Uri.parse(
                'http://127.0.0.1:9099/emulator/v1/projects/$project:securityRules'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'rules': {
                'files': [
                  {
                    'name': 'firestore.rules',
                    'content': File(rulesPath).readAsStringSync()
                  }
                ]
              }
            }));
        expect(load.statusCode, 200);
        await put('resident', 'users/resident', {'name': '合成測試居民'}, 200);
        await read('resident', 'users/resident', 200);
        await read('stranger', 'users/resident', 403);
        await put('resident', 'admins/resident', {}, 403);
        await put(
            'resident',
            'health_reports/resident',
            {
              'reporterId': 'resident',
              'status': '重傷',
              'sos': true,
              'reportTime': DateTime.now().toUtc(),
              'lat': null,
              'lng': null
            },
            200);
        await read('stranger', 'health_reports/resident', 200);
        await read(null, 'health_reports/resident', 403);
        await put('stranger', 'health_reports/resident', {'status': '安全'}, 403,
            mask: ['status']);
        await put('helper', 'health_reports/resident',
            {'taskStatus': 'accepted', 'helperId': 'helper'}, 200,
            mask: ['taskStatus', 'helperId']);
        await put('stranger', 'health_reports/resident',
            {'taskStatus': 'done', 'helperId': 'stranger'}, 403,
            mask: ['taskStatus', 'helperId']);
        await put('helper', 'health_reports/resident',
            {'taskStatus': 'waiting', 'helperId': null}, 200,
            mask: ['taskStatus', 'helperId']);
        await put('helper', 'health_reports/resident',
            {'taskStatus': 'accepted', 'helperId': 'helper'}, 200,
            mask: ['taskStatus', 'helperId']);
        await put('helper', 'health_reports/resident',
            {'taskStatus': 'done', 'helperId': 'helper'}, 200,
            mask: ['taskStatus', 'helperId']);
        await put('resident', 'health_reports/resident', {'sos': false}, 200,
            mask: ['sos']);
        await put('resident', 'health_reports/resident', {'status': '安全'}, 200,
            mask: ['status']);
        await put('resident', 'health_report_sensitive/resident',
            {'reporterId': 'resident', 'phone': '09XX-XXX-001'}, 200);
        await read('resident', 'health_report_sensitive/resident', 200);
        await read('stranger', 'health_report_sensitive/resident', 403);
        await put(
            'resident',
            'reporter_handles/resident/installations/001122334455',
            {
              'reporterHandle': '001122334455',
              'signingPublicKey': List.filled(32, 1),
              'noticePublicKey': List.filled(32, 2)
            },
            200,
            serverTime: 'registeredAt');
        await read('resident',
            'reporter_handles/resident/installations/001122334455', 200);
        await read('stranger',
            'reporter_handles/resident/installations/001122334455', 403);
        final now = DateTime.now().toUtc();
        final mesh = <String, Object?>{
          'schemaVersion': 2,
          'reporterHandle': '001122334455',
          'status': '重傷',
          'sos': true,
          'lat': null,
          'lng': null,
          'reportTime': now,
          'gatewayUid': 'gateway',
          'senderPeerId': '0123456789abcdef',
          'rawPacket': [1, 2, 3],
          'announcement': null
        };
        await put('gateway', 'mesh_reports/001122334455', mesh, 200,
            serverTime: 'uploadedAt');
        await put('gateway', 'mesh_reports/001122334455', mesh, 403,
            serverTime: 'uploadedAt');
        await put('gateway', 'mesh_reports/001122334455',
            {...mesh, 'reportTime': now.add(const Duration(seconds: 1))}, 200,
            serverTime: 'uploadedAt');
        await put('other', 'mesh_reports/001122334455',
            {...mesh, 'reportTime': now.add(const Duration(seconds: 2))}, 403,
            serverTime: 'uploadedAt');
        final packet = 'a' * 32;
        await put(
            'gateway',
            'mesh_supply_packets/$packet',
            {
              'schemaVersion': 1,
              'packetId': packet,
              'exchangeId': 'b' * 32,
              'action': 'offer',
              'originPeerId': '0123456789abcdef',
              'itemId': 'item',
              'itemName': '合成物資',
              'quantity': 3,
              'unit': '份',
              'createdAt': now,
              'gatewayUid': 'gateway',
              'rawPacket': [1, 2, 3]
            },
            200,
            serverTime: 'uploadedAt');
        // No production endpoint, ADC or actual packet signature is used by this test.
        expect(checks, 26);
      } finally {
        client.close();
      }
    },
        skip: Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099'
            ? 'Explicit local Emulator required'
            : false);
  }
}
