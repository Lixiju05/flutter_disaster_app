import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';

void main() {
  test(
    'container allowlist excludes runtime data, keys, Git and frontend; nonroot AOT entry',
    () {
      final ignore = File('../.dockerignore').readAsStringSync();
      expect(
        ignore
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty && !l.startsWith('#'))
            .first,
        '**',
      );
      for (final forbidden in [
        '!admin_server/data',
        '!test/',
        '!.git/',
        '!build/',
        '!.dart_tool/',
        '!lib/',
      ]) {
        expect(ignore.contains(forbidden), false);
      }
      for (final exclusion in [
        '**/*.pem',
        '**/*.key',
        '**/*.db*',
        '**/*.sqlite*',
        '**/.env*',
        '**/application_default_credentials.json',
      ]) {
        expect(ignore.contains(exclusion), true);
      }
      expect(ignore.contains('**/*token*\n'), false);
      expect(ignore.contains('!admin_server/lib/**/*.dart'), true);
      final docker = File('../deploy/Dockerfile').readAsStringSync();
      expect(docker.contains('USER 65532:65532'), true);
      expect(docker.contains('ENTRYPOINT ["/app/server"]'), true);
      expect(
        docker.contains('compile exe bin/firebase_deployment_server.dart'),
        true,
      );
      expect(docker.contains('COPY .'), false);
    },
  );
  test(
    'Hosting API rewrite precedes SPA and all artifacts are isolated non-deployed drafts',
    () {
      for (final mode in ['staging', 'production-readonly']) {
        final f = jsonDecode(
          File(
            '../deploy/firebase.hosting.$mode.json.example',
          ).readAsStringSync(),
        )['hosting'];
        expect(f['public'], '../.dart_tool/step113/web-$mode');
        expect(f['rewrites'][0]['source'], '/api{,/**}');
        expect(f['rewrites'][0]['run']['pinTag'], true);
        expect(f['rewrites'][1]['destination'], '/index.html');
        expect(f.containsKey('database'), false);
        final yaml = File(
          '../deploy/$mode.env.yaml.example',
        ).readAsStringSync();
        expect(yaml.contains('DEPLOYMENT_SOS_WRITES: "false"'), true);
        expect(yaml.contains('GOOGLE_APPLICATION_CREDENTIALS'), false);
        expect(yaml.contains('SOURCE_ADC'), false);
      }
    },
  );
  test('new composition does not call SQLite or legacy startup', () {
    final s = File('bin/firebase_deployment_server.dart').readAsStringSync();
    for (final token in [
      'DatabaseService',
      'runProductionServer(',
      'api.main(',
      'admin.db',
    ]) {
      expect(s.contains(token), false);
    }
    expect(s.contains('await server.start()'), true);
    expect(s.contains("'status': 'READY'"), true);
  });
}
