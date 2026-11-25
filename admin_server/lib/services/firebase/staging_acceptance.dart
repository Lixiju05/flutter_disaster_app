import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'firestore_client_factory.dart';

class StagingFailure implements Exception {
  final String code;
  const StagingFailure(this.code);
  @override
  String toString() => code;
}

/// This is an acceptance capability, not a production bootstrap or fallback.
class StagingConfig {
  static const project = 'hucares-staging', database = '(default)';
  static const db = 'projects/$project/databases/$database';
  static const reader = 'hucares-test-reader@$project.iam.gserviceaccount.com';
  static const writer = 'hucares-test-writer@$project.iam.gserviceaccount.com';
  final Map<String, String> env;
  final Map<String, dynamic> readerCredentials, writerCredentials;
  StagingConfig._(this.env, this.readerCredentials, this.writerCredentials);
  static void validateCredential(Map<String, dynamic> raw, String target) {
    final source = raw['source_credentials'];
    if (!{reader, writer}.contains(target) ||
        raw['type'] != 'impersonated_service_account' ||
        raw.containsKey('private_key') ||
        raw['service_account_impersonation_url'] !=
            'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/$target:generateAccessToken' ||
        (raw['delegates'] != null &&
            (raw['delegates'] is! List ||
                (raw['delegates'] as List).isNotEmpty)) ||
        (raw['quota_project_id'] != null &&
            raw['quota_project_id'] != project) ||
        source is! Map ||
        source['type'] != 'authorized_user' ||
        source.containsKey('private_key') ||
        source.containsKey('source_credentials') ||
        source.containsKey('service_account_impersonation_url') ||
        (source['quota_project_id'] != null &&
            source['quota_project_id'] != project) ||
        [
          'client_id',
          'client_secret',
          'refresh_token',
        ].any((k) => source[k] is! String || (source[k] as String).isEmpty)) {
      throw const StagingFailure('STAGING_CREDENTIAL_TARGET_REJECTED');
    }
  }

  static StagingConfig load(
    Map<String, String> env, {
    Map<String, dynamic> Function(String)? loader,
  }) {
    if (env['STAGING_APPROVED_PROJECT'] != project ||
        env['STAGING_DATABASE_ID'] != database ||
        env['STAGING_READER_SERVICE_ACCOUNT'] != reader ||
        env['STAGING_WRITER_SERVICE_ACCOUNT'] != writer ||
        (env.containsKey('FIRESTORE_READER_SERVICE_ACCOUNT') &&
            env['FIRESTORE_READER_SERVICE_ACCOUNT'] != reader) ||
        (env.containsKey('FIRESTORE_WRITER_SERVICE_ACCOUNT') &&
            env['FIRESTORE_WRITER_SERVICE_ACCOUNT'] != writer) ||
        [
          'FIREBASE_PROJECT_ID',
          'FIRESTORE_PROJECT_ID',
          'FIREBASE_ADMIN_PROJECT_ID',
          'SOS_FIREBASE_PROJECT_ID',
        ].any((k) => env.containsKey(k) && env[k] != project) ||
        [
          'FIREBASE_DATABASE_ID',
          'FIRESTORE_DATABASE_ID',
          'SOS_FIREBASE_DATABASE_ID',
        ].any((k) => env.containsKey(k) && env[k] != database) ||
        (env['FIREBASE_READ_ONLY'] ?? 'true') != 'true' ||
        (env['NOTIFICATIONS_ENABLED'] ?? 'false') != 'false' ||
        env.containsKey('FIRESTORE_EMULATOR_HOST') ||
        env.containsKey('FIREBASE_AUTH_EMULATOR_HOST')) {
      throw const StagingFailure('STAGING_CONFIGURATION_REJECTED');
    }
    Map<String, dynamic> read(String key, String target) {
      final path = env[key];
      if (path == null || !p.isAbsolute(path) || path.contains('\x00')) {
        throw const StagingFailure('STAGING_ADC_PATH_REQUIRED');
      }
      Map<String, dynamic> raw;
      try {
        raw =
            (loader ??
            ((path) =>
                jsonDecode(File(path).readAsStringSync())
                    as Map<String, dynamic>))(path);
      } catch (_) {
        throw const StagingFailure('STAGING_ADC_UNREADABLE');
      }
      validateCredential(raw, target);
      // Snapshot both files before any client creation/token refresh.
      final snapshot = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      // Keep the OAuth/IAM quota project pinned without rewriting ADC files.
      (snapshot['source_credentials'] as Map)['quota_project_id'] = project;
      return snapshot;
    }

    final r = read('STAGING_READER_ADC', reader),
        w = read('STAGING_WRITER_ADC', writer);
    if (env['STAGING_READER_ADC'] == env['STAGING_WRITER_ADC']) {
      throw const StagingFailure('STAGING_IDENTITIES_MIXED');
    }
    return StagingConfig._(Map.unmodifiable(env), r, w);
  }

