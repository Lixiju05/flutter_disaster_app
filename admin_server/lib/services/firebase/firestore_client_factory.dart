import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:googleapis_auth/auth_io.dart' as auth;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'firebase_connection.dart';

class FirestoreAuthException extends FirebaseConnectionException {
  const FirestoreAuthException(String code) : super(code, 'firestore_auth');
}

typedef FirestoreCredentialLoader =
    Future<Map<String, dynamic>> Function(String path);

/// Shared keyless authentication. Existing Reports/User ADC factories unchanged.
/// File-ADC writers never fall back to reader ADC or implicit metadata discovery.
/// Runtime metadata clients require their own explicit, verified identity mode.
class FirestoreClientFactory {
  final Map<String, String> environment;
  final String projectId;
  final String databaseId;
  final FirestoreCredentialLoader loader;
  final http.Client Function() authTransportFactory;
  final http.Client Function() resourceTransportFactory;
  final Duration timeout;
  final bool writerEnabled;

  FirestoreClientFactory({
    required Map<String, String> environment,
    required this.projectId,
    required this.databaseId,
    FirestoreCredentialLoader? credentialLoader,
    http.Client Function()? authTransportFactory,
    http.Client Function()? resourceTransportFactory,
    this.timeout = const Duration(seconds: 20),
  }) : environment = Map.unmodifiable(environment),
       loader = credentialLoader ?? _load,
       authTransportFactory = authTransportFactory ?? http.Client.new,
       resourceTransportFactory = resourceTransportFactory ?? http.Client.new,
       writerEnabled = _flag(environment['FIRESTORE_WRITER_ENABLED']) {
    if (!RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(projectId) ||
        (databaseId != '(default)' &&
            !RegExp(r'^[a-z][a-z0-9-]{2,61}[a-z0-9]$').hasMatch(databaseId))) {
      throw const FirestoreAuthException('FIRESTORE_AUTH_CONFIGURATION');
    }
    for (final key in ['FIRESTORE_PROJECT_ID', 'FIREBASE_PROJECT_ID']) {
      if (environment.containsKey(key) &&
          environment[key]?.trim() != projectId) {
        throw const FirestoreAuthException('FIRESTORE_AUTH_PROJECT_MISMATCH');
      }
    }
    for (final key in ['FIRESTORE_DATABASE_ID', 'FIREBASE_DATABASE_ID']) {
      if (environment.containsKey(key) &&
          environment[key]?.trim() != databaseId) {
        throw const FirestoreAuthException('FIRESTORE_AUTH_DATABASE_MISMATCH');
      }
    }
    if (writerEnabled) {
      _writerSpec(); // Configuration only; no files or network.
    }
  }

  static bool _flag(String? value) {
    if (value == null || value == 'false') return false;
    if (value == 'true') return true;
    throw const FirestoreAuthException('FIRESTORE_AUTH_CONFIGURATION');
  }

  static Future<Map<String, dynamic>> _load(String path) async {
    try {
      final raw = jsonDecode(await File(path).readAsString());
      if (raw is! Map<String, dynamic>) throw const FormatException();
      return raw;
    } catch (_) {
      throw const FirestoreAuthException(
        'FIRESTORE_CREDENTIAL_SOURCE_UNAVAILABLE',
      );
    }
  }

  String _account(String key) {
    final value = environment[key]?.trim();
    if (value == null ||
        !RegExp(
          '^[a-z][a-z0-9-]{4,28}[a-z0-9]@${RegExp.escape(projectId)}\\.iam\\.gserviceaccount\\.com\$',
        ).hasMatch(value)) {
      throw const FirestoreAuthException('FIRESTORE_SERVICE_ACCOUNT_INVALID');
    }
    return value;
  }

  String _path(String? value) {
    if (value == null ||
        value.isEmpty ||
        !p.isAbsolute(value) ||
        value.contains('\x00')) {
      throw const FirestoreAuthException('FIRESTORE_CREDENTIAL_PATH_REQUIRED');
    }
    return value;
  }

