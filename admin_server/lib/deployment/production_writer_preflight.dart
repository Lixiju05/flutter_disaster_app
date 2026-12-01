import 'dart:convert';
import 'package:http/http.dart' as http;
import 'deployment_config.dart';
import 'production_write_policy.dart';

/// A fixed control-document GET before the transaction guard is installed.
/// No business document read/write, gate mutation or operator impersonation occurs.
Future<void> verifyProductionWriterAccess(
  http.Client writer, {
  required String project,
  required String database,
}) async {
  if (project != ProductionWritePolicy.project || database != '(default)') {
    throw const DeploymentFailure('DEPLOYMENT_WRITER_PREFLIGHT_SCOPE_REJECTED');
  }
  const name = ProductionWritePolicy.gate;
  try {
    final response = await writer
        .get(Uri.https('firestore.googleapis.com', '/v1/$name'))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 ||
        !_expectedControlDocument(jsonDecode(response.body))) {
      throw const FormatException();
    }
  } catch (_) {
    // Never expose upstream bodies, credentials or redirect destinations.
    throw const DeploymentFailure('DEPLOYMENT_WRITER_PREFLIGHT_FAILED');
  }
}

bool _expectedControlDocument(Object? value) {
  if (value is! Map || value['name'] != ProductionWritePolicy.gate)
    return false;
  final fields = value['fields'];
  return fields is Map &&
      fields['schemaVersion']?['integerValue'] == '1' &&
      fields['enabled']?['booleanValue'] is bool &&
      fields['writerServiceAccount']?['stringValue'] ==
          ProductionWritePolicy.writer &&
      fields['runtimeServiceAccount']?['stringValue'] ==
          ProductionWritePolicy.runtime;
}
