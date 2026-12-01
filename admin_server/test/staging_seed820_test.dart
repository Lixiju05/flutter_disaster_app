import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import '../bin/firebase_staging_seed820.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';

void main() {
  final source = File(
    'docs/examples/step8_20_staging_data_proposal.json',
  ).readAsStringSync();
  test(
    'approved payload is exact, zero stock, no unknown project or fields',
    () {
      final docs = approved820Documents(source);
      expect(docs, hasLength(14));
      for (final replacement in [
        source.replaceFirst('hucares-staging', 'bitchat-android-disaster-app'),
        source.replaceFirst('STAGING-ONLY', 'unknown'),
        source.replaceFirst('"maxDocuments": 14', '"maxDocuments": 15'),
      ]) {
        expect(
          () => approved820Documents(replacement),
          throwsA(isA<StagingFailure>()),
        );
      }
    },
  );
  for (final mode in [
    'ok',
    'existing',
    'read_denied',
    'race',
    'write_denied',
    'timeout',
    'readback_wrong',
    'bad_ack',
  ]) {
    test('atomic create-only 14: $mode', () async {
      final docs = approved820Documents(source);
      var reads = 0, writes = 0;
      final states = <String>[];
      final reader = MockClient((r) async {
        reads++;
        expect(r.url.host, 'firestore.googleapis.com');
        expect(r.url.path, '/v1/${StagingConfig.db}/documents:batchGet');
        expect(r.followRedirects, false);
        if (mode == 'read_denied') return http.Response('{}', 403);
        final names = (jsonDecode(r.body)['documents'] as List).cast<String>();
        expect(names, hasLength(14));
        return http.Response(
          jsonEncode([
            for (var k = 0; k < 14; k++)
              if ((reads == 1 && mode == 'existing' && k == 0) || reads > 1)
                {
                  'found': {
                    'name': names[k],
                    'fields': reads > 1 && mode == 'readback_wrong' && k == 0
                        ? {}
                        : docs[k]['fields'],
                  },
                }
              else
                {'missing': names[k]},
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final writer = MockClient((r) async {
        writes++;
        expect(r.url.path, '/v1/${StagingConfig.db}/documents:commit');
        expect(r.followRedirects, false);
        final body = jsonDecode(r.body) as Map;
        expect(body.keys, ['writes']);
        final batch = body['writes'] as List;
        expect(batch, hasLength(14));
        for (var k = 0; k < 14; k++) {
          expect(batch[k]['currentDocument'], {'exists': false});
          expect(batch[k]['update']['fields'], docs[k]['fields']);
        }
        if (mode == 'timeout') throw const SocketException('synthetic-secret');
        if (mode == 'race') return http.Response('{}', 409);
        if (mode == 'write_denied') return http.Response('{}', 403);
        if (mode == 'bad_ack') return http.Response('private-not-json', 200);
        return http.Response(
          jsonEncode({
            'writeResults': List.filled(14, {}),
            'commitTime': '2026-11-23T00:00:00Z',
          }),
          200,
        );
      });
      try {
        final future = createApproved820(
          reader,
          writer,
          docs,
          recordState: states.add,
        );
        if (mode == 'ok') {
          final result = await future;
          expect(result['status'], 'created_and_verified');
          expect(result['stockQtyAdded'], 0);
          expect(reads, 2);
          expect(writes, 1);
        } else {
          await expectLater(future, throwsA(isA<StagingFailure>()));
          expect(writes, mode == 'existing' || mode == 'read_denied' ? 0 : 1);
          expect(states, isNot(contains('created_and_verified')));
        }
      } finally {
        reader.close();
        writer.close();
      }
    });
  }
}
