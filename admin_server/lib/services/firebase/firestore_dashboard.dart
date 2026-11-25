import 'community_overview.dart';
import '../sos/sos_event_service.dart';
import '../sos/sos_event_store.dart';
import '../sos/sos_event.dart';
import 'firebase_admin_auth.dart';

/// A bounded map/list page with optional snapshot-pinned global aggregation.
/// Never merges latest-state
/// health SOS flags or anonymous mesh packets into stable sos_events cases.
Future<Map<String, Object?>> firestoreDashboardPage(
  FirebaseAdminAuth auth,
  SosEventService sos,
  String? bearer,
  Map<String, dynamic> input, {
  CommunityOverview? overview,
}) async {
  final principal = await auth.authenticate(
    bearer,
    permission: 'dashboard.read',
  );
  final data = await sos.read(bearer, {...input, 'type': 'getSosEvents'});
  final events = (data['events'] as List).cast<Map<String, Object?>>();
  final markers = <Map<String, Object?>>[];
  final counts = {'pending': 0, 'processing': 0, 'completed': 0};
  var active = 0;
  for (final event in events) {
    final handling = event['handling'] as Map,
        resident = event['resident'] as Map;
    final status = handling['status'] as String;
    counts[status] = counts[status]! + 1;
    if (resident['state'] == 'active' && status != 'completed') {
      active++;
      final location = resident['location'] as Map;
      if (location['latitude'] != null && location['longitude'] != null) {
        markers.add({
          'sosEventId': event['sosEventId'],
          'handlingStatus': status,
          'location': location,
          'reportedAt': resident['reportedAt'],
        });
      }
    }
  }
  Map<String, int>? totals;
  String? statisticsError;
  final store = sos.store;
  if (store is SosStatisticsStore && data['readTime'] is String) {
    try {
      totals = await (store as SosStatisticsStore).countEvents(
        data['readTime'] as String,
      );
    } on SosException catch (e) {
      statisticsError = e.code;
    } catch (_) {
      statisticsError = 'SOS_STATISTICS_UNAVAILABLE';
    }
  } else {
    statisticsError = 'SOS_STATISTICS_UNAVAILABLE';
  }
  final community = overview == null || data['readTime'] is! String
      ? null
      : await overview.load(data['readTime'] as String);
  final current = await auth.authenticate(bearer, permission: 'dashboard.read');
  current.require('sos.read');
  if (current.uid != principal.uid) {
    throw const FirebaseAdminException(401, 'ADMIN_IDENTITY_CHANGED');
  }
  return {
    ...data,
    'markers': markers,
    'overview': community,
    'counts': totals == null
        ? counts
        : {for (final k in counts.keys) k: totals[k]},
    'activeSosCount': totals?['active'] ?? active,
    'activeCounts': totals == null
        ? null
        : {
            'pending': totals['activePending'],
            'processing': totals['activeProcessing'],
          },
    'countsScope': totals == null ? 'page' : 'collection',
    'total': totals?['total'],
    'unclassifiedCount': totals?['unclassified'],
    'statisticsStatus': totals == null ? 'unavailable' : 'ok',
    'statisticsError': statisticsError,
    'statisticsFilterScope': 'unfiltered_collection',
    'pageCounts': counts,
    'pageActiveSosCount': active,
    'pageCount': events.length,
    'markersScope': 'page',
    'complete': input['pageToken'] == null && data['nextPageToken'] == null,
    'pageComplete': input['pageToken'] == null && data['nextPageToken'] == null,
    'collection': 'sos_events',
    'mergedHealthOrMesh': false,
  };
}
