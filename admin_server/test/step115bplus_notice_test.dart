import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/deployment/controlled_staging.dart';
import 'package:admin_server/deployment/controlled_notice.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;
import '../../lib/admin_APP/services/admin_notice/notice_wire.dart';
import 'step115bplus_scope_test.dart' as fixture;

Map<String, dynamic> value(Object? v) {
  if (v is Uint8List) return {'bytesValue': base64Encode(v)};
  if (v is List)
    return {
      'arrayValue': {'values': v.map(value).toList()},
    };
  if (v is Map)
    return {
      'mapValue': {'fields': v.map((k, x) => MapEntry('$k', value(x)))},
    };
  return encodeFirestoreFields({'v': v})['v'] as Map<String, dynamic>;
}

void main() {
  late ControlledStaging scope;
  late ControlledNotice guard;
  late NoticeSigningKey key;
  var requests = 0, status = 200;
  final device = List.generate(32, (i) => i + 1);
  setUp(() async {
    requests = 0;
    status = 200;
    final m = fixture.scopeManifest()
      ..['devices'] = [
        {
          'uid': 'synthetic-resident',
          'reporterHandle': '123456789abc',
          'noticePublicKey': device,
        },
      ];
    scope = ControlledStaging.load(
      fixture.scopeEnv(m),
      clock: () => fixture.instant,
    );
    final seed = (await Sha256().hash(
      utf8.encode('cares-admin-notice-test/admin'),
    )).bytes;
    key = await NoticeSigningKey.load(noticeId(seed), 1, {
      1: m['noticePublicKey'],
    });
    guard = ControlledNotice(
      scope,
      MockClient((r) async {
        requests++;
        expect(r.url.host, 'firestore.googleapis.com');
        expect(r.url.path, '/v1/${ControlledStaging.root}:commit');
        expect(r.headers['authorization'], 'Bearer synthetic-firebase-user');
        return http.Response(
          status == 200
              ? '{"commitTime":"2026-11-30T06:00:00Z","writeResults":[{},{}]}'
              : '{"error":{"status":"PERMISSION_DENIED"}}',
          status,
        );
      }),
    );
  });
  tearDown(() => key.clear());
  Future<Map<String, dynamic>> body({bool targeted = false}) async {
    final id = scope.noticeIds.single,
        t = fixture.instant,
        exp = t.add(const Duration(hours: 2));
    final wire = await buildNotice(
      key: key,
      keyId: 1,
      level: 2,
      messageId: id,
      issuedAt: t.millisecondsSinceEpoch,
      expiresAt: exp.millisecondsSinceEpoch,
      content: 'STEP115BPLUS synthetic',
      recipients: targeted ? [device] : [],
    );
    final rec = {
      'kind': targeted ? 'targeted' : 'broadcast',
      'level': 'important',
      'content': 'STEP115BPLUS synthetic',
      'issuedAt': t,
      'expiresAt': exp,
      'replaces': null,
      'batchId': id,
      'createdBy': fixture.actor,
      if (targeted) ...{
        'recipientUids': ['synthetic-resident'],
        'recipientHandles': ['123456789abc'],
        'recipientCount': 1,
        'recipientDevices': [
          {
            'uid': 'synthetic-resident',
            'reporterHandle': '123456789abc',
            'noticePublicKey': Uint8List.fromList(device),
          },
        ],
      },
    };
    Map<String, dynamic> create(String c, Map fields) => {
      'update': {
        'name': '${ControlledStaging.root}/$c/$id',
        'fields': fields.map((k, v) => MapEntry(k, value(v))),
      },
      'currentDocument': {'exists': false},
      'updateTransforms': [
        {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'},
      ],
    };
    return {
      'writes': [
        create('admin_notices', {
          'wire': Uint8List.fromList(wire),
          'expiresAt': exp,
          'createdBy': fixture.actor,
        }),
        create('admin_notice_records', rec),
      ],
    };
  }

  test(
    'broadcast validates real V1 signature and forwards original Firebase user token',
    () async {
      final b = await body();
      await guard.commit('Bearer synthetic-firebase-user', b);
      expect(requests, 1);
    },
  );
  test('targeted bytes decode and exact approved device binding', () async {
    await guard.validate(await body(targeted: true));
    expect(requests, 0);
  });
  test('unknown recipient public key rejected before upstream', () async {
    final b = await body(targeted: true);
    b['writes'][1]['update']['fields']['recipientDevices']['arrayValue']['values'][0]['mapValue']['fields']['noticePublicKey'] =
        {'bytesValue': base64Encode(List.filled(32, 0))};
    await expectLater(guard.validate(b), throwsA(isA<ScopeRejected>()));
    expect(requests, 0);
  });
  test('invalid signature rejected before network', () async {
    final b = await body();
    final w = b['writes'][0]['update']['fields']['wire'];
    final bytes = base64Decode(w['bytesValue']);
    bytes.last ^= 1;
    w['bytesValue'] = base64Encode(bytes);
    await expectLater(guard.validate(b), throwsA(isA<ScopeRejected>()));
    expect(requests, 0);
  });
  test(
    'wire alone, record alone, mismatched pair and overwrite rejected',
    () async {
      final b = await body();
      await expectLater(
        guard.validate({
          'writes': [b['writes'][0]],
        }),
        throwsA(isA<ScopeRejected>()),
      );
      await expectLater(
        guard.validate({
          'writes': [b['writes'][1]],
        }),
        throwsA(isA<ScopeRejected>()),
      );
      b['writes'][1]['currentDocument'] = {'exists': true};
      await expectLater(guard.validate(b), throwsA(isA<ScopeRejected>()));
      expect(requests, 0);
    },
  );
  test('foreign resources, roles and delete cannot enter user commit', () async {
    for (final path in [
      'projects/foreign/databases/(default)/documents/admin_notices/${scope.noticeIds.single}',
      '${ControlledStaging.root}/admins/${fixture.actor}',
    ]) {
      final b = await body();
      b['writes'][0]['update']['name'] = path;
      await expectLater(guard.validate(b), throwsA(isA<ScopeRejected>()));
    }
    await expectLater(
      guard.validate({
        'writes': [
          {
            'delete':
                '${ControlledStaging.root}/admin_notices/${scope.noticeIds.single}',
          },
          {},
        ],
      }),
      throwsA(isA<ScopeRejected>()),
    );
    expect(requests, 0);
  });
  test('Rules denial never retries or falls back to service account', () async {
    status = 403;
    await expectLater(
      guard.commit('Bearer synthetic-firebase-user', await body()),
      throwsA(isA<FirebaseAdminException>()),
    );
    expect(requests, 1);
  });
}