  ({String target, String path}) _writerSpec() {
    if (!writerEnabled) {
      throw const FirestoreAuthException('FIRESTORE_WRITER_DISABLED');
    }
    if (environment['FIRESTORE_PROJECT_ID']?.trim() != projectId ||
        environment['FIRESTORE_DATABASE_ID']?.trim() != databaseId) {
      throw const FirestoreAuthException('FIRESTORE_WRITER_SCOPE_REQUIRED');
    }
    final reader = _account('FIRESTORE_READER_SERVICE_ACCOUNT');
    final writer = _account('FIRESTORE_WRITER_SERVICE_ACCOUNT');
    if (reader == writer || writer.split('@').first.contains('reader')) {
      throw const FirestoreAuthException('FIRESTORE_READER_WRITER_MIXED');
    }
    return (
      target: writer,
      path: _path(environment['FIRESTORE_WRITER_SOURCE_ADC']),
    );
  }

  /// Callable by future modules; no IAM/ADC mutation or key files created.
  Future<FirestoreIdentityClient> createWriter() async {
    final spec = _writerSpec();
    final raw = await _credentials(spec.path);
    // Only explicit user ADC as the caller. Reject keys and impersonated reader
    // credentials instead of extracting/escalating its nested source silently.
    final source = _userSource(raw);
    return _impersonate(source, spec.target, writer: true);
  }

  /// Explicit staging-only capability; createWriter's original ADC contract is
  /// unchanged. Never unwrap a reader ADC or accept an arbitrary target.
  Future<FirestoreIdentityClient>
  createStagingWriterFromImpersonatedAdc() async {
    final spec = _writerSpec();
    if (projectId != 'hucares-staging' ||
        databaseId != '(default)' ||
        environment['STAGING_APPROVED_PROJECT'] != projectId ||
        spec.target !=
            'hucares-test-writer@hucares-staging.iam.gserviceaccount.com' ||
        environment['FIRESTORE_READER_SERVICE_ACCOUNT'] !=
            'hucares-test-reader@hucares-staging.iam.gserviceaccount.com') {
      throw const FirestoreAuthException('STAGING_SCOPE_REJECTED');
    }
    final raw = await _credentials(spec.path);
    if (raw['type'] != 'impersonated_service_account' ||
        raw.containsKey('private_key') ||
        raw['service_account_impersonation_url'] !=
            'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${spec.target}:generateAccessToken' ||
        raw['source_credentials'] is! Map ||
        (raw['quota_project_id'] != null &&
            raw['quota_project_id'] != projectId)) {
      throw const FirestoreAuthException('STAGING_WRITER_IDENTITY_REJECTED');
    }
    return _impersonate(
      _userSource(Map<String, dynamic>.from(raw['source_credentials'] as Map)),
      spec.target,
      writer: true,
    );
  }

  /// A deliberately narrow IAM-negative probe, still authenticated as reader.
  /// Ordinary reader clients retain the unconditional local write rejection.
  Future<FirestoreIdentityClient> createStagingReaderDenialClient() async {
    if (projectId != 'hucares-staging' ||
        databaseId != '(default)' ||
        environment['STAGING_APPROVED_PROJECT'] != projectId ||
        environment['FIRESTORE_READER_SERVICE_ACCOUNT'] !=
            'hucares-test-reader@hucares-staging.iam.gserviceaccount.com') {
      throw const FirestoreAuthException('STAGING_SCOPE_REJECTED');
    }
    final result = await createReader();
    result._resource.stagingDenialProbe = true;
    return result;
  }

  /// Optional common reader. SOS's already-verified legacy reader is not switched.
  Future<FirestoreIdentityClient> createReader() async {
    final target = _account('FIRESTORE_READER_SERVICE_ACCOUNT');
    final configuredWriter = environment['FIRESTORE_WRITER_SERVICE_ACCOUNT']
        ?.trim();
    if (target == configuredWriter) {
      throw const FirestoreAuthException('FIRESTORE_READER_WRITER_MIXED');
    }
    final path = _path(
      environment['FIRESTORE_READER_ADC_FILE'] ??
          environment['GOOGLE_APPLICATION_CREDENTIALS'] ??
          (environment['APPDATA'] == null
              ? null
              : p.join(
                  environment['APPDATA']!,
                  'gcloud',
                  'application_default_credentials.json',
                )),
    );
    final raw = await _credentials(path);
    final uri = Uri.tryParse(
      raw['service_account_impersonation_url'] is String
          ? raw['service_account_impersonation_url'] as String
          : '',
    );
    if (raw['type'] != 'impersonated_service_account' ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'iamcredentials.googleapis.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.join('/') !=
            'v1/projects/-/serviceAccounts/$target:generateAccessToken' ||
        raw['private_key'] != null ||
        raw['source_credentials'] is! Map) {
      throw const FirestoreAuthException('FIRESTORE_READER_IDENTITY_INVALID');
    }
    final source = _userSource(
      Map<String, dynamic>.from(raw['source_credentials'] as Map),
    );
    return _impersonate(source, target, writer: false);
  }

