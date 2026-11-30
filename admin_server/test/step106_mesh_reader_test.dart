import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/firebase/mesh_packet_proof.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'support/firebase_admin_fixture.dart';
import 'support/memory_supply_store.dart';

Map<String, dynamic> vectors() =>
    jsonDecode(File('test/support/step106_vectors.json').readAsStringSync());
Map<String, Object?> syntheticMesh() {
  final v = vectors();
  return {
    'schemaVersion': 2,
    'reporterHandle': v['handle'],
    'status': '重傷',
    'sos': true,
    'lat': 23.9520711,
    'lng': 120.927849,
    'reportTime': DateTime.parse(v['reportTime']),
    'uploadedAt': DateTime.parse(
      v['reportTime'],
    ).add(const Duration(minutes: 1)),
    'gatewayUid': 'gateway-not-reporter',
    'senderPeerId': v['peer'],
    'rawPacket': base64Decode(v['rawPacket']),
    'announcement': base64Decode(v['announcement']),
  };
}

class Source implements MeshSource {
  List<Map<String, Object?>> registrations = [];
  Map<String, Object?>? online;
  List<SupplyDocument> docs = [];
  @override
  Future<List<Map<String, Object?>>> claims(String handle) async =>
      registrations;
  @override
  Future<Map<String, Object?>?> cloud(String uid) async => online;
  @override
  Future<SupplyDocument?> get(String handle) async =>
      docs.where((d) => d.id == handle).firstOrNull;
  @override
  Future<MeshPage> list(int limit, String? token) async {
    final offset = token == null ? 0 : int.parse(token);
    return MeshPage(
      docs.skip(offset).take(limit).toList(),
      offset + limit < docs.length ? '${offset + limit}' : null,
    );
  }
}

