/// Display only. All persisted timestamps remain unchanged.
DateTime? taiwanInstant(Object? value) {
  if (value is DateTime) return value.toUtc().add(const Duration(hours: 8));
  if (value is Map)
    return taiwanInstant(value['timestampValue'] ?? value['stringValue']);
  if (value is! String || value.trim().isEmpty) return null;
  var text = value.trim();
  if (!RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false).hasMatch(text))
    text += ' +08:00'.trimLeft();
  return DateTime.tryParse(text)?.toUtc().add(const Duration(hours: 8));
}

String taiwanTime(Object? raw, {bool short = false}) {
  final d = taiwanInstant(raw);
  if (d == null) return '未提供';
  String n(int v) => v.toString().padLeft(2, '0');
  return '${short ? '' : '${d.year}/'}${n(d.month)}/${n(d.day)} ${n(d.hour)}:${n(d.minute)}${short ? '' : ':${n(d.second)}'}';
}
