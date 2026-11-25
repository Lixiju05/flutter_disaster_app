// One-purpose execution of the 14 documents approved in STEP 8.20.
// No HttpServer, SQLite, Auth accounts, Rules, IAM, indexes or cleanup.
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';

const approved820Hash =
    '08711186b4bbf702c18db50eb3a0e9098c09291253a9eb63d94ac80865679298';
List<Map<String, dynamic>> approved820Documents(String source) {
  final value = jsonDecode(source) as Map;
  final docs = value['documents'];
  if (value['project'] != StagingConfig.project ||
      value['database'] != StagingConfig.database ||
      value['operation'] != 'create_only' ||
      value['maxDocuments'] != 14 ||
      jsonEncode(value['precondition']) != '{"exists":false}' ||
      docs is! List ||
      docs.length != 14 ||
      sha256.convert(utf8.encode(jsonEncode(docs))).toString() !=
          approved820Hash) {
    throw const StagingFailure('STAGING_820_PROPOSAL_CHANGED');
  }
  return docs.map((d) => Map<String, dynamic>.from(d as Map)).toList();
}

Object? canonical820(Object? value) {
  if (value is List) return value.map(canonical820).toList();
  if (value is Map) {
    if (value.length == 1 && value['timestampValue'] is String) {
      return {
        'timestampValue': DateTime.parse(
          value['timestampValue'] as String,
        ).toUtc().toIso8601String(),
      };
    }
    return {
      for (final key in value.keys.cast<String>().toList()..sort())
        key: canonical820(value[key]),
    };
  }
  return value;
}

Future<Map<String, Object?>> createApproved820(
  http.Client reader,
  http.Client writer,
  List<Map<String, dynamic>> docs, {
  required void Function(String) recordState,
}) async {
  // Recheck the immutable payload even when called by a local test/harness.
  if (sha256.convert(utf8.encode(jsonEncode(docs))).toString() !=
      approved820Hash) {
    throw const StagingFailure('STAGING_820_PROPOSAL_CHANGED');
  }
  final expected = {
    for (final d in docs)
      '${StagingConfig.db}/documents/${d['path']}': d['fields'],
  };
  Future<http.Response> rpc(
    http.Client client,
    String method,
    Map<String, Object?> body,
  ) async {
    final req = http.Request('POST', stagingUri('/documents:$method'))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode(body);
    return (await client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 30)));
  }

  Future<List> batch({bool verify = false}) async {
    final r = await rpc(reader, 'batchGet', {
      'documents': expected.keys.toList(),
      if (!verify)
        'mask': {
          'fieldPaths': ['id'],
        },
    });
    if (r.statusCode != 200) {
      throw const StagingFailure('STAGING_820_READER_FAILED');
    }
    final rows = jsonDecode(utf8.decode(r.bodyBytes));
    if (rows is! List || rows.length != 14) {
      throw const StagingFailure('STAGING_820_READER_RESPONSE_INVALID');
    }
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map) {
        throw const StagingFailure('STAGING_820_READER_RESPONSE_INVALID');
      }
      final found = row['found'];
      final name = found is Map ? found['name'] : row['missing'];
      if (name is! String ||
          !expected.containsKey(name) ||
          !seen.add(name) ||
          (row.containsKey('found') == row.containsKey('missing'))) {
        throw const StagingFailure('STAGING_820_READER_RESPONSE_INVALID');
      }
      if (!verify && found != null) {
        throw const StagingFailure('STAGING_820_TARGET_ALREADY_EXISTS');
      }
      if (verify &&
          (found is! Map ||
              jsonEncode(canonical820(found['fields'])) !=
                  jsonEncode(canonical820(expected[name])))) {
        throw const StagingFailure('STAGING_820_READBACK_MISMATCH');
      }
    }
    return rows;
  }

  await batch(); // Every target must be missing before a write is even sent.
  recordState('all_14_missing');
  recordState('commit_submitted');
  http.Response ack;
  try {
    ack = await rpc(writer, 'commit', {
      'writes': [
        for (final entry in expected.entries)
          {
            'update': {'name': entry.key, 'fields': entry.value},
            'currentDocument': {'exists': false},
          },
      ],
    });
  } catch (_) {
    recordState('commit_unconfirmed');
    throw const StagingFailure('STAGING_820_COMMIT_UNCONFIRMED_DO_NOT_RETRY');
  }
  if (ack.statusCode == 409 || ack.statusCode == 412) {
    recordState('atomic_create_rejected');
    throw const StagingFailure('STAGING_820_CREATE_RACE_REJECTED');
  }
  if (ack.statusCode == 401 || ack.statusCode == 403) {
    recordState('permission_rejected');
    throw const StagingFailure('STAGING_820_WRITER_PERMISSION_DENIED');
  }
  if (ack.statusCode != 200) {
    recordState('commit_unconfirmed');
    throw const StagingFailure('STAGING_820_COMMIT_UNCONFIRMED_DO_NOT_RETRY');
  }
  var confirmed = false;
  try {
    final result = jsonDecode(ack.body);
    confirmed =
        result is Map &&
        result['writeResults'] is List &&
        (result['writeResults'] as List).length == 14 &&
        result['commitTime'] is String &&
        DateTime.tryParse(result['commitTime'] as String) != null;
  } catch (_) {
    /* Do not expose raw body or retry uncertain commits. */
  }
  if (!confirmed) {
    recordState('commit_unconfirmed');
    throw const StagingFailure('STAGING_820_COMMIT_UNCONFIRMED_DO_NOT_RETRY');
  }
  recordState('created_14');
  await batch(verify: true);
  recordState('created_and_verified');
  return {
    'status': 'created_and_verified',
    'project': StagingConfig.project,
    'database': StagingConfig.database,
    'createdDocuments': 14,
    'verifiedDocuments': 14,
    'atomicCommit': true,
    'stockQtyAdded': 0,
    'authAccountsCreated': 0,
    'cleanupExecuted': false,
  };
}

