import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';

void main() {
  for (final first in [429, 500, 503]) {
    test(
      'bounded GET recovers from $first without fake empty response',
      () async {
        var calls = 0;
        final c = MockClient((r) async {
          calls++;
          return http.Response(
            jsonEncode(
              calls == 1
                  ? {
                      'error': {'status': 'UNAVAILABLE'},
                    }
                  : {'ok': true},
            ),
            calls == 1 ? first : 200,
          );
        });
        final s = FirestoreSupplyStore(project: 'demo-hucares-sos', reader: c);
        expect(
          await s.request(
            'GET',
            'projects/demo-hucares-sos/databases/(default)/documents/supply_items/test',
          ),
          {'ok': true},
        );
        expect(calls, 2);
        s.close();
      },
    );
  }
  for (final code in [401, 403, 400]) {
    test('permission/invalid reads $code are not retried', () async {
      var calls = 0;
      final c = MockClient((r) async {
        calls++;
        return http.Response(
          jsonEncode({
            'error': {
              'status': code == 400 ? 'INVALID_ARGUMENT' : 'PERMISSION_DENIED',
            },
          }),
          code,
        );
      });
      final s = FirestoreSupplyStore(project: 'demo-hucares-sos', reader: c);
      await expectLater(
        s.request(
          'GET',
          'projects/demo-hucares-sos/databases/(default)/documents/supply_items/test',
        ),
        throwsA(isA<SupplyException>()),
      );
      expect(calls, 1);
      s.close();
    });
  }
  test(
    'persistent failure remains error after exactly two read attempts',
    () async {
      var calls = 0;
      final c = MockClient((r) async {
        calls++;
        return http.Response('{"error":{"status":"UNAVAILABLE"}}', 503);
      });
      final s = FirestoreSupplyStore(project: 'demo-hucares-sos', reader: c);
      await expectLater(
        s.request(
          'GET',
          'projects/demo-hucares-sos/databases/(default)/documents/supply_items/test',
        ),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'SUPPLY_STORE_UNAVAILABLE',
          ),
        ),
      );
      expect(calls, 2);
      s.close();
    },
  );
  for (final rpc in ['beginTransaction', 'commit']) {
    test('$rpc never gets automatic transport retry', () async {
      var calls = 0;
      final c = MockClient((r) async {
        calls++;
        return http.Response('{"error":{"status":"UNAVAILABLE"}}', 503);
      });
      final s = FirestoreSupplyStore(
        project: 'demo-hucares-sos',
        reader: c,
        writer: c,
      );
      await expectLater(
        s.request(
          'POST',
          'projects/demo-hucares-sos/databases/(default)/documents:$rpc',
          body: {},
          transaction: true,
          commit: rpc == 'commit',
        ),
        throwsA(isA<SupplyException>()),
      );
      expect(calls, 1);
      s.close();
    });
  }
}
