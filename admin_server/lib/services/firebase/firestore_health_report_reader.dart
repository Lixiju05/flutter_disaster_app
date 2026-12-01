import 'package:admin_server/core/models/firebase_user.dart';
import 'package:admin_server/core/models/firestore_health_report.dart';
import 'firebase_config.dart';
import 'firebase_admin_auth.dart';
import 'firebase_connection.dart';
import 'firestore_readonly_reader.dart';

class FirebaseReportsException implements Exception {
  final int statusCode;
  final String code;
  final String message;
  const FirebaseReportsException(this.statusCode, this.code, this.message);
  @override
  String toString() => code;
}

class FirestoreHealthReportReader {
  static const fields = [
    'id',
    'reporterId',
    'name',
    'status',
    'description',
    'sos',
    'lat',
    'lng',
    'reportTime',
  ];
  final FirebaseConfig config;
  final Set<int> adminIds;
  final FirestoreReadonlyReader transport;
  FirestoreHealthReportReader(this.config, Set<int> adminIds, this.transport)
    : adminIds = Set.unmodifiable(adminIds) {
    if (!config.enabled || !config.readOnly || config.notificationsEnabled) {
      throw const FirebaseReportsException(
        503,
        'FIREBASE_REPORTS_CONFIGURATION',
        'Read-only Firebase with notifications disabled is required',
      );
    }
  }
  void authorize(Object adminId) {
    if (adminId is FirebaseAdminPrincipal) {
      adminId.require('health.read');
      return;
    }
    if (!adminIds.contains(adminId)) {
      throw const FirebaseReportsException(
        403,
        'FIREBASE_REPORTS_FORBIDDEN',
        'Administrator has no approved report-read permission',
      );
    }
  }

  Never _invalidResponse() => throw const FirebaseConnectionException(
    'INVALID_FIRESTORE_RESPONSE',
    'health_reports',
    200,
  );

  Future<Map<String, Object?>> list(
    Object adminId,
    Map<String, dynamic> input, {
    required bool sosOnly,
  }) async {
    authorize(adminId);
    if (input.keys.any(
      (key) => !const {
        'type',
        'limit',
        'pageToken',
        'status',
        'keyword',
      }.contains(key),
    )) {
      throw const FirebaseReportsException(
        400,
        'INVALID_ARGUMENT',
        'Unsupported query field',
      );
    }
    final limit = input.containsKey('limit') ? input['limit'] : 25;
    final token = input['pageToken'];
    final status = input['status'], keyword = input['keyword'];
    if ((input.containsKey('status') &&
            !const ['安全', '輕傷', '重傷', '未宣告'].contains(status)) ||
        (input.containsKey('keyword') &&
            (keyword is! String ||
                keyword.trim().isEmpty ||
                keyword.length > 100))) {
      throw const FirebaseReportsException(
        400,
        'INVALID_ARGUMENT',
        'Invalid report filter',
      );
    }
    if (limit is! int ||
        limit < 1 ||
        limit > 100 ||
        (input.containsKey('pageToken') &&
            (token is! String ||
                token.isEmpty ||
                token.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(token)))) {
      throw const FirebaseReportsException(
        400,
        'INVALID_ARGUMENT',
        'Invalid limit or page token',
      );
    }
    final database =
        'projects/${config.projectId}/databases/${config.databaseId}';
    final prefix = '$database/documents/health_reports/';
    final query = <String, Object>{
      'pageSize': '$limit',
      'orderBy': '__name__ asc',
      'mask.fieldPaths': fields,
    };
    if (token != null) query['pageToken'] = token;
    final Map<String, dynamic> page;
    try {
      page = (await transport.get(
        '$database/documents/health_reports',
        'health_reports',
        query: query,
      ))!;
    } on FirebaseConnectionException catch (error) {
      if (error.httpStatus == 400 && token != null) {
        throw const FirebaseReportsException(
          400,
          'INVALID_PAGE_TOKEN',
          'Page token is invalid or expired',
        );
      }
      rethrow;
    }
    final documents = page['documents'] ?? <Object>[];
    final next = page['nextPageToken'];
    if (documents is! List ||
        documents.length > limit ||
        (next != null &&
            (next is! String ||
                next.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(next)))) {
      _invalidResponse();
    }
    final reports = <FirestoreHealthReport>[];
    final seen = <String>{};
    for (final raw in documents) {
      if (raw is! Map ||
          raw['name'] is! String ||
          !(raw['name'] as String).startsWith(prefix)) {
        _invalidResponse();
      }
      final uid = (raw['name'] as String).substring(prefix.length);
      if (!FirebaseUser.validUid(uid) || !seen.add(uid)) _invalidResponse();
      final values = raw['fields'] ?? <String, Object?>{};
      if (values is! Map) _invalidResponse();
      reports.add(FirestoreHealthReport.fromFields(uid, values));
    }
    return {
      'reports': [
        for (final report in reports)
          if ((!sosOnly || report.sos == true) &&
              (status == null || report.status == status) &&
              (keyword == null ||
                  (report.name ?? '').toLowerCase().contains(
                    (keyword as String).trim().toLowerCase(),
                  )))
            report.toJson(),
      ],
      'nextPageToken': next is String && next.isNotEmpty ? next : null,
      'scannedCount': documents.length,
      'semantics': 'latest_per_uid',
      'pagination': 'source_page',
      'sosOnly': sosOnly,
      if (status != null || keyword != null) 'filterScope': 'source_page',
    };
  }

  Future<Map<String, Object?>> get(
    Object adminId,
    Map<String, dynamic> input,
  ) async {
    authorize(adminId);
    if (input.keys.any((k) => !{'type', 'uid'}.contains(k)) ||
        !FirebaseUser.validUid(input['uid'])) {
      throw const FirebaseReportsException(
        400,
        'INVALID_UID',
        'Invalid report UID',
      );
    }
    final uid = input['uid'] as String;
    final path =
        'projects/${config.projectId}/databases/${config.databaseId}/documents/health_reports/$uid';
    final document = await transport.get(
      path,
      'health_report_detail',
      query: {'mask.fieldPaths': fields},
      missingAllowed: true,
    );
    if (document == null) {
      throw const FirebaseReportsException(
        404,
        'HEALTH_REPORT_NOT_FOUND',
        'Report not found',
      );
    }
    if (document['name'] != path || document['fields'] is! Map) {
      _invalidResponse();
    }
    return FirestoreHealthReport.fromFields(
      uid,
      document['fields'] as Map,
    ).toJson();
  }

  void close() => transport.client.close();
}
