import '../api_config.dart';
import '../../admin_APP/services/admin_api_client.dart';
import '../models/cloud_admin_models.dart';

class CloudPage<T> {
  final List<T> rows;
  final String? next;
  CloudPage(this.rows, this.next);
}

class CloudAdminRepository {
  final AdminApiClient api;
  CloudAdminRepository({AdminApiClient? api})
      : api = api ?? AdminApiClient.shared;
  Future<CloudPage<CloudUser>> users(
      {String? pageToken,
      int limit = 10,
      String? keyword,
      String field = 'name'}) async {
    final body = await api.post({
      'type': keyword == null || keyword.isEmpty
          ? 'getFirebaseUsers'
          : 'searchFirebaseUsers',
      'limit': limit,
      if (pageToken != null) 'pageToken': pageToken,
      if (keyword != null && keyword.isNotEmpty) ...{
        'keyword': keyword,
        'searchField': field
      }
    });
    final d = body['data'] as Map;
    return CloudPage(
        (d['users'] as List)
            .map((e) => CloudUser(Map<String, dynamic>.from(e)))
            .toList(),
        d['nextPageToken'] as String?);
  }

  Future<CloudUser> user(String uid, {bool includeCases = false}) async =>
      CloudUser(Map<String, dynamic>.from((await api.post({
        'type': 'getFirebaseUserById',
        'uid': uid,
        if (includeCases) 'includeCases': true
      }))['data']));
  Future<CloudPage<CloudHealthReport>> health(
      {String? pageToken, String? status, String? keyword}) async {
    final r = await api.post({
      'type': 'getFirebaseHealthReports',
      if (pageToken != null) 'pageToken': pageToken,
      if (status != null) 'status': status,
      if (keyword != null && keyword.isNotEmpty) 'keyword': keyword
    });
    final d = r['data'] as Map;
    return CloudPage(
        (d['reports'] as List)
            .map((e) => CloudHealthReport(Map<String, dynamic>.from(e)))
            .toList(),
        d['nextPageToken'] as String?);
  }

  Future<SosCase> sos(String id) async =>
      SosCase(Map<String, dynamic>.from((await api.post({
        'type': ApiConfig.productionSources
            ? 'getReadonlySosReportById'
            : 'getSosEventById',
        if (ApiConfig.productionSources) 'uid': id else 'sosEventId': id
      }))['data']['event']));
}
