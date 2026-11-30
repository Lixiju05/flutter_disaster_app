import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/staging_ui_acceptance.dart';

void main() {
  late Directory temp;
  late Map<String, dynamic> m;
  late StagingUiAcceptance gate;
  const run = 'stg112d-20261128-0123456789';
  const admin = 'QYsLYnYy0kZKbkGGRVFVIUcyGxs1';
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('step112d-gate-');
    m = {
      'schemaVersion': 2,
      'project': 'hucares-staging',
      'database': '(default)',
      'approvedBy': 'user-step112d',
      'runId': run,
      'identities': {
        'adminUid': admin,
        'residentUid': 'vF4DxoIpCTa1ih7nnRyz7iJyGOr2',
      },
      'uiCases': {
        'sosId': '$run-sosId',
        'conflictSosId': '$run-conflictSosId',
        'healthUid': '$run-healthUid',
        'requestId': '$run-requestId',
        'pledgeId': '$run-pledgeId',
        'itemId': '$run-itemId',
      },
      'documents': <dynamic>[],
    };
    gate = StagingUiAcceptance(
      File('${temp.path}/manifest.json'),
      m,
      MockClient((r) async {
        expect(r.url.host, 'firestore.googleapis.com');
        expect(
          r.url.path,
          contains('/projects/hucares-staging/databases/(default)/documents/'),
        );
        return http.Response('{}', 404);
      }),
    );
  });
  tearDown(() async {
    gate.reader.close();
    for (final f in temp.listSync()) {
      if (f is File) await f.delete();
    }
    await temp.delete();
  });
  Map<String, dynamic> op(String id) => {
    'type': 'startSosEventProcessing',
    'sosEventId': '$run-sosId',
    'expectedVersion': 0,
    'clientRequestId': id,
  };
  test('foreign project/database/run/case rejected without IO', () {
    for (final pair in [
      ('project', 'bitchat-android-disaster-app'),
      ('database', 'other'),
      ('runId', 'unknown'),
    ]) {
      expect(
        () => StagingUiAcceptance.validate({...m, pair.$1: pair.$2}),
        throwsA(anything),
      );
    }
  });
  test('only exact admin and exact synthetic cases accepted', () async {
    await expectLater(
      gate.registerBusiness('resident', op('operation_001')),
      throwsA(anything),
    );
    await expectLater(
      gate.registerBusiness(admin, {
        ...op('operation_002'),
        'sosEventId': 'other',
      }),
      throwsA(anything),
    );
    expect(m['documents'], isEmpty);
  });
  test(
    'same operation replay does not add scope; changed body rejected',
    () async {
      await gate.registerBusiness(admin, op('operation_001'));
      await gate.registerBusiness(admin, op('operation_001'));
      expect(m['documents'], hasLength(1));
      await expectLater(
        gate.registerBusiness(admin, {
          ...op('operation_001'),
          'expectedVersion': 1,
        }),
        throwsA(anything),
      );
    },
  );
  test('concurrent registration preserves both journal entries', () async {
    await Future.wait([
      gate.registerBusiness(admin, op('operation_001')),
      gate.registerBusiness(admin, op('operation_002')),
    ]);
    expect((m['registeredOperations'] as Map).length, 2);
    expect(jsonDecode(gate.file.readAsStringSync())['documents'], hasLength(2));
  });
  test('failed registration does not retain partial scope', () async {
    await expectLater(
      gate.registerBusiness(admin, {
        'type': 'issueInventory',
        'requestId': 'other',
        'itemId': '$run-itemId',
        'qty': 1,
        'clientRequestId': 'operation_003',
      }),
      throwsA(anything),
    );
    expect(m['documents'], isEmpty);
  });
  test('existing target never granted create scope', () async {
    gate.reader.close();
    gate = StagingUiAcceptance(
      gate.file,
      m,
      MockClient((_) async => http.Response('{}', 200)),
    );
    await expectLater(
      gate.registerBusiness(admin, op('operation_001')),
      throwsA(anything),
    );
    expect(m['documents'], isEmpty);
  });
  test('unapproved API and quantities rejected', () async {
    for (final b in [
      {'type': 'allocate'},
      {
        'type': 'confirmSupplyPledgeReceipt',
        'pledgeId': '$run-pledgeId',
        'receivedQty': 5,
      },
      {'type': 'issueInventory', 'requestId': '$run-requestId', 'qty': 4},
    ]) {
      await expectLater(
        gate.registerBusiness(admin, {
          ...b,
          'clientRequestId': 'operation_001',
        }),
        throwsA(anything),
      );
    }
    expect(m['documents'], isEmpty);
  });
  test('notice empty, excessive or malformed batches rejected', () async {
    for (final plans in [
      [],
      [{}, {}, {}],
      [
        {'id': 'bad'},
      ],
    ]) {
      await expectLater(gate.registerNotice(admin, plans), throwsA(anything));
    }
    expect(m['documents'], isEmpty);
  });
}
