import 'health_handling_service.dart';
import '../supply_firestore/supply_store.dart';
import 'dart:convert';
import 'firebase_admin_auth.dart';
import 'firestore_health_report_reader.dart';
import 'firestore_readonly_reader.dart';
import 'community_overview.dart';

const liveReadonlyProject = 'bitchat-android-disaster-app';
const liveReadonlyTypes = {
  'getMeshReports',
  'getMeshReportByHandle',
  'getMeshSupplyPackets',
  'login',
  'getServiceStatus',
  'getFirebaseUsers',
  'getFirebaseUserById',
  'searchFirebaseUsers',
  'getFirebaseHealthReports',
  'getFirebaseSosReports',
  'getFirebaseHealthReportById',
  'getHealthReportHandling',
  'getHealthReportActions',
  'getRescueUsers',
  'getInventory',
  'getStationInventory',
  'getInventoryById',
  'getInventoryMovements',
  'getSupplyRequestDetails',
  'getRequestsByAdmin',
  'getSupplyRequestById',
  'getSupplyRequestActions',
  'getSupplyPledges',
  'getSupplyPledgeById',
  'getReadonlySosReports',
  'getReadonlySosReportById',
  'getReadonlyDashboard',
};

void validateLiveReadonlyEnvironment(Map<String, String> env) {
  const required = {
    'FIREBASE_LIVE_READONLY_UI': 'true',
    'FIREBASE_PROJECT_ID': liveReadonlyProject,
    'FIREBASE_DATABASE_ID': '(default)',
    'FIREBASE_READ_ONLY': 'true',
    'FIRESTORE_WRITER_ENABLED': 'false',
    'SOS_WRITES_ENABLED': 'false',
    'SUPPLY_WRITES_ENABLED': 'false',
    'NOTIFICATIONS_ENABLED': 'false',
  };
  if (required.entries.any((e) => env[e.key] != e.value) ||
      env.containsKey('FIRESTORE_EMULATOR_HOST') ||
      env.containsKey('FIREBASE_AUTH_EMULATOR_HOST') ||
      (env['FIREBASE_AUTH_API_KEY'] ?? '').isEmpty) {
    throw const FirebaseAdminException(
      503,
      'LIVE_READONLY_CONFIGURATION_REQUIRED',
    );
  }
}

/// Snapshot display only: never creates a formal SOS case or writes handling.
class LiveReadonlyUi {
  final FirebaseAdminAuth auth;
  final FirestoreHealthReportReader reports;
  final FirestoreReadonlyReader reader;
  final HealthHandlingService? healthHandling;
  final String? databaseOverride;
  LiveReadonlyUi(
    this.auth,
    this.reports,
    this.reader, {
    this.healthHandling,
    this.databaseOverride,
  });
  String get database =>
      databaseOverride ?? 'projects/$liveReadonlyProject/databases/(default)';
  static Map<String, Object?> snapshot(Map<String, Object?> report) => {
    'uid': report['uid'],
    'reportDocumentId': report['uid'],
    'sourceCollection': 'health_reports',
    'reportId': report['eventId'],
    'readOnly': true,
    'reporterUid': report['uid'],
    'name': report['name'],
    'resident': {
      'state': 'active',
      'healthStatus': report['status'],
      'description': report['description'],
      'reportedAt': report['reportTime'],
      'location': {
        'latitude': report['latitude'],
        'longitude': report['longitude'],
        'source': 'app_reported',
        'capturedAt': null,
        'accuracyMeters': null,
      },
    },
    'handling': {'status': 'untracked', 'version': 0},
    'createdAt': null,
  };
  Future<Map<String, Object?>> project(
    String? bearer,
    Map<String, Object?> report,
  ) async {
    final row = snapshot(report);
    if (healthHandling == null) return row;
    try {
      if (!supplyId(report['eventId']))
        throw const SupplyException(409, 'HEALTH_REPORT_IDENTITY_REQUIRED');
      final h = await healthHandling!.execute(bearer, {
        'type': 'getHealthReportHandling',
        'uid': report['uid'],
      });
      final state = h['handling'] as Map;
      final source = SupplyDocument(report['uid'] as String, {
        'id': report['eventId'],
        'reportTime': report['reportTime'],
        'status': report['status'],
        'sos': report['sos'],
      });
      if (state['reportId'] != report['eventId'] ||
          state['reportRevision'] != HealthHandlingService.revision(source))
        throw const SupplyException(409, 'HEALTH_REPORT_CHANGED');
      final linked = h['effectiveSource'] == 'sos'
          ? h['linkedSos'] as Map?
          : null;
      row['handling'] = {
        ...Map<String, Object?>.from((linked?['handling'] ?? state) as Map),
        'status': h['effectiveStatus'],
      };
      row['handlingSupported'] =
          h['lifecycleReviewRequired'] != true && linked == null;
      if (linked != null)
        row['handlingError'] = 'LINKED_SOS_TRANSACTION_GUARD_REQUIRED';
      row['reportRevision'] = state['reportRevision'];
      row['handlingSource'] = h['effectiveSource'];
      row['linkedSosEventId'] = linked?['sosEventId'];
      row['lifecycleReviewRequired'] = h['lifecycleReviewRequired'] == true;
      row['lifecycleScope'] = 'health_report_uuid_not_sos_event';
    } catch (e) {
      row['handling'] = {'status': 'unknown', 'version': 0};
      row['handlingSupported'] = false;
      row['handlingError'] = e is SupplyException
          ? e.code
          : 'HEALTH_HANDLING_UNAVAILABLE';
    }
    return row;
  }

