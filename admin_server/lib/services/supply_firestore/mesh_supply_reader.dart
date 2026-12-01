import 'supply_store.dart';
import 'supply_service.dart' show supplyCount, supplyTime;

/// Existing Android exchange UUID normalization, not a new event identifier.
String? normalizeExchangeId(Object? raw) {
  if (raw is! String ||
      !RegExp(
        r'^(?:[a-fA-F0-9]{32}|[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12})$',
      ).hasMatch(raw)) {
    return null;
  }
  return raw.replaceAll('-', '').toLowerCase();
}

String canonicalExchangeId(String compact) =>
    '${compact.substring(0, 8)}-${compact.substring(8, 12)}-${compact.substring(12, 16)}-${compact.substring(16, 20)}-${compact.substring(20)}';

/// Read-only adapter over the existing Store. No new collection or transaction.
class MeshSupplyReader {
  final SupplyStore store;
  MeshSupplyReader(this.store);
  Future<Map<String, Object?>> read(Map<String, dynamic> input) async {
    final limit = input['limit'] ?? 25, token = input['pageToken'];
    if (input.keys.any((k) => !{'type', 'limit', 'pageToken'}.contains(k)) ||
        limit is! int ||
        limit < 1 ||
        limit > 100 ||
        (token != null &&
            (token is! String ||
                token.isEmpty ||
                token.length > 8192 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(token)))) {
      throw const SupplyException(400, 'MESH_SUPPLY_QUERY_INVALID');
    }
    final page = await store.list(
      'mesh_supply_packets',
      limit: limit,
      pageToken: token as String?,
    );
    final cache = <String, Future<SupplyDocument?>>{};
    Future<SupplyDocument?> get(String c, String id) =>
        cache.putIfAbsent('$c/$id', () => store.get(c, id));
    final result = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final document in page.documents) {
      final d = document.data;
      final quality = <String>[];
      final exchange = normalizeExchangeId(d['exchangeId']);
      final action = d['action'];
      final origin = d['originPeerId'];
      final validIdentity =
          d['schemaVersion'] == 1 &&
          d['packetId'] == document.id &&
          RegExp(r'^[a-f0-9]{32}$').hasMatch(document.id) &&
          d['exchangeId'] is String &&
          RegExp(r'^[a-f0-9]{32}$').hasMatch(d['exchangeId'] as String) &&
          {'request', 'offer'}.contains(action) &&
          origin is String &&
          RegExp(r'^[a-f0-9]{16}$').hasMatch(origin);
      if (!validIdentity) quality.add('packet_identity_invalid');
      final qty = supplyCount(d['quantity']);
      final quantity = qty != null && qty > 0 && qty <= 4294967295 ? qty : null;
      if (quantity == null) quality.add('quantity_invalid');
      final itemId = supplyId(d['itemId']) ? d['itemId'] as String : null;
      final unit = d['unit'] is String && (d['unit'] as String).isNotEmpty
          ? d['unit'] as String
          : null;
      if (itemId == null || unit == null) quality.add('item_or_unit_missing');
      final key = validIdentity
          ? '$action/$origin/$exchange'
          : 'invalid/${document.id}';
      SupplyDocument? online;
      var match = 'not_found';
      String? collection;
      if (validIdentity && exchange != null) {
        collection = action == 'request' ? 'supply_requests' : 'supply_pledges';
        final candidates = await Future.wait([
          get(collection, canonicalExchangeId(exchange)),
          get(collection, exchange),
        ]);
        final found = candidates.whereType<SupplyDocument>().toList();
        if (found.length > 1) {
          match = 'ambiguous';
          quality.add('multiple_online_documents');
        } else if (found.length == 1) {
          online = found.single;
          match =
              online.data['itemId'] == itemId &&
                  online.data['unit'] == unit &&
                  online.data[action == 'request' ? 'quantity' : 'qty'] ==
                      quantity
              ? 'matched'
              : 'online_changed';
          if (match == 'online_changed') quality.add('online_payload_differs');
        }
      }
      final uid = online != null && supplyId(online.data['userId'])
          ? online.data['userId']
          : null;
      final created = supplyTime(d['createdAt']),
          uploaded = supplyTime(d['uploadedAt']);
      if (created == null || uploaded == null) {
        quality.add('time_missing_or_invalid');
      }
      result.add({
        'packetId': document.id,
        'exchangeId': exchange,
        'action': {'request', 'offer'}.contains(action) ? action : null,
        'originPeerId': origin is String ? origin : null,
        'dedupKey': key,
        'duplicateOnPage': !seen.add(key),
        'itemId': itemId,
        'itemName': d['itemName'] is String ? d['itemName'] : null,
        'quantity': quantity,
        'unit': unit,
        'createdAt': created,
        'uploadedAt': uploaded,
        'gatewayUid': supplyId(d['gatewayUid']) ? d['gatewayUid'] : null,
        'onlineMatch': match,
        'onlineRecord': online == null
            ? null
            : {
                'collection': collection,
                'id': online.id,
                'userId': uid,
                'userName': online.data['userName'] is String
                    ? online.data['userName']
                    : null,
                'status': online.data['status'] is String
                    ? online.data['status']
                    : null,
                'quantity': supplyCount(
                  online.data[action == 'request' ? 'quantity' : 'qty'],
                ),
              },
        'ownerResolution': uid == null
            ? 'unknown'
            : 'online_document_declared_uid',
        'senderUidVerified': false,
        'verification': 'gateway_reported_not_server_verified',
        'source': 'mesh_supply_packets',
        'readOnly': true,
        'dataQuality': quality,
      });
    }
    return {
      'data': result,
      'collection': 'mesh_supply_packets',
      'source': 'firestore',
      'nextPageToken': page.nextPageToken,
      'scannedCount': page.documents.length,
      'pagination': 'source_page',
      'deduplicationScope': 'page_and_loaded_client_pages',
      'semantics': 'transport_records_not_inventory',
      'inventoryEffects': 'none',
    };
  }
}
