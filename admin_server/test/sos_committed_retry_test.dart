import 'package:test/test.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/sos/sos_event_store.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'support/memory_sos_store.dart';
import 'sos_event_service_test.dart' show command, code;

class ContentionStore extends MemorySosStore {
  String? fail;
  @override
  Future<T> transaction<T>(Future<T> Function(SosTransaction) action) {
    if (fail != null) return Future.error(SosException(409, fail!));
    return super.transaction(action);
  }
}

void main() {
  late ContentionStore store;
  late SosEventService service;
  late String bearer;
  setUp(() {
    store = ContentionStore()..documents['sos_events/event-1'] = syntheticSos();
    final sessions = AdminSessionStore();
    bearer = 'Bearer ${sessions.create(7)}';
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => true, {7}),
      writesEnabled: true,
    );
  });
  test(
    'exhausted contention resolves only a committed matching receipt',
    () async {
      await service.transition(bearer, command());
      store.fail = 'SOS_RETRY_REQUIRED';
      final before = store.commits;
      final result = await service.transition(bearer, command());
      expect(result['replayed'], true);
      expect(store.commits, before);
    },
  );
  test('contention without receipt remains retry required', () async {
    store.fail = 'SOS_RETRY_REQUIRED';
    await expectLater(
      service.transition(bearer, command()),
      throwsA(code('SOS_RETRY_REQUIRED')),
    );
    expect(store.commits, 0);
  });
  test('mismatching request cannot claim a committed receipt', () async {
    await service.transition(bearer, command());
    store.fail = 'SOS_RETRY_REQUIRED';
    await expectLater(
      service.transition(bearer, {...command(), 'note': 'different'}),
      throwsA(code('SOS_IDEMPOTENCY_CONFLICT')),
    );
  });
  test('unknown commit result never uses contention recovery', () async {
    store.fail = 'SOS_COMMIT_UNCONFIRMED';
    await expectLater(
      service.transition(bearer, command()),
      throwsA(code('SOS_COMMIT_UNCONFIRMED')),
    );
    expect(store.commits, 0);
  });
}