  String get credentialBinding => sha256
      .convert(utf8.encode(jsonEncode([readerCredentials, writerCredentials])))
      .toString();
  FirestoreClientFactory factory() => FirestoreClientFactory(
    environment: {
      'STAGING_APPROVED_PROJECT': project,
      'FIRESTORE_PROJECT_ID': project,
      'FIRESTORE_DATABASE_ID': database,
      'FIRESTORE_READER_SERVICE_ACCOUNT': reader,
      'FIRESTORE_WRITER_SERVICE_ACCOUNT': writer,
      'FIRESTORE_WRITER_ENABLED': 'true',
      'FIRESTORE_READER_ADC_FILE': env['STAGING_READER_ADC']!,
      'FIRESTORE_WRITER_SOURCE_ADC': env['STAGING_WRITER_ADC']!,
    },
    projectId: project,
    databaseId: database,
    credentialLoader: (path) async => path == env['STAGING_READER_ADC']
        ? readerCredentials
        : path == env['STAGING_WRITER_ADC']
        ? writerCredentials
        : throw const StagingFailure('STAGING_ADC_PATH_REJECTED'),
  );
  String require(String key) {
    final value = env[key];
    if (value == null || value.isEmpty) {
      throw const StagingFailure('STAGING_REQUIRED_SETTING_MISSING');
    }
    return value;
  }

  void preflight(String path) {
    try {
      final report = jsonDecode(File(path).readAsStringSync()) as Map;
      final checked = DateTime.parse(report['checkedAt'] as String).toUtc();
      if (report['project'] != project ||
          report['database'] != database ||
          report['reader'] != reader ||
          report['writer'] != writer ||
          [
            'iamChecked',
            'apisChecked',
            'indexesChecked',
            'authEmailPasswordEnabled',
          ].any((k) => report[k] != true) ||
          (env.containsKey('STAGING_AUTH_API_KEY') &&
              (report['authApiKeyProjectVerified'] != true ||
                  report['authApiKeySha256'] !=
                      sha256
                          .convert(utf8.encode(env['STAGING_AUTH_API_KEY']!))
                          .toString())) ||
          DateTime.now().toUtc().difference(checked) >
              const Duration(hours: 1) ||
          checked.isAfter(
            DateTime.now().toUtc().add(const Duration(minutes: 1)),
          )) {
        throw const FormatException();
      }
    } catch (_) {
      throw const StagingFailure('STAGING_PREFLIGHT_REQUIRED');
    }
  }
}

class StagingManifest {
  final String runId;
  final Map<String, String> created;
  String state;
  StagingManifest._(this.runId, this.created, this.state);
  factory StagingManifest.fresh() => StagingManifest._(
    'hucares_staging_${List.generate(16, (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}',
    {},
    'planned',
  );
  String get event => '$runId-sos';
  String get item => '$runId-item';
  String get request => '$runId-request';
  Set<String> get paths => {
    'sos_events/$event',
    for (final op in ['sos-start', 'sos-complete', 'sos-conflict'])
      'sos_events/$event/actions/$runId-$op',
    'supply_items/$item',
    'supply_requests/$request',
    'supply_request_handling/$request',
    for (final op in [
      'request-create',
      'handling-start',
      'handling-complete',
      'handling-conflict',
      'intake',
      'issue',
      'reader-denial',
    ])
      'supply_operations/$runId-$op',
  };
  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'project': StagingConfig.project,
    'database': StagingConfig.database,
    'runId': runId,
    'state': state,
    'created': created,
  };
  factory StagingManifest.fromJson(Map raw) {
    if (raw['schemaVersion'] != 1 ||
        raw['project'] != StagingConfig.project ||
        raw['database'] != StagingConfig.database ||
        raw['runId'] is! String ||
        !RegExp(r'^hucares_staging_[a-f0-9]{32}$').hasMatch(raw['runId']) ||
        raw['created'] is! Map ||
        !{
          'planned',
          'running',
          'passed',
          'failed',
          'cleaned',
        }.contains(raw['state'])) {
      throw const StagingFailure('STAGING_MANIFEST_REJECTED');
    }
    final result = StagingManifest._(
      raw['runId'] as String,
      {},
      raw['state'] as String,
    );
    for (final entry in (raw['created'] as Map).entries) {
      if (!result.paths.contains(entry.key) ||
          entry.value is! String ||
          DateTime.tryParse(entry.value as String) == null) {
        throw const StagingFailure('STAGING_MANIFEST_REJECTED');
      }
      result.created[entry.key as String] = entry.value as String;
    }
    return result;
  }
  void save(String path) {
    if (!p.isAbsolute(path) || !path.endsWith('.json')) {
      throw const StagingFailure('STAGING_MANIFEST_PATH_REQUIRED');
    }
    File(path).writeAsStringSync('${jsonEncode(toJson())}\n', flush: true);
  }
}

