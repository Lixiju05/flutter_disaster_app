import 'dart:async';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'memory_sos_store.dart' show clone;

class MemorySupplyStore implements SupplyStore {
  Map<String, Map<String, Object?>> documents = {};
  int commits = 0, calls = 0;
  bool failCommit = false;
  Future<void>? listGate;
  void Function()? onList;
  Future<void> _tail = Future.value();
  @override
  Future<SupplyDocument?> get(String collection, String id) async {
    calls++;
    final data = documents['$collection/$id'];
    return data == null
        ? null
        : SupplyDocument(
            id,
            clone(data) as Map<String, Object?>,
            updateTime: 'synthetic-update',
          );
  }

  @override
  Future<Map<String, SupplyDocument?>> getMany(
    String collection,
    List<String> ids,
  ) async => {for (final id in ids) id: await get(collection, id)};
  @override
  Future<List<SupplyDocument>> findItems(String name, String unit) async => [
    for (final item in documents.entries)
      if (item.key.startsWith('supply_items/') &&
          item.value['name'] == name &&
          item.value['unit'] == unit)
        SupplyDocument(
          item.key.split('/').last,
          clone(item.value) as Map<String, Object?>,
          updateTime: 'synthetic-update',
        ),
  ];
  @override
  Future<SupplyPage> list(
    String collection, {
    required int limit,
    String? pageToken,
  }) async {
    calls++;
    onList?.call();
    await listGate;
    final ids =
        documents.keys.where((p) => p.startsWith('$collection/')).toList()
          ..sort((a, b) {
            if (collection != 'supply_operations') return a.compareTo(b);
            final time = '${documents[b]?['createdAt'] ?? ''}'.compareTo(
              '${documents[a]?['createdAt'] ?? ''}',
            );
            return time != 0 ? time : b.compareTo(a);
          });
    final skip = pageToken == null ? 0 : int.parse(pageToken.substring(7));
    return SupplyPage([
      for (final path in ids.skip(skip).take(limit))
        SupplyDocument(
          path.split('/').last,
          clone(documents[path]) as Map<String, Object?>,
        ),
    ], skip + limit < ids.length ? 'offset:${skip + limit}' : null);
  }

  @override
  Future<T> transaction<T>(Future<T> Function(SupplyTransaction) action) async {
    final previous = _tail, done = Completer<void>();
    _tail = done.future;
    await previous;
    try {
      final copy = documents.map(
        (key, data) => MapEntry(key, clone(data) as Map<String, Object?>),
      );
      final tx = _MemoryTx(copy);
      final result = await action(tx);
      if (tx.changed) {
        if (failCommit) {
          throw const SupplyException(503, 'SUPPLY_COMMIT_UNCONFIRMED');
        }
        documents = copy;
        commits++;
      }
      return result;
    } finally {
      done.complete();
    }
  }

  @override
  void close() {}
}

class _MemoryTx implements SupplyTransaction {
  final Map<String, Map<String, Object?>> documents;
  bool changed = false;
  _MemoryTx(this.documents);
  @override
  Future<SupplyDocument?> get(String collection, String id) async {
    if (changed) throw StateError('Read before write');
    final d = documents['$collection/$id'];
    return d == null
        ? null
        : SupplyDocument(
            id,
            clone(d) as Map<String, Object?>,
            updateTime: 'synthetic-update',
          );
  }

  void times(Map<String, Object?> d, Set<String> fields) {
    for (final f in fields) {
      d[f] = DateTime.utc(2026, 11, 22);
    }
  }

  @override
  void create(
    String collection,
    String id,
    Map<String, Object?> data, {
    Set<String> serverTimes = const {},
  }) {
    final path = '$collection/$id';
    if (documents.containsKey(path)) {
      throw const SupplyException(409, 'DOCUMENT_EXISTS');
    }
    final d = Map<String, Object?>.from(data);
    times(d, serverTimes);
    documents[path] = d;
    changed = true;
  }

  @override
  void update(
    String collection,
    SupplyDocument previous,
    Map<String, Object?> data, {
    Set<String> serverTimes = const {},
  }) {
    final d = documents['$collection/${previous.id}'];
    if (d == null) throw const SupplyException(409, 'DOCUMENT_MISSING');
    d.addAll(data);
    times(d, serverTimes);
    changed = true;
  }
}

Map<String, Object?> syntheticSupplyItem({int stock = 2, String unit = '瓶'}) =>
    {
      'name': 'Synthetic water',
      'unit': unit,
      'category': '食品飲水',
      'inventoryQty': stock,
      'totalRequestedQty': 0,
      'totalPledgedQty': 0,
      'unknownFutureField': 'preserve',
    };
