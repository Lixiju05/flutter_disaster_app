import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'support/firebase_admin_fixture.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/deployment/production_writer_preflight.dart';
import 'package:admin_server/deployment/deployment_config.dart';
import 'package:admin_server/deployment/production_write_policy.dart';

const project = 'bitchat-android-disaster-app';
void main() {
  for (final type in [
    'startSosEventProcessing',
    'completeSosEventProcessing',
  ]) {
    test(
      'disabled canonical service rejects linked-route $type before data access',
      () async {
        final f = FirebaseAdminFixture();
        final auth = f.auth(singleCenterAdmins: true);
        final store = NoCanonicalStore();
        final service = SosEventService(
          store,
          SosAdminGuard.firebase(auth),
          readsEnabled: true,
          writesEnabled: false,
        );
        await expectLater(
          service.transition(f.bearer, {
            'type': type,
            'sosEventId': 'same-report',
            'expectedVersion': 0,
            'clientRequestId': 'canonical-block-test',
          }),
          throwsA(
            isA<SosException>().having(
              (e) => e.code,
              'code',
              'SOS_WRITES_DISABLED',
            ),
          ),
        );
        expect(store.touches, 0);
        auth.close();
      },
    );
  }

  test(
    'Writer preflight is one exact control GET, no business or gate writes',
    () async {
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(r.method, 'GET');
        expect(
          r.url.toString(),
          'https://firestore.googleapis.com/v1/${ProductionWritePolicy.gate}',
        );
        expect(r.body, isEmpty);
        return http.Response(
          jsonEncode({
            'name': ProductionWritePolicy.gate,
            'fields': {
              'schemaVersion': {'integerValue': '1'},
              'enabled': {'booleanValue': false},
              'writerServiceAccount': {
                'stringValue': ProductionWritePolicy.writer,
              },
              'runtimeServiceAccount': {
                'stringValue': ProductionWritePolicy.runtime,
              },
            },
          }),
          200,
        );
      });
      await verifyProductionWriterAccess(
        client,
        project: project,
        database: '(default)',
      );
      expect(calls, 1);
      client.close();
    },
  );
  for (final change in [
    {'project': 'hucares-staging', 'database': '(default)'},
    {'project': project, 'database': 'other'},
  ]) {
    test('reject changed scope before network $change', () async {
      final client = MockClient((_) async => throw StateError('must not send'));
      await expectLater(
        verifyProductionWriterAccess(
          client,
          project: change['project']!,
          database: change['database']!,
        ),
        throwsA(
          isA<DeploymentFailure>().having(
            (e) => e.code,
            'code',
            'DEPLOYMENT_WRITER_PREFLIGHT_SCOPE_REJECTED',
          ),
        ),
      );
      client.close();
    });
  }
  for (final response in [
    http.Response('upstream credentials must not be echoed', 403),
    http.Response('{}', 200),
    http.Response('not json', 200),
    http.Response(
      '{"name":"projects/hucares-staging/databases/(default)"}',
      200,
    ),
  ]) {
    test(
      'fail closed and redact upstream ${response.statusCode}/${response.body.length}',
      () async {
        final client = MockClient((_) async => response);
        await expectLater(
          verifyProductionWriterAccess(
            client,
            project: project,
            database: '(default)',
          ),
          throwsA(
            isA<DeploymentFailure>().having(
              (e) => e.code,
              'code',
              'DEPLOYMENT_WRITER_PREFLIGHT_FAILED',
            ),
          ),
        );
        client.close();
      },
    );
  }
}

class NoCanonicalStore implements SosEventStore {
  int touches = 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    touches++;
    throw StateError('disabled canonical write must not access storage');
  }
}
