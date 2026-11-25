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
/// Writer never falls back to reader ADC, gcloud's active account or metadata.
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
  final Duration timeout;
  _ResourceTransport(
    this.inner,
    this.project,
    this.database,
    this.writer,
    this.timeout,
  );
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
