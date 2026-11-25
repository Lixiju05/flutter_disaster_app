import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_queries.dart';

Future<void> main(List<String> args) async {
  FirestoreIdentityClient? reader;
  try {
    final options = <String, String>{};
    for (var i = 0; i < args.length; i += 2) {
      if (i + 1 >= args.length ||
          !{
            '--project',
            '--database',
            '--reader-adc',
            '--validate-only',
            '--scope',
          }.contains(args[i]) ||
          options.containsKey(args[i])) {
        throw const StagingFailure('STAGING_QUERY_ARGUMENT_REJECTED');
      }
      options[args[i]] = args[i + 1];
    }
    final path = options['--reader-adc'];
    if (!{'all', 'remaining'}.contains(options['--scope'] ?? 'all')) {
      throw const StagingFailure('STAGING_QUERY_ARGUMENT_REJECTED');
    }
    if (options['--project'] != StagingConfig.project ||
        (options['--database'] ?? '(default)') != StagingConfig.database ||
        path == null ||
        !p.isAbsolute(path)) {
      throw const StagingFailure('STAGING_QUERY_CONFIGURATION_REJECTED');
    }
    Map<String, dynamic> raw;
    try {
      final decoded = jsonDecode(File(path).readAsStringSync());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException();
      }
      raw = decoded;
    } on FileSystemException {
      throw const StagingFailure('STAGING_QUERY_ADC_UNREADABLE');
    } on FormatException {
      throw const StagingFailure('STAGING_QUERY_ADC_JSON_INVALID');
    }
    StagingConfig.validateCredential(raw, StagingConfig.reader);
    if (options.containsKey('--validate-only')) {
      if (options['--validate-only'] != 'true') {
        throw const StagingFailure('STAGING_QUERY_ARGUMENT_REJECTED');
      }
      stdout.writeln(
        jsonEncode({
          'status': 'reader_configuration_validated',
          'project': StagingConfig.project,
          'database': StagingConfig.database,
          'networkRequests': 0,
        }),
      );
      return;
    }
    final snapshot = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    (snapshot['source_credentials'] as Map)['quota_project_id'] =
        StagingConfig.project;
    final guard = StagingQueryTransport(http.Client());
    final factory = FirestoreClientFactory(
      environment: {
        'FIRESTORE_PROJECT_ID': StagingConfig.project,
        'FIRESTORE_DATABASE_ID': StagingConfig.database,
        'FIRESTORE_WRITER_ENABLED': 'false',
        'FIRESTORE_READER_SERVICE_ACCOUNT': StagingConfig.reader,
        'FIRESTORE_READER_ADC_FILE': path,
      },
      projectId: StagingConfig.project,
      databaseId: StagingConfig.database,
      credentialLoader: (candidate) async {
        if (candidate != path) {
          throw const StagingFailure('STAGING_ADC_PATH_REJECTED');
        }
        return snapshot;
      },
      resourceTransportFactory: () => guard,
    );
    reader = await factory.createReader();
    final report = await StagingQueries(
      reader,
      guard,
    ).run(remainingOnly: options['--scope'] == 'remaining');
    stdout.writeln(
      jsonEncode({
        ...report,
        'source': 'live_firestore',
        'identity': 'validated_staging_reader',
      }),
    );
    if (report['status'] == 'queries_checked_with_issues') exitCode = 2;
  } catch (e) {
    final code = e is StagingFailure
        ? e.code
        : e is FirestoreAuthException
        ? e.code
        : 'STAGING_QUERY_CHECK_FAILED';
    stderr.writeln(
      jsonEncode({
        'status': 'failed',
        'code': code,
        'cloudSuccessClaimed': false,
      }),
    );
    exitCode = 1;
  } finally {
    reader?.close();
  }
}