Future<void> main(List<String> args) async {
  FirestoreIdentityClient? reader, writer;
  File? ledger;
  var state = 'local_validation';
  try {
    final options = <String, String>{};
    for (var k = 0; k < args.length; k += 2) {
      if (k + 1 >= args.length ||
          !{
            '--approve-project',
            '--database',
            '--reader-adc',
            '--writer-adc',
          }.contains(args[k]) ||
          options.containsKey(args[k])) {
        throw const StagingFailure('STAGING_820_ARGUMENT_REJECTED');
      }
      options[args[k]] = args[k + 1];
    }
    if (options['--approve-project'] != 'hucares-staging' ||
        options['--database'] != '(default)') {
      throw const StagingFailure('STAGING_820_SCOPE_REJECTED');
    }
    final docs = approved820Documents(
      File(
        p.join(
          File.fromUri(Platform.script).parent.parent.path,
          'docs',
          'examples',
          'step8_20_staging_data_proposal.json',
        ),
      ).readAsStringSync(),
    );
    final config = StagingConfig.load({
      'STAGING_APPROVED_PROJECT': StagingConfig.project,
      'STAGING_DATABASE_ID': StagingConfig.database,
      'STAGING_READER_SERVICE_ACCOUNT': StagingConfig.reader,
      'STAGING_WRITER_SERVICE_ACCOUNT': StagingConfig.writer,
      'STAGING_READER_ADC': options['--reader-adc'] ?? '',
      'STAGING_WRITER_ADC': options['--writer-adc'] ?? '',
    }); // Both explicit ADC identities validated before token refresh/network.
    ledger = File(
      p.join(
        Directory.systemTemp.createTempSync('hucares-stage820-').path,
        'create_receipt.json',
      ),
    );
    void record(String next) {
      state = next;
      ledger!.writeAsStringSync(
        jsonEncode({
          'state': state,
          'project': StagingConfig.project,
          'database': StagingConfig.database,
          'proposalHash': approved820Hash,
          'paths': docs.map((d) => d['path']).toList(),
          'maxDocuments': 14,
          'cleanupApproved': false,
        }),
        flush: true,
      );
    }

    record('planned_approved_14');
    reader = await config.factory().createReader();
    writer = await config.factory().createStagingWriterFromImpersonatedAdc();
    final result = await createApproved820(
      reader,
      writer,
      docs,
      recordState: record,
    );
    stdout.writeln(jsonEncode({...result, 'receiptFile': ledger.path}));
  } catch (e) {
    final code = e is StagingFailure
        ? e.code
        : e is FirestoreAuthException
        ? e.code
        : 'STAGING_820_FAILED';
    stderr.writeln(
      jsonEncode({
        'status': 'failed',
        'state': state,
        'code': code,
        'cloudSuccessClaimed': false,
        if (ledger != null) 'receiptFile': ledger.path,
        'automaticRetry': false,
      }),
    );
    exitCode = 1;
  } finally {
    reader?.close();
    writer?.close();
  }
}
