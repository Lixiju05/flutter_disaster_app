import 'sos_event.dart';
import '../../core/models/report_location.dart';
import '../../core/models/firebase_user.dart';

String? sosTime(Object? value) {
  if (value is DateTime) return value.toUtc().toIso8601String();
  if (value is String &&
      RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false).hasMatch(value)) {
    return ReportLocation.time(value)?.toUtc().toIso8601String();
  }
  return null;
}

String? _text(Object? value) => value is String ? value : null;

/// Strict core contract, optional presentation fields nullable; never raw JSON.
Map<String, Object?> sosEventJson(String id, Map<String, Object?> raw) {
  final event = SosEvent.fromData(id, raw);
  final resident = raw['resident'] as Map;
  final handling = raw['handling'] as Map;
  final location = resident['location'] is Map
      ? resident['location'] as Map
      : const {};
  double? number(Object? n, double bound) =>
      n is num && n.isFinite && n.abs() <= bound ? n.toDouble() : null;
  var lat = number(location['latitude'], 90),
      lng = number(location['longitude'], 180);
  if (lat == null || lng == null || (lat == 0 && lng == 0)) {
    lat = null;
    lng = null;
  }
  final accuracy = location['accuracyMeters'];
  final health = resident['healthStatus'];
  return {
    'schemaVersion': 1,
    'sosEventId': id,
    'reporterUid': event.reporterUid,
    'name': _text(raw['name']),
    'createdAt': sosTime(raw['createdAt']),
    'resident': {
      'state': event.residentState,
      'healthStatus': const ['安全', '輕傷', '重傷', '未宣告'].contains(health)
          ? health
          : null,
      'description': _text(resident['description']),
      'reportedAt': sosTime(resident['reportedAt']),
      'withdrawnAt': sosTime(resident['withdrawnAt']),
      'location': {
        'latitude': lat,
        'longitude': lng,
        'capturedAt': sosTime(location['capturedAt']),
        'accuracyMeters': accuracy is num && accuracy.isFinite && accuracy >= 0
            ? accuracy.toDouble()
            : null,
        'source': _text(location['source']),
      },
    },
    'handling': {
      'status': event.status,
      'version': event.version,
      'startedAt': sosTime(handling['startedAt']),
      'completedAt': sosTime(handling['completedAt']),
      'updatedAt': sosTime(handling['updatedAt']),
      'note': _text(handling['note']),
      'confirmationMethod': _text(handling['confirmationMethod']),
    },
  };
}

Map<String, Object?> sosActionJson(
  String eventId,
  String id,
  Map<String, Object?> raw,
) {
  final type = raw['action'];
  final from = raw['fromVersion'], to = raw['toVersion'];
  final actor = raw['actorAdminId'];
  final firebase = raw['actorSource'] == 'firebase';
  final start = type == 'startSosEventProcessing';
  if (!validSosId(id) ||
      raw['schemaVersion'] != 1 ||
      raw['operationId'] != id ||
      raw['sosEventId'] != eventId ||
      (firebase
          ? actor != null || !FirebaseUser.validUid(raw['actorFirebaseUid'])
          : actor is! int || actor <= 0) ||
      !const [
        'startSosEventProcessing',
        'completeSosEventProcessing',
      ].contains(type) ||
      from is! int ||
      from < 0 ||
      to is! int ||
      to != from + 1 ||
      raw['fromStatus'] != (start ? 'pending' : 'processing') ||
      raw['toStatus'] != (start ? 'processing' : 'completed')) {
    throw const SosException(409, 'SOS_ACTION_SCHEMA_INVALID');
  }
  return {
    'schemaVersion': 1,
    'sosEventId': eventId,
    'operationId': id,
    'action': type,
    'actorAdminId': actor,
    if (firebase) ...{
      'actorSource': 'firebase',
      'actorFirebaseUid': raw['actorFirebaseUid'],
    },
    'fromStatus': raw['fromStatus'],
    'toStatus': raw['toStatus'],
    'fromVersion': from,
    'toVersion': to,
    'actedAt': sosTime(raw['actedAt']),
    'note': _text(raw['note']),
    'confirmationMethod': _text(raw['confirmationMethod']),
  };
}
