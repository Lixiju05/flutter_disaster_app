class SosDocument {
  final Map<String, Object?> data;
  final String? updateTime;
  const SosDocument(this.data, {this.updateTime});
}

class SosRecord {
  final String id;
  final SosDocument document;
  const SosRecord(this.id, this.document);
}

class SosPage {
  final List<SosRecord> records;
  final String? nextPageToken;
  final String? readTime;
  const SosPage(this.records, this.nextPageToken, {this.readTime});
}

abstract interface class SosTransaction {
  Future<SosDocument?> getEvent(String eventId);
  Future<SosDocument?> getAction(String eventId, String requestId);

  /// Must update only handling fields and preserve all resident/unknown fields.
  void updateHandling(
    String eventId,
    SosDocument previous,
    Map<String, Object?> fields,
    Set<String> serverTimeFields,
  );
  void createAction(
    String eventId,
    String requestId,
    Map<String, Object?> data,
  );
}

abstract interface class SosEventStore {
  Future<SosDocument?> getEvent(String eventId);
  Future<SosPage> listEvents({
    required int limit,
    String? handlingStatus,
    String? residentState,
    String? pageToken,
  });
  Future<SosPage> listActions(
    String eventId, {
    required int limit,
    String? pageToken,
  });
  Future<T> transaction<T>(Future<T> Function(SosTransaction tx) action);
  void close();
}

/// Optional read-only aggregation, pinned to the same snapshot as the page.
abstract interface class SosStatisticsStore {
  Future<Map<String, int>> countEvents(String readTime);
}

/// Optional exact read for resolving an already committed idempotent operation.
/// Implementations without this capability retain the bounded retry error.
abstract interface class SosActionReceiptReader {
  Future<SosDocument?> getActionReceipt(String eventId, String requestId);
}