  /// Cloud Run metadata ADC only. Never discovers a local ADC or loads a key.
  Future<FirestoreIdentityClient> createRuntimeReader() =>
      _runtime(writer: false);
  Future<FirestoreIdentityClient> createRuntimeWriter() =>
      _runtime(writer: true);
  Future<FirestoreIdentityClient> _runtime({required bool writer}) async {
    final runtime = _account('FIRESTORE_RUNTIME_SERVICE_ACCOUNT');
    final target = _account(
      writer
          ? 'FIRESTORE_WRITER_SERVICE_ACCOUNT'
          : 'FIRESTORE_READER_SERVICE_ACCOUNT',
    );
    final reader = _account('FIRESTORE_READER_SERVICE_ACCOUNT');
    // Additional rejection only: mirror the existing file-ADC writer guard.
    // A service account named as a reader must never be a runtime writer.
    if (writer && target.split('@').first.contains('reader')) {
      throw const FirestoreAuthException('FIRESTORE_READER_WRITER_MIXED');
    }
    if (environment['DEPLOYMENT_CREDENTIAL_MODE'] != 'metadata' ||
        environment['DEPLOYMENT_CONTAINER'] != 'true' ||
        (environment['K_SERVICE'] ?? '').isEmpty ||
        environment.containsKey('GOOGLE_APPLICATION_CREDENTIALS') ||
        environment.containsKey('GCE_METADATA_HOST') ||
        runtime == target ||
        runtime == reader ||
        target == environment['FIRESTORE_WRITER_SERVICE_ACCOUNT'] && !writer ||
        writer &&
            (target == reader ||
                environment['DEPLOYMENT_WRITER_ENABLED'] != 'true')) {
      throw const FirestoreAuthException('FIRESTORE_RUNTIME_IDENTITY_REJECTED');
    }
    final transport = _RuntimeCredentialTransport(
      authTransportFactory(),
      target,
      timeout,
    );
    final resource = _ResourceTransport(
      resourceTransportFactory(),
      projectId,
      databaseId,
      writer,
      timeout,
      strictBodies: true,
    );
    auth.AuthClient? source, impersonated;
    try {
      Future<String> metadata(String path) async {
        final r = await transport.get(
          Uri.parse('http://metadata.google.internal/computeMetadata/v1/$path'),
          headers: {'Metadata-Flavor': 'Google'},
        );
        if (r.statusCode != 200 ||
            !r.headers.entries.any(
              (h) =>
                  h.key.toLowerCase() == 'metadata-flavor' &&
                  h.value == 'Google',
            ))
          throw const FirestoreAuthException(
            'FIRESTORE_RUNTIME_METADATA_INVALID',
          );
        return r.body.trim();
      }

      if (await metadata('project/project-id') != projectId ||
          await metadata('instance/service-accounts/default/email') != runtime)
        throw const FirestoreAuthException(
          'FIRESTORE_RUNTIME_IDENTITY_MISMATCH',
        );
      source = await auth
          .clientViaMetadataServer(baseClient: transport)
          .timeout(timeout);
      impersonated = await auth
          .clientViaServiceAccountImpersonation(
            sourceClient: source,
            targetServiceAccount: target,
            targetScopes: ['https://www.googleapis.com/auth/datastore'],
            lifetime: const Duration(hours: 1),
            baseClient: resource,
          )
          .timeout(timeout);
      return FirestoreIdentityClient._(
        impersonated,
        source,
        transport,
        resource,
        projectId,
        databaseId,
        target,
        writer,
      );
    } catch (error) {
      impersonated?.close();
      source?.close();
      transport.close();
      resource.close();
      throw _redact(error);
    }
  }

