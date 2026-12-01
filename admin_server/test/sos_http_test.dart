import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:admin_server/database/database_service.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/isolated_request_pool.dart';
import '../bin/admin_server.dart' as api;
import 'support/memory_sos_store.dart';
import 'sos_event_service_test.dart' show command;

void main() {
  late Database db;
  late HttpServer server;
  late HttpClient client;
  late Future<void> serving;
  late MemorySosStore store;
  late String token;
  setUp(() async {
    db = sqlite3.openInMemory();
    db.execute('CREATE TABLE admins(id INTEGER PRIMARY KEY)');
    db.execute('INSERT INTO admins VALUES(7),(8)');
    DatabaseService.instance = DatabaseService(db);
    token = api.adminSessions.create(7);
    store = MemorySosStore()..documents['sos_events/event-1'] = syntheticSos();
    api.sosEventService = SosEventService(
      store,
      SosAdminGuard(
        api.adminSessions,
        (id) async =>
            db.select('SELECT id FROM admins WHERE id=?', [id]).isNotEmpty,
        {7},
      ),
      writesEnabled: true,
      readsEnabled: true,
    );
    api.sosRequests = IsolatedRequestPool(maxConcurrent: 4);
    api.firebaseUsersRequests = IsolatedRequestPool();
    api.firebaseReportsRequests = IsolatedRequestPool();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serving = api.serveRequests(server);
    client = HttpClient();
  });
  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
    await serving;
    api.sosEventService = null;
    db.dispose();
  });
  Future<(int, Map)> post(Map<String, dynamic> body, {String? session}) async {
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:${server.port}'),
    );
    req.headers.contentType = ContentType.json;
    if (session != null) req.headers.set('Authorization', 'Bearer $session');
    req.write(jsonEncode(body));
    final res = await req.close();
    return (
      res.statusCode,
      jsonDecode(await utf8.decoder.bind(res).join()) as Map,
    );
  }

  test(
    'real isolated HTTP route preserves response and requires live Session/account/policy',
    () async {
      expect((await post(command())).$1, 401);
      expect(
        (await post(command(), session: api.adminSessions.create(8))).$1,
        403,
      );
      final result = await post(command(), session: token);
      expect(result.$1, 200);
      expect(result.$2['source'], 'firestore');
      expect(result.$2['data']['handlingStatus'], 'processing');
      expect(
        (await post(command(), session: token)).$2['data']['replayed'],
        true,
      );
      db.execute('DELETE FROM admins WHERE id=7');
      expect((await post(command(), session: token)).$1, 403);
    },
  );
  test(
    'disabled SOS fails closed and leaves SQLite schema untouched',
    () async {
      api.sosEventService = null;
      final result = await post(command(), session: token);
      expect(result.$1, 503);
      expect(result.$2['code'], 'SOS_DISABLED');
      expect(
        db
            .select("SELECT name FROM sqlite_master WHERE type='table'")
            .map((r) => r['name']),
        ['admins'],
      );
      expect(store.calls, 0);
    },
  );
  test(
    'slow cloud transaction does not queue another management request',
    () async {
      final gate = Completer<void>();
      store.waitBeforeTransaction = gate.future;
      final slow = post(command(), session: token);
      while (api.sosRequests.active == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      try {
        final fast = await post({
          'type': 'getServiceStatus',
        }).timeout(const Duration(seconds: 2));
        expect(fast.$1, 200);
        expect(store.commits, 0);
      } finally {
        gate.complete();
      }
      expect((await slow).$1, 200);
    },
  );
  test(
    'all three read routes authenticate and return the common envelope',
    () async {
      for (final input in [
        {
          'type': 'getSosEvents',
          'handlingStatus': 'pending',
          'residentState': 'active',
        },
        {'type': 'getSosEventById', 'sosEventId': 'event-1'},
        {'type': 'getSosEventActions', 'sosEventId': 'event-1'},
      ]) {
        expect((await post(input)).$1, 401);
        expect(
          (await post(input, session: api.adminSessions.create(8))).$1,
          403,
        );
        final result = await post(input, session: token);
        expect(result.$1, 200);
        expect(result.$2['success'], true);
        expect(result.$2['source'], 'firestore');
      }
      expect(store.commits, 0);
    },
  );
}
