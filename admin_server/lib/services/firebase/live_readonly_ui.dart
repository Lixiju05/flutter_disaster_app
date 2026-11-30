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
  LiveReadonlyUi(this.auth, this.reports, this.reader);
  String get database => 'projects/$liveReadonlyProject/databases/(default)';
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
        'event': snapshot(report),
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
        snapshot(Map<String, Object?>.from(r)),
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
        result.addAll({
          'overview': await overview.load(time),
          'activeSosCount': count,
          'total': count,
          'countsScope': 'collection',
          'statisticsStatus': 'ok',
          'statisticsError': null,
          'counts': null,
          'activeCounts': null,
          'handlingStatisticsStatus': 'not_integrated',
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