  Map<String, dynamic> _userSource(Map<String, dynamic> raw) {
    if (raw['type'] != 'authorized_user' ||
        raw.containsKey('private_key') ||
        raw.containsKey('service_account_impersonation_url') ||
        raw.containsKey('source_credentials')) {
      throw const FirestoreAuthException('FIRESTORE_SOURCE_IDENTITY_FORBIDDEN');
    }
    for (final k in ['client_id', 'client_secret', 'refresh_token']) {
      if (raw[k] is! String || (raw[k] as String).isEmpty) {
        throw const FirestoreAuthException(
          'FIRESTORE_SOURCE_CREDENTIALS_INVALID',
        );
      }
    }
    if (raw['quota_project_id'] != null &&
        raw['quota_project_id'] != projectId) {
      throw const FirestoreAuthException('FIRESTORE_AUTH_PROJECT_MISMATCH');
    }
    return raw;
  }

  Future<Map<String, dynamic>> _credentials(String path) async {
    try {
      return await loader(path);
    } catch (error) {
      throw _redact(error);
    }
  }

  Future<FirestoreIdentityClient> _impersonate(
    Map<String, dynamic> raw,
    String target, {
    required bool writer,
  }) async {
    final transport = _CredentialTransport(
      authTransportFactory(),
      target,
      timeout,
    );
    final resource = _ResourceTransport(
      resourceTransportFactory(),
      projectId,
      databaseId,
      writer,
      timeout,
    );
    auth.AuthClient? source;
    auth.AuthClient? impersonated;
    try {
      source = await auth
          .clientViaRefreshToken(
            auth.ClientId(
              raw['client_id'] as String,
              raw['client_secret'] as String,
            ),
            raw['refresh_token'] as String,
            ['https://www.googleapis.com/auth/cloud-platform'],
            baseClient: transport,
            quotaProject: raw['quota_project_id'] as String?,
          )
          .timeout(timeout);
      impersonated = await auth
          .clientViaServiceAccountImpersonation(
            sourceClient: source,
            targetServiceAccount: target,
            targetScopes: ['https://www.googleapis.com/auth/datastore'],
            lifetime: const Duration(hours: 1),
            baseClient: resource,
          )
          .timeout(timeout);
      return FirestoreIdentityClient._(
        impersonated,
        source,
        transport,
        resource,
        projectId,
        databaseId,
        target,
        writer,
      );
    } catch (error) {
      impersonated?.close();
      source?.close();
      transport.close();
      resource.close();
      throw _redact(error);
    }
  }
}

FirestoreAuthException _redact(Object error) {
  if (error is FirestoreAuthException) return error;
  if (error is TimeoutException) {
    return const FirestoreAuthException('FIRESTORE_AUTH_TIMEOUT');
  }
  if (error is auth.ServerRequestFailedException && error.statusCode == 403) {
    return const FirestoreAuthException('FIRESTORE_IMPERSONATION_DENIED');
  }
  if (error is SocketException || error is http.ClientException) {
    return const FirestoreAuthException('FIRESTORE_AUTH_NETWORK_ERROR');
  }
  return const FirestoreAuthException('FIRESTORE_AUTH_FAILED');
}

class FirestoreIdentityClient extends http.BaseClient {
  final auth.AuthClient _client;
  final auth.AuthClient _source;
  final http.Client _credentials;
  final _ResourceTransport _resource;
  final String projectId, databaseId, serviceAccount;
  final bool writer;
  bool _closed = false;
  FirestoreIdentityClient._(
    this._client,
    this._source,
    this._credentials,
    this._resource,
    this.projectId,
    this.databaseId,
    this.serviceAccount,
    this.writer,
  );
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed) throw const FirestoreAuthException('FIRESTORE_CLIENT_CLOSED');
    _resource.validate(request); // Reject bad destination before token refresh.
    try {
      return await _client.send(request);
    } catch (error) {
      throw _redact(error);
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _client.close();
    _source.close();
    _credentials.close();
    _resource.close();
  }
}

