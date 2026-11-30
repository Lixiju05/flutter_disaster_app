import 'dart:convert';
import 'package:test/test.dart';
import 'package:admin_server/services/firebase/mesh_report_reader.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'step106_mesh_reader_test.dart' show Source, syntheticMesh, vectors;

class ProfileSource extends Source implements MeshProfileSource {
  int reads = 0;
  bool fail = false;
  @override
  Future<Map<String, Object?>?> profile(String uid) async {
    reads++;
    if (fail) throw StateError('synthetic');
    return {'name': '測試居民', 'area': '埔里鎮（合成）'};
  }
}

void main() {
  late ProfileSource s;
  setUp(() {
    s = ProfileSource();
    final d = syntheticMesh();
    s.docs = [SupplyDocument(d['reporterHandle'] as String, d)];
    s.registrations = [
      {
        'uid': 'resident',
        'signingPublicKey': base64Decode(vectors()['signingPublicKey']),
      },
    ];
  });
  Future<Map> read() async =>
      (await MeshReportReader(s).read({
            'type': 'getMeshReportByHandle',
            'reporterHandle': s.docs.first.id,
          }))['data']
          as Map;
  test(
    'verified unique key enriches registered name, never Gateway name',
    () async {
      final d = await read();
      expect(d['reporterProfile'], {'name': '測試居民', 'area': '埔里鎮（合成）'});
      expect(d['uid'], 'resident');
      expect(s.reads, 1);
      expect((d['transport'] as Map)['actualHops'], null);
      expect((d['transport'] as Map)['signatureAlgorithm'], 'Ed25519');
    },
  );
  test(
    'same UID with conflicting keys is not a reliable name association',
    () async {
      s.registrations.add({
        'uid': 'resident',
        'signingPublicKey': List<int>.filled(32, 4),
      });
      final d = await read();
      expect(d['uidVerified'], false);
      expect(d['reporterProfile'], null);
      expect(s.reads, 0);
    },
  );
  test(
    'missing identity still permits valid report; no profile is requested',
    () async {
      s.registrations = [];
      final d = await read();
      expect(d['signatureStatus'], 'signature_verified');
      expect(d['uid'], null);
      expect(s.reads, 0);
    },
  );
  test(
    'profile failure does not hide the signed SOS or fabricate a name',
    () async {
      s.fail = true;
      final d = await read();
      expect(d['signatureStatus'], 'signature_verified');
      expect(d['profileReadStatus'], 'error');
      expect(d['reporterProfile'], null);
    },
  );
  test('invalid report excluded from verified SOS statistics', () async {
    s.docs.first.data['status'] = '安全';
    final d = await MeshReportReader(s).read({'type': 'getMeshReports'});
    expect((d['statistics'] as Map)['sos'], 0);
    expect((d['statistics'] as Map)['abnormal'], 1);
  });
}
