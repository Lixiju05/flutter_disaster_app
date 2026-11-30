import 'dart:async';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_store.dart';
import 'package:admin_server/services/sos/sos_page_token.dart';
import 'package:admin_server/services/sos/sos_read_dto.dart';

Object? clone(Object? value) => value is Map
    ? value.map((k, v) => MapEntry(k as String, clone(v)))
    : value is List
    ? value.map(clone).toList()
    : value;

Map<String, Object?> syntheticSos() => {
  'schemaVersion': 1,
  'sosEventId': 'event-1',
  'reporterUid': 'synthetic-uid',
  'name': 'Synthetic resident',
  'createdAt': DateTime.utc(2026, 11, 19),
  'resident': {
    'state': 'active',
    'reportedAt': DateTime.utc(2026, 11, 19),
    'location': null,
    'description': 'synthetic-only',
  },
  'handling': {
    'status': 'pending',
    'version': 0,
    'startedAt': null,
    'completedAt': null,
  },
  'unknownFutureField': {'keep': true},
};

/// Mock only. Stages both writes and publishes neither on failure.
class MemorySosStore implements SosEventStore, SosActionReceiptReader {
  Map<String, Map<String, Object?>> documents = {};
  Future<void> _tail = Future.value();
  bool failCommit = false;
  Duration delay = Duration.zero;
  Future<void>? waitBeforeTransaction;
  int commits = 0;
  int calls = 0;
  int readCalls = 0;
  SosException? readFailure;
  Future<void>? waitBeforeRead;
  final _tokens = SosPageToken();
  final Map<String, Map<String, Map<String, Object?>>> _snapshots = {};
  int _sequence = 0;
  Future<void> _beforeRead() async {
    readCalls++;
    await waitBeforeRead;
    if (readFailure != null) throw readFailure!;
  }

  @override
  Future<SosDocument?> getEvent(String eventId) async {
    await _beforeRead();
    final data = documents['sos_events/$eventId'];
    return data == null
        ? null
        : SosDocument(clone(data) as Map<String, Object?>);
  }

  @override
  Future<SosDocument?> getActionReceipt(
    String eventId,
    String requestId,
  ) async {
    await _beforeRead();
    final data = documents['sos_events/$eventId/actions/$requestId'];
    return data == null
        ? null
        : SosDocument(clone(data) as Map<String, Object?>);
  }

  @override
  Future<SosPage> listEvents({
    required int limit,
    String? handlingStatus,
    String? residentState,
    String? pageToken,
  }) => _page(
    'sos_events',
    limit: limit,
    handlingStatus: handlingStatus,
    residentState: residentState,
    pageToken: pageToken,
  );
  @override
  Future<SosPage> listActions(
    String id, {
    required int limit,
    String? pageToken,
  }) => _page('sos_events/$id/actions', limit: limit, pageToken: pageToken);
  Future<SosPage> _page(
    String collection, {
    required int limit,
    String? handlingStatus,
    String? residentState,
    String? pageToken,
  }) async {
    await _beforeRead();
    final binding = <String, Object?>{
      'collection': collection,
      'limit': limit,
      'handlingStatus': handlingStatus,
      'residentState': residentState,
    };
    final cursor = pageToken == null
        ? null
        : _tokens.decode(pageToken, binding);
    final readTime =
        cursor?['readTime'] as String? ??
        DateTime.utc(
          2026,
        ).add(Duration(microseconds: ++_sequence)).toIso8601String();
    if (cursor == null) {
      _snapshots[readTime] = documents.map(
        (k, v) => MapEntry(k, clone(v) as Map<String, Object?>),
      );
    }
    final source = _snapshots[readTime];
    if (source == null) throw const SosException(400, 'SOS_INVALID_PAGE_TOKEN');
    final events = collection == 'sos_events';
    Object? time(SosRecord r) => events
        ? (r.document.data['resident'] as Map)['reportedAt']
        : r.document.data['actedAt'];
    final records = <SosRecord>[];
    for (final e in source.entries) {
      final prefix = '$collection/';
      if (!e.key.startsWith(prefix)) continue;
      final id = e.key.substring(prefix.length);
      if (id.contains('/')) continue;
      if (events &&
          (handlingStatus != null &&
                  (e.value['handling'] as Map)['status'] != handlingStatus ||
              residentState != null &&
                  (e.value['resident'] as Map)['state'] != residentState)) {
        continue;
      }
      records.add(SosRecord(id, SosDocument(e.value)));
    }
    records.sort((a, b) {
      final at = sosTime(time(a)), bt = sosTime(time(b));
      final c = at == null
          ? (bt == null ? 0 : 1)
          : bt == null
          ? -1
          : bt.compareTo(at);
      return c == 0 ? b.id.compareTo(a.id) : c;
    });
    final start = cursor == null
        ? 0
        : records.indexWhere((r) => r.id == cursor['lastId']) + 1;
    final visible = records.skip(start).take(limit).toList();
    final next = start + visible.length < records.length
        ? _tokens.encode({
            ...binding,
            'readTime': readTime,
            'lastId': visible.last.id,
            'lastTime': {'nullValue': null},
          })
        : null;
    return SosPage(visible, next, readTime: readTime);
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SosTransaction tx) action) async {
    calls++;
    final previous = _tail;
    final finished = Completer<void>();
    _tail = finished.future;
    await previous;
    try {
      await waitBeforeTransaction;
      await Future<void>.delayed(delay);
      final copy = documents.map(
        (k, v) => MapEntry(k, clone(v) as Map<String, Object?>),
      );
      final tx = _MemoryTx(copy);
      final result = await action(tx);
      if (tx.changed) {
        if (failCommit) throw const SosException(503, 'SOS_COMMIT_UNCONFIRMED');
        documents = copy;
        commits++;
      }
      return result;
    } finally {
      finished.complete();
    }
  }

  @override
  void close() {}
}

class _MemoryTx implements SosTransaction {
  final Map<String, Map<String, Object?>> docs;
  bool changed = false;
  _MemoryTx(this.docs);
  @override
  Future<SosDocument?> getEvent(String id) async =>
      docs['sos_events/$id'] == null
      ? null
      : SosDocument(docs['sos_events/$id']!);
  @override
  Future<SosDocument?> getAction(String id, String request) async =>
      docs['sos_events/$id/actions/$request'] == null
      ? null
      : SosDocument(docs['sos_events/$id/actions/$request']!);
  @override
  void updateHandling(
    String id,
    SosDocument previous,
    Map<String, Object?> fields,
    Set<String> times,
  ) {
    changed = true;
    final handling = docs['sos_events/$id']!['handling'] as Map;
    handling.addAll(fields);
    for (final field in times) {
      handling[field] = DateTime.utc(2026, 11, 19);
    }
  }

  @override
  void createAction(String id, String request, Map<String, Object?> data) {
    final path = 'sos_events/$id/actions/$request';
    if (docs.containsKey(path)) throw StateError('duplicate operation');
    changed = true;
    docs[path] = {...data, 'actedAt': DateTime.utc(2026, 11, 19)};
  }
}