class _CredentialTransport extends http.BaseClient {
  final http.Client inner;
  final String target;
  final Duration timeout;
  _CredentialTransport(this.inner, this.target, this.timeout);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final uri = request.url;
    final token = uri.host == 'oauth2.googleapis.com' && uri.path == '/token';
    final iam =
        uri.host == 'iamcredentials.googleapis.com' &&
        uri.pathSegments.join('/') ==
            'v1/projects/-/serviceAccounts/$target:generateAccessToken';
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        request.method != 'POST' ||
        (!token && !iam)) {
      throw const FirestoreAuthException('FIRESTORE_AUTH_DESTINATION_REJECTED');
    }
    request.followRedirects = false;
    return inner.send(request).timeout(timeout);
  }

  @override
  void close() => inner.close();
}

class _ResourceTransport extends http.BaseClient {
  bool stagingDenialProbe = false;
  final http.Client inner;
  final String project, database;
  final bool writer;
  final bool strictBodies;
  final Duration timeout;
  _ResourceTransport(
    this.inner,
    this.project,
    this.database,
    this.writer,
    this.timeout, {
    this.strictBodies = false,
  });
  void validate(http.BaseRequest request) {
    final uri = request.url;
    final databasePath = '/v1/projects/$project/databases/$database';
    final prefix = '$databasePath/documents';
    // Database metadata is a read-only preflight operation, not a document RPC.
    final metadataRead =
        request.method == 'GET' && uri.path == databasePath && !uri.hasQuery;
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.host != 'firestore.googleapis.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.pathSegments.any(
          (s) => s == '.' || s == '..' || s.contains('/') || s.contains('\\'),
        ) ||
        !const ['GET', 'POST', 'PATCH', 'DELETE'].contains(request.method) ||
        !(metadataRead ||
            uri.path == prefix ||
            uri.path.startsWith('$prefix/') ||
            uri.path.startsWith('$prefix:'))) {
      throw const FirestoreAuthException('FIRESTORE_RESOURCE_SCOPE_REJECTED');
    }
    if (strictBodies &&
        writer &&
        !(request.method == 'GET' ||
            request.method == 'POST' &&
                {
                  ':runQuery',
                  ':batchGet',
                  ':runAggregationQuery',
                  ':beginTransaction',
                  ':commit',
                  ':rollback',
                }.any(uri.path.endsWith)))
      throw const FirestoreAuthException(
        'FIRESTORE_RUNTIME_WRITE_RPC_REJECTED',
      );
    if (strictBodies && request.method == 'POST') {
      if (request is! http.Request)
        throw const FirestoreAuthException('FIRESTORE_RESOURCE_BODY_REJECTED');
      try {
        final body = jsonDecode(request.body);
        void resources(Object? value) {
          if (value is Map) {
            for (final e in value.entries) {
              if (e.key == 'referenceValue' &&
                  (e.value is! String ||
                      !(e.value as String).startsWith(
                        'projects/$project/databases/$database/documents/',
                      )))
                throw const FormatException();
              if (e.key == 'documents' &&
                  (e.value is! List ||
                      (e.value as List).any(
                        (v) =>
                            v is! String ||
                            !v.startsWith(
                              'projects/$project/databases/$database/documents/',
                            ),
                      )))
                throw const FormatException();
              resources(e.value);
            }
          } else if (value is List) {
            for (final v in value) {
              resources(v);
            }
          }
        }

        resources(body);
        if (writer && uri.path.endsWith(':commit')) {
          final writes = (body as Map)['writes'];
          if (writes is! List || writes.isEmpty || writes.length > 100)
            throw const FormatException();
          for (final w in writes) {
            if (w is! Map ||
                w['update'] is! Map ||
                w.containsKey('delete') ||
                w.containsKey('transform'))
              throw const FormatException();
            final name = w['update']['name'];
            final start = 'projects/$project/databases/$database/documents/';
            if (name is! String || !name.startsWith(start))
              throw const FormatException();
            final path = name.substring(start.length).split('/');
            if (path.any((s) => s.isEmpty || s == '.' || s == '..') ||
                !(path.length == 2 &&
                        {
                          'sos_events',
                          'supply_items',
                          'supply_request_handling',
                          'supply_request_issues',
                          'supply_pledge_receipts',
                          'supply_operations',
                          'health_report_handling',
                          'health_report_operations',
                          'mesh_report_handling',
                          'mesh_report_operations',
                        }.contains(path.first) ||
                    path.length == 4 &&
                        path.first == 'sos_events' &&
                        path[2] == 'actions'))
              throw const FormatException();
          }
        }
      } catch (_) {
        throw const FirestoreAuthException('FIRESTORE_RESOURCE_BODY_REJECTED');
      }
    }
    final read =
        request.method == 'GET' ||
        (request.method == 'POST' &&
            (uri.path.endsWith(':runQuery') ||
                uri.path.endsWith(':batchGet') ||
                uri.path.endsWith(':runAggregationQuery')));
    var denial = false;
    if (stagingDenialProbe &&
        !writer &&
        project == 'hucares-staging' &&
        database == '(default)' &&
        request is http.Request &&
        request.method == 'POST' &&
        uri.path == '$prefix:commit') {
      try {
        final body = jsonDecode(request.body) as Map;
        final writes = body['writes'] as List;
        final write = writes.single as Map, update = write['update'] as Map;
        final match = RegExp(
          r'^projects/hucares-staging/databases/\(default\)/documents/supply_operations/(hucares_staging_[a-f0-9]{32})-reader-denial$',
        ).firstMatch(update['name'] as String);
        denial =
            body.length == 1 &&
            write.length == 2 &&
            update.length == 2 &&
            match != null &&
            jsonEncode(write['currentDocument']) == '{"exists":false}' &&
            jsonEncode(update['fields']) ==
                jsonEncode({
                  'stagingRunId': {'stringValue': match.group(1)},
                });
      } catch (_) {
        /* Fail closed. */
      }
    }
    if (!writer && !read && !denial) {
      throw const FirestoreAuthException('FIRESTORE_READER_WRITE_REJECTED');
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (strictBodies && request.method == 'POST' && request is! http.Request) {
      if (request.contentLength == null || request.contentLength! > 65536)
        throw const FirestoreAuthException('FIRESTORE_RESOURCE_BODY_REJECTED');
      final data = await request.finalize().toBytes().timeout(timeout);
      if (data.length > 65536)
        throw const FirestoreAuthException('FIRESTORE_RESOURCE_BODY_REJECTED');
      request = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = data;
    }
    // Auth clients may clone a Request into a streamed request. Reconstruct only
    // the tiny, already validated negative probe before the second validation.
    if (stagingDenialProbe &&
        request is! http.Request &&
        request.method == 'POST' &&
        request.url.path.endsWith(':commit')) {
      if (request.contentLength == null || request.contentLength! > 4096) {
        throw const FirestoreAuthException('FIRESTORE_READER_WRITE_REJECTED');
      }
      final bytes = await request.finalize().toBytes().timeout(timeout);
      if (bytes.length > 4096) {
        throw const FirestoreAuthException('FIRESTORE_READER_WRITE_REJECTED');
      }
      request = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = bytes;
    }
    validate(request);
    request.followRedirects = false;
    return inner.send(request).timeout(timeout);
  }

  @override
  void close() => inner.close();
}

