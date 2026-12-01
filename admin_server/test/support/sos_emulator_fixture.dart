import 'dart:math';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields, decodeFirestoreFields;
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'memory_sos_store.dart';

/// Test transport refuses credentials, redirects and any non-local destination.
class SosEmulatorClient extends http.BaseClient {
  final http.Client _inner = http.Client();
  final String project;
  SosEmulatorClient({this.project = 'demo-hucares-sos'}) {
    if (!RegExp(r'^demo-[a-z0-9-]+$').hasMatch(project)) {
      throw ArgumentError('Demo project required');
    }
  }
  int requests = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.scheme != 'http' ||
        request.url.host != '127.0.0.1' ||
        request.url.port != 9099 ||
        request.url.userInfo.isNotEmpty ||
        !request.url.path.startsWith(
          '/v1/projects/$project/databases/(default)/documents',
        ) ||
        request.headers.keys.any((k) => k.toLowerCase() == 'authorization')) {
      throw StateError(
        'Emulator test must use only demo project at 127.0.0.1:9099 without credentials',
      );
    }
    request.followRedirects = false;
    requests++;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class SosEmulatorFixture {
  static const db = 'projects/demo-hucares-sos/databases/(default)';
  final String project;
  SosEmulatorFixture({this.project = 'demo-hucares-sos'});
  String get database => 'projects/$project/databases/(default)';
  late final client = SosEmulatorClient(project: project);
  final sessions = AdminSessionStore();
  final Set<String> ids = {};
  final prefix =
      'emu-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
  late final store = FirestoreSosEventStore(
    project,
    client,
    emulator: Uri.parse('http://127.0.0.1:9099'),
  );
  late final service = SosEventService(
    store,
    SosAdminGuard(sessions, (_) async => true, {7, 8}),
    readsEnabled: true,
    writesEnabled: true,
  );
  late final bearer = 'Bearer ${sessions.create(7)}';
  Uri endpoint(String suffix) =>
      Uri.parse('http://127.0.0.1:9099/v1/$database/documents$suffix');
  Future<String> seed(
    String suffix, {
    String status = 'pending',
    String state = 'active',
    DateTime? time,
  }) async {
    final id = '$prefix-$suffix';
    ids.add(id);
    final data = syntheticSos()..['sosEventId'] = id;
    (data['handling'] as Map)['status'] = status;
    (data['resident'] as Map)['state'] = state;
    (data['resident'] as Map)['reportedAt'] =
        time ?? DateTime.utc(2026, 11, 22);
    final response = await client
        .post(
          endpoint(':commit'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'writes': [
              {
                'update': {
                  'name': '$database/documents/sos_events/$id',
                  'fields': encodeFirestoreFields(data),
                },
                'currentDocument': {'exists': false},
              },
            ],
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError(
        'Emulator synthetic seed failed: ${response.statusCode}',
      );
    }
    return id;
  }

  Map<String, dynamic> command(
    String id, {
    String request = 'start',
    int version = 0,
    bool complete = false,
  }) => {
    'type': complete ? 'completeSosEventProcessing' : 'startSosEventProcessing',
    'sosEventId': id,
    'expectedVersion': version,
    'clientRequestId': request,
  };
  Future<Map<String, Object?>> saved(String id) async {
    if (!ids.contains(id)) throw StateError('Not an owned synthetic event');
    final response = await client
        .get(endpoint('/sos_events/$id'))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) throw StateError('Emulator read failed');
    return decodeFirestoreFields(jsonDecode(response.body)['fields'] as Map);
  }

  Future<List<Map<String, Object?>>> actions(String id) async {
    if (!ids.contains(id)) throw StateError('Not an owned synthetic event');
    final response = await client
        .get(endpoint('/sos_events/$id/actions'))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('Emulator actions read failed');
    }
    return [
      for (final raw in jsonDecode(response.body)['documents'] as List? ?? [])
        decodeFirestoreFields(raw['fields'] as Map),
    ];
  }

  Future<void> close() async {
    try {
      for (final id in ids) {
        for (final data in await actions(id)) {
          final op = data['operationId'];
          if (op is! String || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(op)) {
            throw StateError('Unexpected synthetic action identity');
          }
          await client
              .delete(endpoint('/sos_events/$id/actions/$op'))
              .timeout(const Duration(seconds: 5));
        }
        await client
            .delete(endpoint('/sos_events/$id'))
            .timeout(const Duration(seconds: 5));
      }
    } finally {
      store.close();
    }
  }
}