/// All Firestore IO passes this second, data-level capability boundary.
class StagingTransport extends http.BaseClient {
  final http.Client inner;
  final StagingManifest manifest;
  final Set<String> sharedReads;
  final bool cleanup;
  final bool rulesProbe;
  int requests = 0, writes = 0;
  StagingTransport(
    this.inner,
    this.manifest, {
    this.sharedReads = const {},
    this.cleanup = false,
    this.rulesProbe = false,
  });
  bool own(String name) => manifest.paths.any(
    (path) => name == '${StagingConfig.db}/documents/$path',
  );
  void validate(http.BaseRequest r) {
    final uri = r.url, prefix = '/v1/${StagingConfig.db}';
    if (uri.scheme != 'https' ||
        uri.host != 'firestore.googleapis.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !uri.path.startsWith(prefix) ||
        uri.pathSegments.any(
          (s) => s == '.' || s == '..' || s.contains('/') || s.contains('\\'),
        ) ||
        requests >= 250) {
      throw const StagingFailure('STAGING_RESOURCE_REJECTED');
    }
    if (r.method == 'GET') {
      final path = uri.path;
      if (path != prefix &&
          !own(path.substring(4)) &&
          !sharedReads.any((p) => path == '$prefix/documents/$p')) {
        throw const StagingFailure('STAGING_DOCUMENT_REJECTED');
      }
    } else if (r.method == 'PATCH' &&
        r is http.Request &&
        rulesProbe &&
        own(uri.path.substring(4))) {
      final field = uri.queryParameters['updateMask.fieldPaths'];
      final allowed = {
        'sos_events/${manifest.event}': 'handling.status',
        'supply_request_handling/${manifest.request}': 'status',
        'supply_items/${manifest.item}': 'inventoryQty',
      };
      final path = uri.path.substring('$prefix/documents/'.length);
      if (allowed[path] != field ||
          writes >= 3 ||
          uri.queryParametersAll.length != 1 ||
          uri.queryParametersAll['updateMask.fieldPaths']?.length != 1) {
        throw const StagingFailure('STAGING_RULES_PROBE_REJECTED');
      }
      writes++;
    } else if (r.method == 'POST' && r is http.Request && !rulesProbe) {
      final body = jsonDecode(r.body) as Map;
      if (uri.path == '$prefix/documents:batchGet') {
        final docs = body['documents'];
        if (docs is! List ||
            docs.isEmpty ||
            docs.length > 16 ||
            docs.any(
              (d) =>
                  d is! String ||
                  (!own(d) &&
                      !sharedReads.any(
                        (p) => d == '${StagingConfig.db}/documents/$p',
                      )),
            )) {
          throw const StagingFailure('STAGING_DOCUMENT_REJECTED');
        }
      } else if (uri.path == '$prefix/documents:commit') {
        final batch = body['writes'];
        if (batch is! List ||
            batch.isEmpty ||
            batch.length > 16 ||
            writes + batch.length > 80) {
          throw const StagingFailure('STAGING_WRITE_LIMIT');
        }
        for (final write in batch) {
          if (write is! Map) {
            throw const StagingFailure('STAGING_WRITE_REJECTED');
          }
          final name =
              write['delete'] ??
              (write['update'] is Map
                  ? (write['update'] as Map)['name']
                  : null);
          if (name is! String ||
              !own(name) ||
              (write.containsKey('delete') && !cleanup) ||
              (cleanup &&
                  (!write.containsKey('delete') ||
                      !manifest.created.containsKey(
                        name.substring('${StagingConfig.db}/documents/'.length),
                      ) ||
                      (write['currentDocument'] as Map?)?['updateTime'] !=
                          manifest.created[name.substring(
                            '${StagingConfig.db}/documents/'.length,
                          )]))) {
            throw const StagingFailure('STAGING_WRITE_REJECTED');
          }
        }
        writes += batch.length;
      } else if (!{
        '$prefix/documents:beginTransaction',
        '$prefix/documents:rollback',
      }.contains(uri.path)) {
        throw const StagingFailure('STAGING_OPERATION_REJECTED');
      }
    } else {
      throw const StagingFailure('STAGING_OPERATION_REJECTED');
    }
    requests++;
    r.followRedirects = false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    validate(request);
    return inner.send(request).timeout(const Duration(seconds: 20));
  }

  @override
  void close() => inner.close();
}

Uri stagingUri(String suffix) =>
    Uri.https('firestore.googleapis.com', '/v1/${StagingConfig.db}$suffix');
Future<Map<String, dynamic>?> stagingGet(
  http.Client client,
  String path, {
  List<String>? mask,
}) async {
  final r = await client
      .get(
        stagingUri('/documents/$path').replace(
          queryParameters: mask == null ? null : {'mask.fieldPaths': mask},
        ),
      )
      .timeout(const Duration(seconds: 20));
  if (r.statusCode == 404) return null;
  if (r.statusCode != 200) throw const StagingFailure('STAGING_READ_FAILED');
  final data = jsonDecode(r.body);
  if (data is! Map<String, dynamic> ||
      data['name'] != '${StagingConfig.db}/documents/$path' ||
      data['updateTime'] is! String) {
    throw const StagingFailure('STAGING_RESPONSE_INVALID');
  }
  return data;
}
