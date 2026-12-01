class SosException implements Exception {
  final int statusCode;
  final String code;
  const SosException(this.statusCode, this.code);
  @override
  String toString() => code;
}

bool validSosId(Object? value) =>
    value is String &&
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$').hasMatch(value);

/// A Firestore case, never a SQLite emergency or a health_reports UUID.
class SosEvent {
  final String id;
  final String reporterUid;
  final String residentState;
  final String status;
  final int version;
  const SosEvent(
    this.id,
    this.reporterUid,
    this.residentState,
    this.status,
    this.version,
  );

  factory SosEvent.fromData(String id, Map<String, Object?> data) {
    final resident = data['resident'];
    final handling = data['handling'];
    final uid = data['reporterUid'];
    if (!validSosId(id) ||
        data['sosEventId'] != id ||
        data['schemaVersion'] != 1 ||
        uid is! String ||
        uid.isEmpty ||
        uid.length > 128 ||
        RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(uid) ||
        resident is! Map ||
        !const ['active', 'withdrawn'].contains(resident['state']) ||
        handling is! Map ||
        !const [
          'pending',
          'processing',
          'completed',
        ].contains(handling['status']) ||
        handling['version'] is! int ||
        (handling['version'] as int) < 0) {
      throw const SosException(409, 'SOS_EVENT_SCHEMA_INVALID');
    }
    return SosEvent(
      id,
      uid,
      resident['state'] as String,
      handling['status'] as String,
      handling['version'] as int,
    );
  }
}
