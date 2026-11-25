import 'package:test/test.dart';
import 'package:admin_server/services/firebase/local_demo_scope.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/notifications/notification_bootstrap.dart';
import 'package:admin_server/services/notifications/notification_service.dart';
import 'package:admin_server/services/notifications/notification_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_notification_store.dart';

void main() {
  test('named demonstration DB requires exact local project and opt-in', () {
    expect(approvedEmulatorDatabase({}, 'demo-hucares-sos', '(default)'), true);
    expect(
      approvedEmulatorDatabase({}, 'demo-hucares-sos', 'puli-demo'),
      false,
    );
    expect(
      approvedEmulatorDatabase(
        {'LOCAL_DEMO_DATASET': 'puli'},
        'demo-hucares-sos',
        'puli-demo',
      ),
      true,
    );
    expect(
      localDemoResource(
        'projects/hucares-staging/databases/puli-demo/documents/users/x',
      ),
      false,
    );
    expect(
      localDemoResource(
        'projects/demo-other/databases/puli-demo/documents/users/x',
      ),
      false,
    );
  });
  test(
    'disabled notifications make no connection; cloud opt-in is rejected',
    () async {
      expect(await createLocalNotificationService({}), null);
      await expectLater(
        createLocalNotificationService({
          'LOCAL_NOTIFICATIONS_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'hucares-staging',
        }),
        throwsA(isA<NotificationException>()),
      );
    },
  );
  late FirebaseAdminFixture fixture;
  late MemoryNotificationStore store;
  late NotificationService service;
  setUp(() {
    fixture = FirebaseAdminFixture();
    store = MemoryNotificationStore(FirebaseAdminFixture.project);
    store.documents['users/resident'] = {
      'id': 'untrusted',
      'name': '合成居民',
      'email': 'demo@example.invalid',
      'phone': 'masked',
      'medical': 'forbidden',
    };
    service = NotificationService(
      store,
      NotificationPolicy(
        projectId: FirebaseAdminFixture.project,
        adminIds: {},
        broadcastAdminIds: {},
        firebaseAdmins: true,
      ),
      now: () => FirebaseAdminFixture.now,
    );
  });
  Map<String, dynamic> input([String audience = 'users']) => {
    'audience': audience,
    'recipientUids': audience == 'users' ? ['resident'] : [],
    'title': '合成測試',
    'body': '本機通知發布',
    'clientRequestId': 'step91-operation',
    'expiresAt': FirebaseAdminFixture.now
        .add(const Duration(days: 1))
        .toIso8601String(),
  };
  Future<FirebaseAdminPrincipal> actor() async {
    final auth = fixture.auth();
    try {
      return await auth.authenticate(
        fixture.bearer,
        permission: 'notifications.read',
      );
    } finally {
      auth.close();
    }
  }

  test(
    'Firebase actor UID, idempotent send, persisted publication without delivery claims',
    () async {
      final a = await actor();
      final one = await service.send(a, input());
      final two = await service.send(a, input());
      expect(one['messageId'], two['messageId']);
      expect(store.commits, 1);
      final logs = await service.sent(a, {});
      expect((logs['notifications'] as List).length, 1);
      final data = store.documents.entries
          .firstWhere((e) => e.key.startsWith('notification_sends/'))
          .value;
      expect(data['createdByAdminUid'], a.uid);
      expect(data['createdByAdminId'], null);
      expect(data['authSource'], 'firebase');
      expect(one['deliveryStatus'], 'not_tracked');
    },
  );
  test(
    'contact fields masked by permission; no profile id used as UID',
    () async {
      fixture.grants = {'notifications.read'};
      final page = await service.recipients(await actor(), {});
      final data = (page['recipients'] as List).single as Map;
      expect(data['uid'], 'resident');
      expect(data.containsKey('id'), false);
      expect(data.containsKey('email'), false);
      expect(data.containsKey('medical'), false);
    },
  );
  test(
    'broadcast needs separate role grant; legacy integer cannot impersonate Firebase',
    () async {
      fixture.grants = {'notifications.read', 'notifications.send'};
      final a = await actor();
      await expectLater(
        service.send(a, input('broadcast')),
        throwsA(isA<FirebaseAdminException>()),
      );
      await expectLater(
        service.send(7, input()),
        throwsA(isA<NotificationException>()),
      );
      expect(store.commits, 0);
    },
  );
  test(
    'revocation before commit and transaction failure leave no partial inbox or success record',
    () async {
      final a = await actor();
      await expectLater(
        service.send(
          a,
          input(),
          recheck: () async {
            throw const FirebaseAdminException(403, 'ADMIN_PERMISSION_DENIED');
          },
        ),
        throwsA(isA<FirebaseAdminException>()),
      );
      expect(store.commits, 0);
      store.failNextCommit = true;
      await expectLater(
        service.send(a, input()),
        throwsA(isA<NotificationException>()),
      );
      expect(store.documents.length, 1);
    },
  );
}