void main() {
  late Source source;
  late MeshReportReader reader;
  late Map<String, Object?> data;
  setUp(() {
    source = Source();
    reader = MeshReportReader(
      source,
      clock: () => DateTime.utc(2026, 11, 26, 0, 5),
    );
    data = syntheticMesh();
    source.docs = [SupplyDocument(data['reporterHandle'] as String, data)];
  });
  Future<Map<String, Object?>> detail() => reader
      .read({
        'type': 'getMeshReportByHandle',
        'reporterHandle': data['reporterHandle'],
      })
      .then((r) => r['data'] as Map<String, Object?>);
  test(
    'independent Python V1/V2 signed evidence matches BinaryProtocol preimage and metadata',
    () async {
      for (final name in ['rawPacket', 'v2Packet']) {
        data['rawPacket'] = base64Decode(vectors()[name]);
        expect((await verifyMeshProof(data)).status, 'signature_verified');
      }
    },
  );
  test(
    'signed health no GPS stays null, not zero or a default campus location',
    () async {
      data['rawPacket'] = base64Decode(vectors()['noGpsPacket']);
      data['lat'] = null;
      data['lng'] = null;
      final r = await detail();
      expect(r['signatureStatus'], 'signature_verified');
      expect(r['latitude'], null);
      expect(r['sos'], true);
    },
  );
  test(
    'unknown Handle is still visible; gateway never becomes reporter',
    () async {
      final r = await detail();
      expect(r['uid'], null);
      expect(r['gatewayUid'], 'gateway-not-reporter');
      expect(r['eventId'], null);
      expect(r['snapshot'], true);
      expect(r.containsKey('rawPacket'), false);
    },
  );
  test(
    'unique registered signing key plus signature provides exact association and ADR0010 match',
    () async {
      source.registrations = [
        {
          'uid': 'reporter',
          'signingPublicKey': base64Decode(vectors()['signingPublicKey']),
          'registeredAt': DateTime.utc(2026, 11, 25),
        },
      ];
      source.online = {
        'status': '重傷',
        'sos': true,
        'lat': 23.9520711,
        'lng': 120.927849,
        'reportTime': '2026-11-26T00:00:00.999Z',
      };
      final r = await detail();
      expect(r['uid'], 'reporter');
      expect(r['uidVerified'], true);
      expect(r['cloudRelation'], 'same_report_adr0010');
    },
  );
  test('same UID alone never merges distinct events', () async {
    source.registrations = [
      {
        'uid': 'reporter',
        'signingPublicKey': base64Decode(vectors()['signingPublicKey']),
      },
    ];
    source.online = {
      'status': '重傷',
      'sos': true,
      'lat': 23.9520711,
      'lng': 120.927849,
      'reportTime': '2026-11-26T00:01:00Z',
    };
    expect((await detail())['cloudRelation'], 'different_report');
  });
  test(
    'multiple UID claims are ambiguous even when keys match; account change not guessed',
    () async {
      source.registrations = [
        for (final uid in ['old-account', 'new-account'])
          {
            'uid': uid,
            'signingPublicKey': base64Decode(vectors()['signingPublicKey']),
            'registeredAt': DateTime.utc(2026, 11, 25),
          },
      ];
      final r = await detail();
      expect(r['uid'], null);
      expect(r['identityStatus'], 'ambiguous');
    },
  );
  test(
    'registration mismatch and tampered packets never expose linked identity',
    () async {
      source.registrations = [
        {'uid': 'wrong', 'signingPublicKey': List.filled(32, 7)},
      ];
      expect((await detail())['uid'], null);
      final packet = List<int>.from(data['rawPacket'] as List<int>);
      packet[25] ^= 1;
      data['rawPacket'] = packet;
      expect((await detail())['uidVerified'], false);
    },
  );
  test(
    'forged document GPS or status cannot be promoted by a valid signature',
    () async {
      data['lat'] = 24.0;
      expect((await verifyMeshProof(data)).status, 'document_payload_mismatch');
      expect((await detail())['uidVerified'], false);
    },
  );
  test(
    'legacy geohash schema and missing values remain unknown, never safe',
    () async {
      data.remove('status');
      data.remove('sos');
      data['schemaVersion'] = 1;
      final r = await detail();
      expect(r['status'], null);
      expect(r['semanticValid'], false);
      expect(r['latitude'], null);
    },
  );
  test('illegal safe SOS is invalid rather than rescued', () async {
    data['status'] = '安全';
    final r = await detail();
    expect(r['semanticValid'], false);
    expect(r['requiresAssistance'], false);
    expect(r['handling'], null);
  });
  test(
    'old report and future time remain separate from server upload time',
    () async {
      data['reportTime'] = DateTime.utc(2026, 11, 25);
      expect((await detail())['freshness'], 'stale');
      data['reportTime'] = DateTime.utc(2030);
      expect((await detail())['freshness'], 'clock_skew');
    },
  );
  test(
    'source pagination counts only its page; filtered empty pages keep cursor',
    () async {
      source.docs.add(
        SupplyDocument('112233445566', {
          ...data,
          'reporterHandle': '112233445566',
          'sos': false,
          'status': '安全',
        }),
      );
      final r = await reader.read({
        'type': 'getMeshReports',
        'limit': 1,
        'sos': false,
      });
      expect(r['data'], isEmpty);
      expect(r['nextPageToken'], '1');
      expect((r['statistics'] as Map)['scope'], 'source_page');
    },
  );
  test(
    'invalid exact lookup, unknown scope, zero limit and missing record rejected',
    () async {
      for (final input in [
        {'type': 'getMeshReports', 'limit': 0},
        {'type': 'getMeshReports', 'projectId': 'other'},
        {'type': 'getMeshReportByHandle', 'reporterHandle': '../bad'},
      ]) {
        await expectLater(reader.read(input), throwsA(isA<SupplyException>()));
      }
      await expectLater(
        reader.read({
          'type': 'getMeshReportByHandle',
          'reporterHandle': '000000000000',
        }),
        throwsA(
          isA<SupplyException>().having((e) => e.statusCode, 'status', 404),
        ),
      );
    },
  );
  test(
    'Session, resident role and disabled reader rejected before source query',
    () async {
      final f = FirebaseAdminFixture();
      final service = FirestoreSupplyService(
        MemorySupplyStore(),
        f.auth(),
        meshSource: source,
        meshReadsEnabled: false,
      );
      await expectLater(
        service.execute(f.bearer, {'type': 'getMeshReports'}),
        throwsA(
          isA<SupplyException>().having(
            (e) => e.code,
            'code',
            'MESH_READS_DISABLED',
          ),
        ),
      );
      f.role = 'resident';
      await expectLater(
        service.execute(f.bearer, {'type': 'getMeshReports'}),
        throwsA(anything),
      );
      service.auth.close();
    },
  );
}
