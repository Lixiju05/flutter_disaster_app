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
      final result = await api.post({
        'type': 'getSosEvents',
        if (more && nextPage != null) 'pageToken': nextPage
      });
      final data = result['data'] as Map;
      final page = (data['events'] as List)
          .map((e) => SosCase(Map<String, dynamic>.from(e)))
          .toList();
      emergencies = more ? [...emergencies, ...page] : page;
      nextPage = data['nextPageToken'] as String?;
      errorMessage = null;
      try {
        dashboard = Map<String, dynamic>.from(
            (await api.post({'type': 'getFirestoreDashboard'}))['data']);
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
    if (busy) return false;
    busy = true;
    notifyListeners();
    final key = '${e.emergencyId}/$complete';
    final body = operations.putIfAbsent(
        key,
        () => {
              'type': complete
                  ? 'completeSosEventProcessing'
                  : 'startSosEventProcessing',
              'sosEventId': e.emergencyId,
              'expectedVersion': e.version,
              'clientRequestId': const Uuid().v4(),
              if (confirmation != null) ...confirmation
            });
    try {
      await api.post(body);
      operations.remove(key);
      await api.post({'type': 'getSosEventById', 'sosEventId': e.emergencyId});
      await api
          .post({'type': 'getSosEventActions', 'sosEventId': e.emergencyId});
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
