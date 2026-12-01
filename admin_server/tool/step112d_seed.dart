import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_ui_acceptance.dart';
import 'package:admin_server/services/firebase/staging_v2_scope.dart';

Future<void> main() async {
  final f = File('docs/step112d_approved_manifest.json');
  final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
  StagingUiAcceptance.validate(m);
  if (Platform.environment['STEP112D_APPROVED_RUN'] != m['runId'])
    throw StateError('EXACT_D_RUN_REQUIRED');
  if (m.containsKey('seedResult'))
    throw StateError('D_SEED_PRESERVED_ALREADY_EXECUTED');
  final cfg = StagingConfig.load(Platform.environment);
  cfg.preflight(Platform.environment['STAGING_PREFLIGHT_FILE'] ?? '');
  final reader = await cfg.factory().createReader();
  http.Client? writer;
  try {
    final seed = m['seedDocuments'] as Map;
    for (final p in seed.keys) {
      final r = await reader.get(stagingUri('/documents/$p'));
      if (r.statusCode != 404)
        throw StateError(
          r.statusCode == 200
              ? 'D_TARGET_EXISTS_NO_OVERWRITE'
              : 'D_PRECHECK_FAILED',
        );
    }
    writer = StagingV2Transport(
      await cfg.factory().createStagingWriterFromImpersonatedAdc(),
      m,
    );
    final r = await writer.post(
      stagingUri('/documents:commit'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'writes': [
          for (final e in seed.entries)
            {
              'update': {
                'name': '$stagingV2Database/documents/${e.key}',
                'fields': e.value,
              },
              'currentDocument': {'exists': false},
            },
        ],
      }),
    );
    if (r.statusCode != 200)
      throw StateError('D_CREATE_ONLY_SEED_REJECTED_${r.statusCode}');
    m['seedResult'] = {
      'status': 'created',
      'count': seed.length,
      'atUtc': DateTime.now().toUtc().toIso8601String(),
      'createOnly': true,
    };
    await f.writeAsString(
      const JsonEncoder.withIndent('  ').convert(m),
      flush: true,
    );
    print(
      jsonEncode({
        'status': 'D_SEED_CREATED',
        'documents': seed.length,
        'project': 'hucares-staging',
        'database': '(default)',
        'noExistingDocumentUpdated': true,
      }),
    );
  } finally {
    reader.close();
    writer?.close();
  }
}
