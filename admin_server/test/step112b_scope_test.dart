import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_v2_scope.dart';

void main() {
  Map<String, dynamic> manifest() => {
    'schemaVersion': 2,
    'project': 'hucares-staging',
    'database': '(default)',
    'documents': [
      {
        'path': 'supply_items/exact',
        'operations': ['get', 'create', 'update'],
        'allowedFields': ['inventoryQty', 'name'],
        'allowedUpdateFields': ['inventoryQty'],
      },
      {
        'path': 'admin_notices/1234567890abcdef',
        'operations': ['get', 'create'],
        'allowedFields': ['wire'],
      },
    ],
  };
  test('unknown project, wildcard and DB rejected locally', () {
    for (final m in [
      {...manifest(), 'project': 'bitchat-android-disaster-app'},
      {...manifest(), 'database': 'other'},
      {
        ...manifest(),
        'documents': [
          {
            'path': 'supply_items/*',
            'allowedFields': [],
            'operations': ['create'],
          },
        ],
      },
    ]) {
      expect(
        () => StagingV2Transport(
          MockClient((_) async => http.Response('{}', 200)),
          m,
        ),
        throwsA(isA<StagingV2Failure>()),
      );
    }
  });
  test(
    'exact paths, fields, preconditions; no deletes and no SA Notice',
    () async {
      var calls = 0;
      final c = StagingV2Transport(
        MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
        manifest(),
      );
      Future<http.Response> send(
        String name,
        Map<String, dynamic> fields, {
        Map? precondition,
      }) => c.post(
        Uri.parse(
          'https://firestore.googleapis.com/v1/${StagingConfig.db}/documents:commit',
        ),
        body: jsonEncode({
          'writes': [
            {
              'update': {
                'name': '${StagingConfig.db}/documents/$name',
                'fields': fields,
              },
              if (precondition != null) 'currentDocument': precondition,
            },
          ],
        }),
      );
      for (final f in [
        () => send(
          'supply_items/other',
          {
            'inventoryQty': {'integerValue': '0'},
          },
          precondition: {'exists': false},
        ),
        () => send(
          'supply_items/exact',
          {
            'unapproved': {'integerValue': '0'},
          },
          precondition: {'exists': false},
        ),
        () => send('supply_items/exact', {
          'inventoryQty': {'integerValue': '0'},
        }),
        () => send(
          'supply_items/exact',
          {
            'name': {'stringValue': 'not-approved-update'},
          },
          precondition: {'exists': true},
        ),
        () => send(
          'admin_notices/1234567890abcdef',
          {
            'wire': {'bytesValue': 'AA=='},
          },
          precondition: {'exists': false},
        ),
      ]) {
        await expectLater(f(), throwsA(isA<StagingV2Failure>()));
      }
      expect(calls, 0);
      expect(
        (await send(
          'supply_items/exact',
          {
            'inventoryQty': {'integerValue': '0'},
          },
          precondition: {'exists': false},
        )).statusCode,
        200,
      );
      expect(calls, 1);
      c.close();
    },
  );
}
