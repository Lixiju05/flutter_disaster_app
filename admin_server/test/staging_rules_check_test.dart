import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_rules_check.dart';
import 'staging_acceptance_test.dart' show stageCode;

void main() {
  for (final mode in [
    'denied',
    'unexplained403',
    'disabledApi',
    'allowed',
    'networkError',
    'ownerDenied',
  ]) {
    test(
      'resident Rules check flow: $mode (Mock, not cloud Rules proof)',
      () async {
        final manifest = StagingManifest.fresh()..state = 'passed';
        final calls = <http.Request>[];
        final originalPath = 'sos_events/${manifest.event}';
        manifest.created[originalPath] = '2026-01-01T00:00:00Z';
        final reader = StagingTransport(
          MockClient(
            (r) async => http.Response(
              jsonEncode({
                'name': '${StagingConfig.db}/documents/$originalPath',
                'fields': {},
                'updateTime': '2026-01-02T00:00:00Z',
              }),
              200,
            ),
          ),
          manifest,
        );
        final resident = StagingTransport(
          MockClient((r) async {
            calls.add(r);
            if (r.method == 'GET') {
              return http.Response('{}', mode == 'ownerDenied' ? 403 : 200);
            }
            expect(r.method, 'PATCH');
            expect(r.url.queryParametersAll.length, 1);
            if (mode == 'networkError') {
              throw http.ClientException('SYNTHETIC_NO_NETWORK');
            }
            if (mode == 'allowed') {
              return http.Response(
                '{"updateTime":"2026-01-02T00:00:00Z"}',
                200,
              );
            }
            if (mode == 'unexplained403') return http.Response('{}', 403);
            return http.Response(
              jsonEncode({
                'error': {
                  'status': 'PERMISSION_DENIED',
                  if (mode == 'disabledApi')
                    'details': [
                      {'reason': 'SERVICE_DISABLED'},
                    ],
                },
              }),
              403,
            );
          }),
          manifest,
          rulesProbe: true,
        );
        try {
          if (mode == 'denied') {
            final result = await stagingRulesCheck(reader, resident, manifest);
            expect(result['protectedWritesDenied'], 3);
            expect(result['iamNotUsedForRules'], true);
            expect(calls.map((r) => r.method), [
              'GET',
              'PATCH',
              'PATCH',
              'PATCH',
            ]);
            expect(manifest.state, 'passed');
            expect(manifest.created[originalPath], '2026-01-01T00:00:00Z');
          } else if (mode == 'networkError') {
            await expectLater(
              stagingRulesCheck(reader, resident, manifest),
              throwsA(isA<http.ClientException>()),
            );
            expect(calls.length, 2);
          } else {
            await expectLater(
              stagingRulesCheck(reader, resident, manifest),
              throwsA(
                stageCode(
                  mode == 'ownerDenied'
                      ? 'STAGING_RULES_OWNER_READ_FAILED'
                      : 'STAGING_RULES_PROTECTED_WRITE_NOT_DENIED',
                ),
              ),
            );
            expect(calls.length, mode == 'ownerDenied' ? 1 : 2);
            if (mode == 'allowed') {
              expect(manifest.state, 'failed');
              expect(manifest.created[originalPath], '2026-01-02T00:00:00Z');
            }
          }
        } finally {
          reader.close();
          resident.close();
        }
      },
    );
  }
}