  Future<Map<String, int>> globalHandling(
    CommunityOverview overview,
    String time,
    int total,
  ) async {
    final rows = overview.documents(
      await overview.query(
        'health_reports',
        time,
        where: overview.filter('sos', true),
        fields: ['id', 'reporterId', 'sos', 'status', 'reportTime'],
      ),
      'health_reports',
    );
    if (rows.length > CommunityOverview.joinLimit || rows.length != total)
      throw StateError('SOS_HANDLING_JOIN_LIMIT');
    final docs = [
      for (final r in rows)
        SupplyDocument(r['documentId'] as String, Map<String, Object?>.from(r)),
    ];
    final keys = <String>{};
    for (final d in docs) {
      if (supplyId(d.data['id'])) {
        keys.add(HealthHandlingService.eventKey(d));
        keys.add(
          HealthHandlingService.key(d.id, HealthHandlingService.revision(d)),
        );
      }
    }
    final states = await overview.joined('health_report_handling', [
      for (final k in keys) {'documentId': k},
    ], time);
    final ids = {
      for (final d in docs)
        if (supplyId(d.data['id'])) d.data['id'] as String,
    };
    final linked = await overview.joined('sos_events', [
      for (final id in ids) {'documentId': id},
    ], time);
    final counts = {
      'pending': 0,
      'processing': 0,
      'completed': 0,
      'unknown': 0,
    };
    for (final d in docs) {
      var status = 'unknown';
      if (supplyId(d.data['id']) && d.data['reporterId'] == d.id) {
        final raw =
            states[HealthHandlingService.eventKey(d)] ??
            states[HealthHandlingService.key(
              d.id,
              HealthHandlingService.revision(d),
            )];
        final h = raw == null ? null : SupplyDocument('projection', raw);
        if (h != null &&
            (h.data['uid'] != d.id || h.data['reportId'] != d.data['id']))
          throw StateError('HEALTH_IDENTITY_MISMATCH');
        final event = linked[d.data['id']];
        final link = HealthHandlingService.linkedState(
          d,
          event == null ? null : SupplyDocument(d.data['id'] as String, event),
        );
        status =
            healthHandling!.effective(d, h, link)['effectiveStatus'] as String;
      }
      if (!counts.containsKey(status)) status = 'unknown';
      counts[status] = counts[status]! + 1;
    }
    return counts;
  }

  Future<Map<String, Object?>> execute(
    String? bearer,
    Map<String, dynamic> input,
  ) async {
    final principal = await auth.authenticate(
      bearer,
      permission: 'health.read',
    );
    if (input['type'] == 'getReadonlySosReportById') {
      final report = await reports.get(principal, {'uid': input['uid']});
      if (report['sos'] != true)
        throw const FirebaseReportsException(
          404,
          'SOS_REPORT_NOT_ACTIVE',
          'Latest health report has no SOS',
        );
      return {
        'event': await project(bearer, report),
        'collection': 'health_reports',
        'readOnly': true,
      };
    }
    final page = await reports.list(principal, {
      'limit': input['limit'] ?? 25,
      if (input['pageToken'] != null) 'pageToken': input['pageToken'],
    }, sosOnly: true);
    final events = [
      for (final r in page['reports'] as List)
        await project(bearer, Map<String, Object?>.from(r)),
    ];
    final result = <String, Object?>{
      'events': events,
      'nextPageToken': page['nextPageToken'],
      'sourceCollection': 'health_reports',
      'semantics': 'latest_per_uid',
      'readOnly': true,
    };
    if (input['type'] == 'getReadonlyDashboard') {
      principal.require('dashboard.read');
      try {
        final response = await reader.client.post(
          reader.emulator?.replace(path: '/v1/$database/documents:runQuery') ??
              Uri.https(
                'firestore.googleapis.com',
                '/v1/$database/documents:runQuery',
              ),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({
            'structuredQuery': {
              'from': [
                {'collectionId': 'health_reports'},
              ],
              'select': {
                'fields': [
                  {'fieldPath': '__name__'},
                ],
              },
              'limit': 1,
            },
          }),
        );
        if (response.statusCode != 200)
          throw StateError('READ_TIME_UNAVAILABLE');
        final rows = jsonDecode(response.body) as List;
        final time = (rows.first as Map)['readTime'] as String;
        final overview = CommunityOverview(reader, database);
        final count = await overview.count(
          'health_reports',
          time,
          where: overview.filter('sos', true),
        );
        final handlingCounts = healthHandling == null
            ? null
            : await globalHandling(overview, time, count);
        result.addAll({
          'overview': await overview.load(time),
          'activeSosCount': handlingCounts == null
              ? count
              : count - handlingCounts['completed']!,
          'residentSosSnapshotCount': count,
          'total': count,
          'countsScope': 'collection',
          'statisticsStatus': 'ok',
          'statisticsError': null,
          'counts': handlingCounts,
          'activeCounts': handlingCounts,
          'handlingStatisticsStatus': handlingCounts == null
              ? 'not_integrated'
              : 'bounded_snapshot_join',
        });
      } catch (_) {
        result.addAll({
          'statisticsStatus': 'unavailable',
          'statisticsError': 'LIVE_STATISTICS_UNAVAILABLE',
          'countsScope': 'unavailable',
        });
      }
    }
    final current = await auth.authenticate(bearer, permission: 'health.read');
    if (current.uid != principal.uid)
      throw const FirebaseAdminException(401, 'ADMIN_IDENTITY_CHANGED');
    return result;
  }
}
