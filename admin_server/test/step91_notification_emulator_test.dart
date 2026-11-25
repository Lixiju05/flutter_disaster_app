import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/notifications/notification_store.dart';

void main() {
  test(
    'local actual Firestore notification transaction handles missing documents, persists and rolls back',
    () async {
      if (Platform.environment['SOS_TEST_EMULATOR_HOST'] != '127.0.0.1:9099') {
        throw StateError('LOCAL_EMULATOR_REQUIRED');
      }
      final client = http.Client();
      final store = FirestoreNotificationStore(
        'demo-hucares-sos',
        client,
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      final id = 'step91-${DateTime.now().microsecondsSinceEpoch}';
      final path = 'broadcasts/$id';
      try {
        await store.transaction((tx) async {
          expect(await tx.get(path), null);
          tx.create(path, {
            'title': 'synthetic publication',
            'createdAt': DateTime.now().toUtc(),
          });
          tx.create('notification_sends/$id', {'status': 'published'});
        });
        expect((await store.get(path))?.data['title'], 'synthetic publication');
        await expectLater(
          store.transaction((tx) async {
            await tx.get(path);
            tx.create('broadcasts/$id-rollback', {'title': 'must not persist'});
            throw StateError('abort');
          }),
          throwsStateError,
        );
        expect(await store.get('broadcasts/$id-rollback'), null);
      } finally {
        client.close();
      }
    },
  );
  test(
    'local resources reject remote hosts, unknown databases, and unknown collections',
    () async {
      final c = MockClient(
        (r) async => throw StateError('network must not occur'),
      );
      expect(
        () => FirestoreNotificationStore(
          'hucares-staging',
          c,
          emulator: Uri.parse('http://127.0.0.1:9099'),
        ),
        throwsArgumentError,
      );
      expect(
        () => FirestoreNotificationStore(
          'demo-hucares-sos',
          c,
          databaseId: 'unknown',
          emulator: Uri.parse('http://127.0.0.1:9099'),
        ),
        throwsArgumentError,
      );
      final s = FirestoreNotificationStore(
        'demo-hucares-sos',
        c,
        emulator: Uri.parse('http://127.0.0.1:9099'),
      );
      await expectLater(
        s.get('admin_roles/someone'),
        throwsA(isA<NotificationException>()),
      );
      c.close();
    },
  );
  test('local notification timeout has no fake published response', () async {
    final store = FirestoreNotificationStore(
      'demo-hucares-sos',
      MockClient((r) async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return http.Response(jsonEncode({}), 200);
      }),
      timeout: const Duration(milliseconds: 1),
      emulator: Uri.parse('http://127.0.0.1:9099'),
    );
    await expectLater(
      store.get('broadcasts/test'),
      throwsA(
        isA<NotificationException>().having(
          (e) => e.code,
          'code',
          'FIRESTORE_UNCONFIRMED',
        ),
      ),
    );
    store.client.close();
  });
}
