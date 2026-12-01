import '../../core/models/mesh_report.dart';
import '../../core/api_config.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../../core/models/cloud_admin_models.dart';
import '../services/admin_api_client.dart';

class EmergencyViewModel extends ChangeNotifier {
  final AdminApiClient api;
  EmergencyViewModel({AdminApiClient? api})
      : api = api ?? AdminApiClient.shared {
    this.api.session.addListener(_sessionChanged);
  }
  void _sessionChanged() {
    if (!api.session.signedIn) {
      emergencies = [];
      meshReports = [];
      meshNextPage = null;
      meshError = null;
      dashboard = null;
      nextPage = null;
      operations.clear();
      errorMessage = null;
      dashboardError = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    api.session.removeListener(_sessionChanged);
    super.dispose();
  }

  List<SosCase> emergencies = [];
  List<MeshReport> meshReports = [];
  String? meshNextPage, meshError;
  bool isLoading = false, busy = false;
  String? errorMessage, nextPage, dashboardError;
  Map<String, dynamic>? dashboard;
  bool get isOfflineDemo => false;
  final operations = <String, Map<String, dynamic>>{};
  Future<void> loadEmergencies({bool more = false}) async {
    if (isLoading) return;
    isLoading = true;
    notifyListeners();
    try {
      final result = more && nextPage == null
          ? <String, dynamic>{
              'data': {'events': <Object>[], 'nextPageToken': null}
            }
          : await api.post({
              'type': ApiConfig.productionSources
                  ? 'getReadonlySosReports'
                  : 'getSosEvents',
              if (more && nextPage != null) 'pageToken': nextPage
            });
      final data = result['data'] as Map;
      final page = (data['events'] as List)
          .map((e) => SosCase(Map<String, dynamic>.from(e)))
          .toList();
      final online =
          more ? [...emergencies.where((e) => !e.isMesh), ...page] : page;
      try {
        if (!more || meshNextPage != null) {
          final response = await api.post({
            'type': 'getMeshReports',
            'limit': 25,
            if (more && meshNextPage != null) 'pageToken': meshNextPage
          });
          final incoming = (response['data'] as List)
              .map((v) => MeshReport(Map<String, dynamic>.from(v)))
              .toList();
          meshReports = mergeMeshReports(more ? meshReports : [], incoming);
          meshNextPage = response['nextPageToken'] as String?;
          meshError = null;
        }
        if (ApiConfig.productionSources ||
            const bool.fromEnvironment('LOCAL_MESH_HANDLING_ENABLED')) {
          for (final r in meshReports.where((r) =>
              r.sos && r.data['signatureStatus'] == 'signature_verified')) {
            try {
              r.data['handling'] = (await api.post({
                'type': 'getMeshReportHandling',
                'reporterHandle': r.handle
              }))['data']['handling'];
            } catch (e) {
              r.data['handlingError'] = '$e';
              r.data['handling'] = {'status': 'unknown', 'version': 0};
            }
          }
        }
      } catch (e) {
        meshError = '$e';
      }
      emergencies = [
        ...online,
        ...meshReports
            .where((r) =>
                r.sos && r.data['signatureStatus'] == 'signature_verified')
            .map((r) => SosCase(meshIncidentData(r)))
      ];
      nextPage = data['nextPageToken'] as String?;
      errorMessage = null;
      try {
        dashboard = Map<String, dynamic>.from((await api.post({
          'type': ApiConfig.productionSources
              ? 'getReadonlyDashboard'
              : 'getFirestoreDashboard'
        }))['data']);
        dashboardError = null;
      } catch (e) {
        dashboardError = e.toString();
      }
    } catch (e) {
      errorMessage = e.toString();
      if (e is AdminApiError && [401, 403].contains(e.status)) {
        emergencies = [];
        dashboard = null;
      }
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> markProcessing(SosCase e) => transition(e, false);
  Future<bool> markHandled(SosCase e, {Map<String, String>? confirmation}) =>
      transition(e, true, confirmation: confirmation);
  Future<bool> transition(SosCase e, bool complete,
      {Map<String, String>? confirmation}) async {
    if (e.isMesh) {
      errorMessage = '請由離線回報的獨立處理面板操作';
      notifyListeners();
      return false;
    }
    if (busy) return false;
    busy = true;
    notifyListeners();
    final health = e.data['sourceCollection'] == 'health_reports';
    final linked = e.data['linkedSosEventId'];
    final key =
        '${e.data['sourceCollection']}/${e.emergencyId}/${e.data['reportId']}/$complete';
    try {
      if (health && e.data['handlingSupported'] != true)
        throw const AdminApiError(409, 'HEALTH_SOURCE_REVIEW_REQUIRED');
      if (health && !operations.containsKey(key)) {
        // Validate latest SOS before creating/replaying an administrative action.
        final latest = Map<String, dynamic>.from((await api.post(
                {'type': 'getReadonlySosReportById', 'uid': e.userId}))['data']
            ['event']);
        if (latest['reportId'] != e.data['reportId'] ||
            latest['reportRevision'] != e.data['reportRevision'])
          throw const AdminApiError(409, 'HEALTH_REPORT_CHANGED');
      }
      final body = operations.putIfAbsent(
          key,
          () => {
                'type': health && linked == null
                    ? (complete
                        ? 'completeHealthReportProcessing'
                        : 'startHealthReportProcessing')
                    : (complete
                        ? 'completeSosEventProcessing'
                        : 'startSosEventProcessing'),
                if (health && linked == null) ...{
                  'uid': e.userId,
                  'reportRevision': e.data['reportRevision'],
                  'requireActiveSos': true,
                  'note': ''
                } else
                  'sosEventId': linked ?? e.emergencyId,
                'expectedVersion': e.version,
                'clientRequestId': const Uuid().v4(),
                if (confirmation != null) ...confirmation,
              });
      await api.post(body);
      operations.remove(key);
      await api.post(health
          ? {'type': 'getReadonlySosReportById', 'uid': e.userId}
          : {'type': 'getSosEventById', 'sosEventId': e.emergencyId});
      await api.post(health && linked == null
          ? {'type': 'getHealthReportActions', 'uid': e.userId}
          : {
              'type': 'getSosEventActions',
              'sosEventId': linked ?? e.emergencyId
            });
      await loadEmergencies();
      return true;
    } catch (error) {
      if (error is AdminApiError && error.status == 409) {
        operations.remove(key);
        await loadEmergencies();
      }
      errorMessage = error.toString();
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
