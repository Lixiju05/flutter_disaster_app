import 'dart:convert';
import 'package:http/http.dart' as http;

const stagingV2Database = 'projects/hucares-staging/databases/(default)';

class StagingV2Failure implements Exception {
  final String code;
  const StagingV2Failure(this.code);
  @override
  String toString() => code;
}

/// STEP11.2B only: exact per-document capability, no deletes or wildcard writes.
class StagingV2Transport extends http.BaseClient {
  final http.Client inner;
  final Map<String, dynamic> manifest;
  final bool userIdentity;
  int requests = 0, writes = 0;
  StagingV2Transport(this.inner, this.manifest, {this.userIdentity = false}) {
    if (manifest['schemaVersion'] != 2 ||
        manifest['project'] != 'hucares-staging' ||
        manifest['database'] != '(default)' ||
        manifest['documents'] is! List ||
        (manifest['documents'] as List).length > 200 ||
        (manifest['documents'] as List).any(
          (d) =>
              d is! Map ||
              d['path'] is! String ||
              (d['path'] as String).contains('*') ||
              (d['path'] as String)
                  .split('/')
                  .any((s) => s.isEmpty || s == '.' || s == '..') ||
              (d['path'] as String).split('/').length.isOdd ||
              d['allowedFields'] is! List ||
              (d['allowedFields'] as List).contains('*'),
        )) {
      throw const StagingV2Failure('STAGING_V2_MANIFEST_REJECTED');
    }
  }
  Map entry(String name) {
    const prefix = '${stagingV2Database}/documents/';
    if (!name.startsWith(prefix))
      throw const StagingV2Failure('STAGING_V2_PROJECT_REJECTED');
    final found = (manifest['documents'] as List)
        .where((d) => d['path'] == name.substring(prefix.length))
        .toList();
    if (found.length != 1)
      throw const StagingV2Failure('STAGING_V2_DOCUMENT_REJECTED');
    return found.single as Map;
  }

  void validate(http.BaseRequest r) {
    final u = r.url;
    const prefix = '/v1/${stagingV2Database}/documents';
    if (u.scheme != 'https' ||
        u.host != 'firestore.googleapis.com' ||
        u.port != 443 ||
        u.userInfo.isNotEmpty ||
        u.hasFragment ||
        u.pathSegments.any(
          (s) => s == '.' || s == '..' || s.contains('/') || s.contains('\\'),
        ) ||
        requests >= 2000) {
      throw const StagingV2Failure('STAGING_V2_NETWORK_REJECTED');
    }
    if (r.method == 'GET') {
      final e = entry(u.path.substring(4));
      if (!(e['operations'] as List).contains('get'))
        throw const StagingV2Failure('STAGING_V2_READ_REJECTED');
    } else if (r.method == 'POST' && r is http.Request) {
      final b = jsonDecode(r.body) as Map;
      if (u.path == '$prefix:batchGet') {
        final docs = b['documents'];
        if (docs is! List || docs.isEmpty || docs.length > 100)
          throw const StagingV2Failure('STAGING_V2_READ_REJECTED');
        for (final d in docs) {
          entry(d as String);
        }
      } else if (userIdentity && u.path.endsWith(':runQuery')) {
        final q = b['structuredQuery'];
        final parent = u.path.substring(0, u.path.length - ':runQuery'.length);
        final allowedParents = {
          prefix,
          '$prefix/reporter_handles/${(manifest['identities'] as Map)['residentUid']}',
          for (final d in manifest['documents'] as List)
            if ((d['path'] as String).startsWith('admin_notices/') &&
                (d['path'] as String).split('/').length == 2)
              '$prefix/${d['path']}',
        };
        if (!allowedParents.contains(parent) ||
            q is! Map ||
            q['from'] is! List ||
            (q['from'] as List).length != 1 ||
            !{
              'admin_notice_records',
              'installations',
              'receipts',
            }.contains((q['from'] as List).single['collectionId']) ||
            q['limit'] is! int ||
            (q['limit'] as int) < 1 ||
            (q['limit'] as int) > 201) {
          throw const StagingV2Failure('STAGING_V2_QUERY_REJECTED');
        }
      } else if (u.path == '$prefix:commit') {
        final batch = b['writes'];
        if (batch is! List ||
            batch.isEmpty ||
            batch.length > 100 ||
            writes + batch.length > 500)
          throw const StagingV2Failure('STAGING_V2_WRITE_LIMIT');
        for (final w in batch) {
          if (w is! Map ||
              w['update'] is! Map ||
              w.containsKey('delete') ||
              w.containsKey('transform'))
            throw const StagingV2Failure('STAGING_V2_WRITE_REJECTED');
          final update = w['update'] as Map;
          final e = entry(update['name'] as String);
          final path = e['path'] as String;
          if (!userIdentity &&
              (path.startsWith('admin_notices/') ||
                  path.startsWith('admin_notice_records/') ||
                  path.startsWith('admins/') ||
                  path.startsWith('admin_roles/'))) {
            throw const StagingV2Failure('STAGING_V2_USER_RULES_REQUIRED');
          }
          final pc = w['currentDocument'];
          final creating = pc is Map && pc['exists'] == false;
          if (!(e['operations'] as List).contains(
                creating ? 'create' : 'update',
              ) ||
              (!creating &&
                  (pc is! Map ||
                      !(pc['updateTime'] is String || pc['exists'] == true))))
            throw const StagingV2Failure('STAGING_V2_PRECONDITION_REQUIRED');
          final fields = update['fields'];
          final allowed = !creating && e['allowedUpdateFields'] is List
              ? e['allowedUpdateFields'] as List
              : e['allowedFields'] as List;
          if (fields is! Map || fields.keys.any((f) => !allowed.contains(f)))
            throw const StagingV2Failure('STAGING_V2_FIELD_REJECTED');
          for (final tr in w['updateTransforms'] as List? ?? []) {
            if (tr is! Map ||
                tr['setToServerValue'] != 'REQUEST_TIME' ||
                !allowed.contains((tr['fieldPath'] as String).split('.').first))
              throw const StagingV2Failure('STAGING_V2_FIELD_REJECTED');
          }
          final mask = w['updateMask'];
          if (mask is Map &&
              (mask['fieldPaths'] as List).any(
                (f) => !allowed.contains((f as String).split('.').first),
              ))
            throw const StagingV2Failure('STAGING_V2_FIELD_REJECTED');
        }
        writes += batch.length;
      } else if (!{
        '$prefix:beginTransaction',
        '$prefix:rollback',
      }.contains(u.path)) {
        throw const StagingV2Failure('STAGING_V2_OPERATION_REJECTED');
      }
    } else {
      throw const StagingV2Failure('STAGING_V2_OPERATION_REJECTED');
    }
    requests++;
    r.followRedirects = false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    validate(r);
    return inner.send(r).timeout(const Duration(seconds: 25));
  }

  @override
  void close() => inner.close();
}
