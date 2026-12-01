import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/admin_session_store.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'support/memory_sos_store.dart';
import 'sos_event_service_test.dart' show code;

void main() {
  const db = 'projects/demo-hucares-sos/databases/(default)';
  const readTime = '2026-11-22T00:00:00.000Z';
  late List<http.Request> requests;
  late SosEventService service;
  late FirestoreSosEventStore store;
  late String bearer;
  var mode = 'ok';
  Map<String, Object?> data(String id) {
    final d = syntheticSos()..['sosEventId'] = id;
    d['privateNote'] = 'MUST_NOT_LEAK';
    (d['handling'] as Map)['status'] = id == 'event-a'
        ? 'completed'
        : 'pending';
    return d;
  }

  setUp(() {
    requests = [];
    mode = 'ok';
    store = FirestoreSosEventStore(
      'demo-hucares-sos',
      MockClient((request) async {
        requests.add(request);
        expect(request.url.host, 'firestore.googleapis.com');
        if (mode == 'error') return http.Response('private-MUST_NOT_LEAK', 500);
        if (mode == 'index') {
          return http.Response(
            '{"error":{"status":"FAILED_PRECONDITION","message":"MUST_NOT_LEAK"}}',
            400,
          );
        }
        if (mode == 'denied') return http.Response('MUST_NOT_LEAK', 403);
        if (mode == 'timeout') {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (request.method == 'GET') {
          if (request.url.path.endsWith('/absent')) {
            return http.Response('{}', 404);
          }
          return http.Response(
            jsonEncode({
              'name': '$db/documents/sos_events/event-a',
              'fields': encodeFirestoreFields(data('event-a')),
            }),
            200,
          );
        }
        expect(request.method, 'POST');
        expect(request.url.path.endsWith(':runQuery'), true);
        final body = jsonDecode(request.body) as Map;
        if (!body.containsKey('readTime')) {
          return http.Response(
            jsonEncode([
              {'readTime': readTime},
            ]),
            200,
          );
        }
        if (mode == 'expired') {
          return http.Response('{"error":{"status":"INVALID_ARGUMENT"}}', 400);
        }
        if (mode == 'malformed') {
          return http.Response(
            jsonEncode([
              {
                'readTime': readTime,
                'document': {
                  'name':
                      'projects/other-project/databases/(default)/documents/sos_events/event-a',
                  'fields': {},
                },
              },
            ]),
            200,
          );
        }
        if (mode == 'empty') {
          return http.Response(
            jsonEncode([
              {'readTime': readTime},
            ]),
            200,
          );
        }
        final q = body['structuredQuery'] as Map;
        final select = (q['select']['fields'] as List)
            .map((f) => f['fieldPath'])
            .toList();
        expect(select, contains('resident.reportedAt'));
        expect(select, isNot(contains('privateNote')));
        final order = q['orderBy'] as List;
        expect(order, [
          {
            'field': {'fieldPath': 'resident.reportedAt'},
            'direction': 'DESCENDING',
          },
          {
            'field': {'fieldPath': '__name__'},
            'direction': 'DESCENDING',
          },
        ]);
        var ids = ['event-c', 'event-b', 'event-a'];
        if (q.containsKey('where')) {
          final filter = q['where'] as Map;
          final filters = filter.containsKey('compositeFilter')
              ? filter['compositeFilter']['filters'] as List
              : [filter];
          for (final f in filters) {
            final ff = f['fieldFilter'];
            final field = ff['field']['fieldPath'];
            final value = ff['value']['stringValue'];
            ids = ids
                .where(
                  (id) => field == 'handling.status'
                      ? (data(id)['handling'] as Map)['status'] == value
                      : (data(id)['resident'] as Map)['state'] == value,
                )
                .toList();
          }
        }
        if (q.containsKey('startAt')) {
          expect(q['startAt']['before'], false);
          final values = q['startAt']['values'] as List;
          expect(values.first, {'timestampValue': '2026-11-19T00:00:00.000Z'});
          final id = (values[1]['referenceValue'] as String).split('/').last;
          ids = ids.skip(ids.indexOf(id) + 1).toList();
        }
        return http.Response(
          jsonEncode([
            for (final id in ids.take(q['limit'] as int))
              {
                'readTime': readTime,
                'document': {
                  'name': '$db/documents/sos_events/$id',
                  'fields': encodeFirestoreFields(data(id)),
                },
              },
          ]),
          200,
        );
      }),
      allowWrites: false,
      timeout: const Duration(milliseconds: 40),
    );
    final sessions = AdminSessionStore();
    bearer = 'Bearer ${sessions.create(7)}';
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => true, {7}),
      readsEnabled: true,
    );
  });
  tearDown(() => store.close());
  test(
    'REST read-only queries bind snapshot/cursor/filter and apply masks',
    () async {
      final input = {
        'type': 'getSosEvents',
        'limit': 1,
        'handlingStatus': 'pending',
        'residentState': 'active',
      };
      final first = await service.read(bearer, input);
      expect((first['events'] as List).single['sosEventId'], 'event-c');
      expect(
        (first['events'] as List).single.containsKey('privateNote'),
        false,
      );
      final second = await service.read(bearer, {
        ...input,
        'pageToken': first['nextPageToken'],
      });
      expect((second['events'] as List).single['sosEventId'], 'event-b');
      expect(second['nextPageToken'], isNull);
      expect(requests.length, 3); // snapshot probe + two source pages
      for (final r in requests.skip(1)) {
        expect(jsonDecode(r.body)['readTime'], readTime);
      }
      final count = requests.length;
      await expectLater(
        service.read(bearer, {
          ...input,
          'limit': 2,
          'pageToken': first['nextPageToken'],
        }),
        throwsA(code('SOS_INVALID_PAGE_TOKEN')),
      );
      expect(requests.length, count);
    },
  );
  test(
    'single GET requests field mask, excludes sensitive output and handles 404',
    () async {
      final result = await service.read(bearer, {
        'type': 'getSosEventById',
        'sosEventId': 'event-a',
      });
      expect(requests.single.method, 'GET');
      expect(
        requests.single.url.queryParametersAll['mask.fieldPaths'],
        contains('handling.status'),
      );
      expect((result['event'] as Map).containsKey('privateNote'), false);
      await expectLater(
        service.read(bearer, {
          'type': 'getSosEventById',
          'sosEventId': 'absent',
        }),
        throwsA(code('SOS_NOT_FOUND')),
      );
    },
  );
  test('empty server snapshot yields empty array', () async {
    mode = 'empty';
    final result = await service.read(bearer, {'type': 'getSosEvents'});
    expect(result['events'], isEmpty);
    expect(result['nextPageToken'], isNull);
  });
  for (final pair in {
    'error': 'SOS_STORE_UNAVAILABLE',
    'denied': 'SOS_FIRESTORE_AUTHORIZATION_FAILED',
    'index': 'SOS_QUERY_INDEX_REQUIRED',
    'malformed': 'SOS_STORE_RESPONSE_INVALID',
    'expired': 'SOS_PAGE_TOKEN_EXPIRED',
    'timeout': 'SOS_STORE_UNAVAILABLE',
  }.entries) {
    test('upstream ${pair.key} is explicit and redacted', () async {
      mode = pair.key;
      await expectLater(
        service.read(bearer, {'type': 'getSosEvents'}),
        throwsA(code(pair.value)),
      );
    });
  }
  test(
    'read-only transport refuses transaction before sending any request',
    () async {
      await expectLater(
        store.transaction((tx) async => null),
        throwsA(code('SOS_WRITES_DISABLED')),
      );
      expect(requests, isEmpty);
    },
  );
  test('action query uses scoped parent, masks and actedAt ordering', () async {
    store.close();
    final sessions = AdminSessionStore();
    final client = MockClient((r) async {
      if (r.method == 'GET') {
        return http.Response(
          jsonEncode({
            'name': '$db/documents/sos_events/event-a',
            'fields': encodeFirestoreFields(data('event-a')),
          }),
          200,
        );
      }
      expect(r.url.path, '/v1/$db/documents/sos_events/event-a:runQuery');
      final body = jsonDecode(r.body);
      if (!body.containsKey('readTime')) {
        return http.Response(
          jsonEncode([
            {'readTime': readTime},
          ]),
          200,
        );
      }
      final q = body['structuredQuery'];
      expect(q['from'], [
        {'collectionId': 'actions'},
      ]);
      expect(q['orderBy'][0], {
        'field': {'fieldPath': 'actedAt'},
        'direction': 'DESCENDING',
      });
      expect(
        (q['select']['fields'] as List).map((f) => f['fieldPath']),
        contains('actorAdminId'),
      );
      return http.Response(
        jsonEncode([
          {
            'readTime': readTime,
            'document': {
              'name': '$db/documents/sos_events/event-a/actions/op-a',
              'fields': encodeFirestoreFields({
                'schemaVersion': 1,
                'sosEventId': 'event-a',
                'operationId': 'op-a',
                'actorAdminId': 7,
                'action': 'startSosEventProcessing',
                'fromStatus': 'pending',
                'toStatus': 'processing',
                'fromVersion': 0,
                'toVersion': 1,
                'actedAt': DateTime.utc(2026, 11, 22),
                'private': 'MUST_NOT_LEAK',
              }),
            },
          },
        ]),
        200,
      );
    });
    store = FirestoreSosEventStore(
      'demo-hucares-sos',
      client,
      allowWrites: false,
    );
    service = SosEventService(
      store,
      SosAdminGuard(sessions, (_) async => true, {7}),
      readsEnabled: true,
    );
    final result = await service.read('Bearer ${sessions.create(7)}', {
      'type': 'getSosEventActions',
      'sosEventId': 'event-a',
    });
    expect((result['actions'] as List).single['operationId'], 'op-a');
    expect((result['actions'] as List).single.containsKey('private'), false);
  });
}