/// Fixed metadata endpoints and one exact impersonation target; no redirects.
class _RuntimeCredentialTransport extends http.BaseClient {
  final http.Client inner;
  final String target;
  final Duration timeout;
  _RuntimeCredentialTransport(this.inner, this.target, this.timeout);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    final u = r.url;
    final metadata =
        u.scheme == 'http' &&
        u.host == 'metadata.google.internal' &&
        u.port == 80 &&
        r.method == 'GET' &&
        {
          '/computeMetadata/v1/project/project-id',
          '/computeMetadata/v1/instance/service-accounts/default/email',
          '/computeMetadata/v1/instance/service-accounts/default/token',
          '/computeMetadata/v1/instance/service-accounts/default/scopes',
        }.contains(u.path) &&
        r.headers.entries.any(
          (h) =>
              h.key.toLowerCase() == 'metadata-flavor' && h.value == 'Google',
        );
    final impersonation =
        u.scheme == 'https' &&
        u.host == 'iamcredentials.googleapis.com' &&
        u.port == 443 &&
        r.method == 'POST' &&
        u.pathSegments.join('/') ==
            'v1/projects/-/serviceAccounts/$target:generateAccessToken';
    if (u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        !(metadata || impersonation))
      throw const FirestoreAuthException(
        'FIRESTORE_RUNTIME_DESTINATION_REJECTED',
      );
    r.followRedirects = false;
    return inner.send(r).timeout(timeout);
  }

  @override
  void close() => inner.close();
}
