/// Presentation only. Profile and sensitive report remain unchanged and separately protected.
Map<String, dynamic> consolidatedResidentProfile(Map<String, dynamic> user) {
  final report =
      user['rescueHealth'] is Map ? user['rescueHealth'] as Map : const {};
  final merged = Map<String, dynamic>.from(user);
  final conflicts = <String, Map<String, String>>{};
  for (final field in [
    'phone',
    'bloodType',
    'medicalInfo',
    'emergencyContactName',
    'emergencyContactPhone',
    'emergencyContactRelation'
  ]) {
    String? usable(Object? x) =>
        x is String && x.trim().isNotEmpty ? x.trim() : null;
    final primary = usable(user[field]), reported = usable(report[field]);
    merged[field] = primary ?? reported;
    if (primary != null && reported != null && primary != reported) {
      conflicts[field] = {'profile': primary, 'report': reported};
    }
  }
  // Neither source supplies a dependable per-field update time in the existing DTO.
  // Keep the registered value when different; show the difference, never call it newer.
  merged['profileDifferences'] = conflicts;
  return merged;
}
