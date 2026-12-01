import 'dart:convert';
import 'package:flutter_disaster_app/admin_APP/services/reverse_geocoding_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_disaster_app/core/api_config.dart';
import 'package:flutter_disaster_app/core/hosted_capability.dart';
import 'package:flutter_disaster_app/admin_APP/services/admin_api_client.dart';
import 'package:flutter_disaster_app/admin_APP/viewModels/emergency_viewmodel.dart';
import 'step124_production_capability_test.dart' show capability;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AdminApiSession.token = 'synthetic-only');
  tearDown(() {
    AdminApiSession.token = null;
    HostedCapability.clear();
  });
  test('production SOS source independent from business gate', () async {
    expect(ApiConfig.productionSources, true);
    var version = 0;
    final calls = <Map<String, dynamic>>[];
    Map<String, dynamic> event() => {
          'uid': 'resident',
          'reportDocumentId': 'resident',
          'reporterUid': 'resident',
          'sourceCollection': 'health_reports',
          'reportId': 'report-one',
          'reportRevision': 'source-revision',
          'handlingSupported': true,
          'resident': {'state': 'active', 'healthStatus': '重傷'},
          'handling': {
            'status': version == 0 ? 'pending' : 'processing',
            'version': version
          }
        };
    final api = AdminApiClient(client: MockClient((r) async {
      final b = Map<String, dynamic>.from(jsonDecode(r.body));
      calls.add(b);
      Object data = switch (b['type']) {
        'getReadonlySosReports' => {
            'events': [event()]
          },
        'getReadonlySosReportById' => {'event': event()},
        'getMeshReports' => [],
        'getReadonlyDashboard' => {
            'activeSosCount': 1,
            'countsScope': 'collection'
          },
        'getHealthReportActions' => {'actions': []},
        'startHealthReportProcessing' => {'version': ++version},
        _ => throw StateError('unexpected source or operation: ' + b['type'])
      };
      return http.Response(jsonEncode({'success': true, 'data': data}), 200,
          headers: {'content-type': 'application/json'});
    }));
    final vm = EmergencyViewModel(api: api);
    await vm.loadEmergencies();
    expect(vm.emergencies.single.userId, 'resident');
    expect(vm.dashboard?['activeSosCount'], 1);
    if (HostedCapability.productionProfile) {
      HostedCapability.install(capability(), 'admin');
      expect(await vm.markProcessing(vm.emergencies.single), true);
      final op =
          calls.singleWhere((b) => b['type'] == 'startHealthReportProcessing');
      expect(op['uid'], 'resident');
      expect(op['requireActiveSos'], true);
      expect(op['reportRevision'], 'source-revision');
      expect(op['clientRequestId'], isNotEmpty);
      expect(vm.emergencies.single.status, 'processing');
    } else {
      expect(ApiConfig.businessWritesDisabled, true);
    }
    expect(calls.any((c) => c['type'] == 'getSosEvents'), false);
    vm.dispose();
    api.transport.close();
  });
}
