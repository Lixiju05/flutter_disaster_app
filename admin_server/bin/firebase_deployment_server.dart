import 'package:admin_server/deployment/production_write_policy.dart';
import 'package:admin_server/deployment/production_writer_preflight.dart';
import 'package:admin_server/deployment/controlled_staging.dart';
import 'package:admin_server/deployment/controlled_notice.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:admin_server/deployment/deployment_config.dart';
import 'package:admin_server/deployment/deployment_http_server.dart';
import 'package:admin_server/deployment/deployment_auth_gateway.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_users_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_reports_bootstrap.dart';
import 'package:admin_server/services/firebase/firestore_health_report_reader.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/health_handling_service.dart';
import 'package:admin_server/services/firebase/live_readonly_ui.dart';
import 'package:admin_server/services/supply_firestore/firestore_supply_store.dart';
import 'package:admin_server/services/supply_firestore/supply_service.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/sos/firestore_sos_event_store.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/weather_proxy.dart';
import 'admin_server.dart' as api;

/// New no-SQLite composition. Legacy entry points are never invoked.
Future<void> main() async {
  DeploymentHttpServer? server;
  WeatherProxy? ownedWeather;
  final clients = <http.Client>{};
  var resourcesClosed = false;
  Future<void> close() async {
    if (resourcesClosed) return;
    resourcesClosed = true;
    ownedWeather?.close();
    for (final c in clients) {
      c.close();
    }
  }

  final signals = <StreamSubscription<ProcessSignal>>[];
  final stopped = Completer<void>();
  try {
    final config = DeploymentConfig.load(Platform.environment);
    final scope = config.controlled;
    final productionPolicy = config.productionPolicy;
    final noticePolicy = config.noticePolicy;
    late http.Client scopeReader;
    final noticeUserClient = http.Client();
    clients.add(noticeUserClient);
    Future<void> initialize() async {
      final f = FirestoreClientFactory(
        environment: config.environment,
        projectId: config.project,
        databaseId: config.database,
      );
      final http.Client reader = config.local
          ? _EmulatorClient(config.project, false)
          : config.credentialMode == 'metadata'
          ? await f.createRuntimeReader()
          : await f.createReader();
      clients.add(reader);
      scopeReader = reader;
      http.Client? writer;
      if (config.writes) {
        if (config.local) {
          writer = _EmulatorClient(config.project, true);
        } else {
          final rawWriter = await f.createRuntimeWriter();
          clients.add(rawWriter);
          if (productionPolicy != null) {
            await verifyProductionWriterAccess(
              rawWriter,
              project: config.project,
              database: config.database,
            );
            stdout.writeln(
              jsonEncode({
                'event': 'production_writer_access_preflight_passed',
                'projectId': config.project,
                'databaseId': config.database,
                'runtimeServiceAccount':
                    config.environment['FIRESTORE_RUNTIME_SERVICE_ACCOUNT'],
                'writerServiceAccount': rawWriter.serviceAccount,
                'operation': 'fixed_gate_document_get',
                'businessDataWrites': 0,
              }),
            );
            writer = ProductionWriterClient(rawWriter, productionPolicy);
          } else {
            writer = ControlledWriterClient(rawWriter, scope!);
          }
        }
      }
      if (writer != null) clients.add(writer);
      final authTransport = http.Client();
      clients.add(authTransport);
      final auth = FirebaseAdminAuth(
        project: config.project,
        database: config.database,
        apiKey: config.apiKey,
        client: authTransport,
        roles: FirestoreReadonlyReader(
          reader,
          emulator: config.local ? Uri.parse('http://127.0.0.1:9099') : null,
        ),
        emulator: config.local ? Uri.parse('http://127.0.0.1:9098') : null,
        roleCollection: config.roleCollection,
        readOnly: !config.writes,
        productionWritePolicy: config.writes ? productionPolicy : null,
      );
      api.configuredAdminAuthMode = 'firebase';
      api.deploymentCorsOrigins = config.origins;
      api.firebaseAdminAuth = auth;
      api.firebaseUsersService =
          await createFirebaseUsersServiceFromEnvironment(
            environment: config.readerEnvironment,
            authenticatedClientFactory: () async => reader,
            emulator: config.local ? Uri.parse('http://127.0.0.1:9099') : null,
          );
      api.firebaseReportsReader =
          await createFirebaseReportsReaderFromEnvironment(
            environment: config.readerEnvironment,
            authenticatedClientFactory: () async => reader,
            emulator: config.local ? Uri.parse('http://127.0.0.1:9099') : null,
          );
      api.firestoreSupplyService = FirestoreSupplyService(
        FirestoreSupplyStore(
          project: config.project,
          databaseId: config.database,
          reader: reader,
          writer: writer,
          emulator: config.local ? Uri.parse('http://127.0.0.1:9099') : null,
        ),
        auth,
        readsEnabled: true,
        writesEnabled: config.supplyWrites,
        meshReadsEnabled: true,
        localMeshHandlingEnabled: config.local,
        controlledStagingMeshHandling: scope != null,
        productionMeshHandlingApproved: productionPolicy != null,
        requestIssueTracking: !config.production || productionPolicy != null,
      );
      api.sosEventService = SosEventService(
        FirestoreSosEventStore(
          config.project,
          writer ?? reader,
          readClient: reader,
          databaseId: config.database,
          emulator: config.local ? Uri.parse('http://127.0.0.1:9099') : null,
          allowWrites: config.sosWrites,
        ),
        SosAdminGuard.firebase(auth),
        readsEnabled: true,
        writesEnabled: config.sosWrites,
      );
      ownedWeather = WeatherProxy.fromEnvironment(config.environment);
      api.weatherProxy = ownedWeather;
      // An unavailable dependency prevents READY/listen; no data or SQLite initialization.
      if (config.local) {
        await auth.roles.get(
          '${config.db}/documents/${config.roleCollection}/deployment_preflight',
          'deployment_preflight',
          missingAllowed: true,
        );
      } else {
        final probe = await reader.get(
          Uri.https('firestore.googleapis.com', '/v1/${config.db}'),
        );
        if (probe.statusCode != 200 ||
            jsonDecode(probe.body)['name'] != config.db)
          throw const DeploymentFailure('DEPLOYMENT_DATABASE_PREFLIGHT_FAILED');
      }
    }

    late DeploymentAuthGateway gateway;
    late HealthHandlingService handling;
    LiveReadonlyUi? extra;
    Future<void> ready() async {
      await initialize();
      final c = http.Client();
      clients.add(c);
      gateway = DeploymentAuthGateway(api.firebaseAdminAuth!, c);
      handling = HealthHandlingService(
        api.firestoreSupplyService!.store,
        api.firebaseAdminAuth!,
        writesEnabled: config.healthWrites,
      );
      if (config.production)
        extra = LiveReadonlyUi(
          api.firebaseAdminAuth!,
          api.firebaseReportsReader!,
          api.firebaseAdminAuth!.roles,
          healthHandling: handling,
          databaseOverride: config.db,
        );
    }

    Future<void> dispatch(HttpRequest r, Map<String, dynamic> input) async {
      final type = input['type'];
      try {
        if (type == 'getServiceStatus') {
          if (input.keys.any((k) => k != 'type')) throw const FormatException();
          await deploymentJson(r, 200, {
            'success': true,
            'data': {
              'http': true,
              'sqlite': false,
              'environment': config.mode.name,
              'projectId': config.project,
              'databaseId': config.database,
              'readOnly': !config.writes,
              'adminAuthMode': 'firebase',
              'roleSource': config.roleCollection,
              'noticePublishing':
                  scope != null ||
                  (noticePolicy != null &&
                      (await noticePolicy.capability(
                            scopeReader,
                            '',
                          ))['enabled'] ==
                          true),
            },
          });
          return;
        }
        if (type == 'cloudAuth') {
          await deploymentJson(r, 200, {
            'success': true,
            'data': await gateway.execute(input),
          });
          return;
        }
        if (type == 'login') {
          await api.handleFirebaseBusiness(input, r);
          return;
        }
        final bearer = r.headers.value('authorization');
        await api.firebaseAdminAuth!.authenticate(bearer);
        if (type == 'startSosEventProcessing' ||
            type == 'completeSosEventProcessing') {
          if (!config.sosWrites)
            throw const DeploymentFailure('DEPLOYMENT_WRITES_DISABLED');
        } else if (type == 'startHealthReportProcessing' ||
            type == 'completeHealthReportProcessing') {
          if (!config.healthWrites)
            throw const DeploymentFailure('DEPLOYMENT_WRITES_DISABLED');
        } else if (supplyWriteTypes.contains(type)) {
          if (!config.supplyWrites)
            throw const DeploymentFailure('DEPLOYMENT_WRITES_DISABLED');
        }
        if (type == 'getProductionNoticeCapability') {
          if (input.length != 1) throw const FormatException();
          final principal = await api.firebaseAdminAuth!.authenticate(bearer);
          await deploymentJson(r, 200, {
            'success': true,
            'data': noticePolicy == null
                ? {'enabled': false}
                : await noticePolicy.capability(scopeReader, principal.uid),
          });
          return;
        }
        if ({
          'getReadonlySosReports',
          'getReadonlySosReportById',
          'getReadonlyDashboard',
        }.contains(type)) {
          if (extra == null)
            throw const DeploymentFailure(
              'DEPLOYMENT_SNAPSHOT_SOURCE_NOT_ENABLED',
            );
          await deploymentJson(r, 200, {
            'success': true,
            'source': 'firestore',
            'collection': 'health_reports',
            'data': await extra!.execute(bearer, input),
          });
          return;
        }
        if (healthHandlingTypes.contains(type)) {
          await deploymentJson(r, 200, {
            'success': true,
            'source': 'firestore',
            'data': await handling.execute(bearer, input),
          });
          return;
        }
        if (supplyApiTypes.contains(type)) {
          await api.handleFirestoreSupply(input, r);
          return;
        }
        if ({
          'getSosEvents',
          'getSosEventById',
          'getSosEventActions',
          'startSosEventProcessing',
          'completeSosEventProcessing',
        }.contains(type)) {
          await api.handleSosEventTransition(input, r);
          return;
        }
        if ({
          'getFirebaseUsers',
          'getFirebaseUserById',
          'searchFirebaseUsers',
        }.contains(type)) {
          await api.handleFirebaseUsers(input, r);
          return;
        }
        if ({
          'getFirebaseHealthReports',
          'getFirebaseHealthReportById',
          'getFirebaseSosReports',
        }.contains(type)) {
          await api.handleFirebaseReports(input, r);
          return;
        }
        if (type == 'getWeatherData') {
          await api.handleWeatherData(input, r);
          return;
        }
        if ({
          'getFirestoreDashboard',
          'getAllUsers',
          'getUser',
          'searchUsers',
          'getAllReports',
          'getReports',
          'searchReports',
          'getHealthReportsByAdmin',
        }.contains(type)) {
          await api.handleFirebaseBusiness(input, r);
          return;
        }
        await deploymentJson(r, 409, {
          'success': false,
          'code': 'API_NOT_MIGRATED',
        });
      } on FirebaseAdminException catch (e) {
        await deploymentJson(r, e.statusCode, {
          'success': false,
          'code': e.code,
        });
      } on SupplyException catch (e) {
        await deploymentJson(r, e.statusCode, {
          'success': false,
          'code': e.code,
        });
      } on FirebaseReportsException catch (e) {
        await deploymentJson(r, e.statusCode, {
          'success': false,
          'code': e.code,
        });
      } on DeploymentFailure catch (e) {
        await deploymentJson(r, 403, {'success': false, 'code': e.code});
      } on FormatException {
        await deploymentJson(r, 400, {
          'success': false,
          'code': 'DEPLOYMENT_INVALID_ARGUMENT',
        });
      }
    }

    Future<void> handle(HttpRequest r, Map<String, dynamic> input) async {
      final type = input['type'];
      final writing =
          ControlledStaging.types.containsKey(type) ||
          supplyWriteTypes.contains(type);
      if (type != 'getDeploymentCapabilities' &&
          type != 'commitHostedNotice' &&
          !writing) {
        return dispatch(r, input);
      }
      try {
        final principal = await api.firebaseAdminAuth!.authenticate(
          r.headers.value('authorization'),
        );
        if (productionPolicy != null) {
          await productionPolicy.checkGate(scopeReader);
          if (type == 'getDeploymentCapabilities') {
            if (input.length != 1) throw const FormatException();
            await deploymentJson(r, 200, {
              'success': true,
              'data': {
                'authority': 'production-business-v1',
                'projectId': config.project,
                'databaseId': config.database,
                'adminUid': principal.uid,
                'readOnly': false,
                'approvalId': productionPolicy.approvalId,
                'expiresAt': productionPolicy.until.toIso8601String(),
                'noticePublishing': false,
                'modules': [
                  if (config.sosWrites) 'sos',
                  if (config.healthWrites) 'health',
                  if (config.supplyWrites) ...['supply', 'mesh'],
                ],
              },
            });
          } else if (type == 'commitHostedNotice') {
            throw const ProductionWriteRejected('PRODUCTION_NOTICE_DISABLED');
          } else {
            await productionPolicy.run(
              principal.uid,
              input,
              () => dispatch(r, input),
            );
          }
          return;
        }
        if (scope == null) {
          if (type == 'getDeploymentCapabilities') {
            await deploymentJson(r, 200, {
              'success': true,
              'data': {'readOnly': true, 'noticePublishing': false},
            });
            return;
          }
          if (config.local && writing) return dispatch(r, input);
          throw const ScopeRejected('DEPLOYMENT_WRITES_DISABLED');
        }
        if (principal.uid != scope.adminUid) throw const ScopeRejected();
        await scope.checkGate(scopeReader);
        if (type == 'getDeploymentCapabilities') {
          if (input.length != 1) throw const FormatException();
          final cap = scope.capability();
          // Audit documents make the finite slot quota durable across browser/instance restarts.
          final paths = <String>[
            for (final slot in scope.slots)
              (slot['writes'] as List).singleWhere(
                (w) => w['path'].split('/').last == slot['id'],
              )['path'],
            for (final id in scope.noticeIds) 'admin_notices/$id',
          ];
          final response = await scopeReader.post(
            Uri.https(
              'firestore.googleapis.com',
              '/v1/${ControlledStaging.root}:batchGet',
            ),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'documents': [
                for (final path in paths) '${ControlledStaging.root}/$path',
              ],
            }),
          );
          if (response.statusCode != 200)
            throw const ScopeRejected('STAGING_SLOT_CHECK_FAILED');
          final rows = jsonDecode(response.body) as List;
          final missing = rows
              .where((row) => row['missing'] is String)
              .map((row) => row['missing'])
              .toSet();
          if (rows.length != paths.toSet().length)
            throw const ScopeRejected('STAGING_SLOT_CHECK_FAILED');
          cap['slots'] = [
            for (final slot in scope.slots)
              if (missing.contains(
                '${ControlledStaging.root}/${(slot['writes'] as List).singleWhere((w) => w['path'].split('/').last == slot['id'])['path']}',
              ))
                {
                  'id': slot['id'],
                  'type': slot['type'],
                  'target': slot['target'],
                },
          ];
          cap['noticeIds'] = [
            for (final id in scope.noticeIds)
              if (missing.contains(
                '${ControlledStaging.root}/admin_notices/$id',
              ))
                id,
          ];
          await deploymentJson(r, 200, {'success': true, 'data': cap});
        } else if (type == 'commitHostedNotice') {
          if (r.headers.value('x-hucares-capability') != scope.runId ||
              input.length != 2 ||
              input['commit'] is! Map)
            throw const ScopeRejected();
          final ack = await ControlledNotice(scope, noticeUserClient).commit(
            r.headers.value('authorization')!,
            Map<String, dynamic>.from(input['commit'] as Map),
          );
          await deploymentJson(r, 200, {'success': true, 'data': ack});
        } else {
          final slot = scope.slotFor(
            input,
            principal.uid,
            r.headers.value('x-hucares-capability'),
          );
          await scope.run(slot, () => dispatch(r, input));
        }
      } on ProductionWriteRejected catch (e) {
        await deploymentJson(r, 403, {'success': false, 'code': e.code});
      } on ScopeRejected catch (e) {
        await deploymentJson(r, 403, {'success': false, 'code': e.code});
      } on FirebaseAdminException catch (e) {
        await deploymentJson(r, e.statusCode, {
          'success': false,
          'code': e.code,
        });
      } on FormatException {
        await deploymentJson(r, 400, {
          'success': false,
          'code': 'STAGING_ARGUMENT_INVALID',
        });
      }
    }

    server = DeploymentHttpServer(
      config,
      handle,
      initialize: ready,
      closeResources: close,
    );
    await server.start();
    stdout.writeln(
      jsonEncode({
        'status': 'READY',
        'port': server.port,
        'mode': config.mode.name,
        'sqlite': false,
        'writes': config.writes,
        'noticePublishing': scope != null,
      }),
    );
    void stop(ProcessSignal _) {
      if (!stopped.isCompleted) stopped.complete();
    }

    signals.add(ProcessSignal.sigint.watch().listen(stop));
    if (!Platform.isWindows)
      signals.add(ProcessSignal.sigterm.watch().listen(stop));
    await stopped.future;
  } catch (e) {
    stderr.writeln(
      e is DeploymentFailure
          ? e.code
          : e is FirestoreAuthException
          ? e.code
          : e is ProductionWriteRejected
          ? e.code
          : 'DEPLOYMENT_STARTUP_FAILED',
    );
    exitCode = 1;
  } finally {
    for (final signal in signals) {
      await signal.cancel();
    }
    await server?.close();
    await close();
  }
}

class _EmulatorClient extends http.BaseClient {
  final String project;
  final bool writer;
  final http.Client inner = http.Client();
  _EmulatorClient(this.project, this.writer);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    final prefix = '/v1/projects/$project/databases/(default)/documents';
    final read =
        r.method == 'GET' ||
        r.method == 'POST' &&
            {
              ':runQuery',
              ':runAggregationQuery',
              ':batchGet',
            }.any(r.url.path.endsWith);
    if (r.url.scheme != 'http' ||
        r.url.host != '127.0.0.1' ||
        r.url.port != 9099 ||
        r.url.userInfo.isNotEmpty ||
        r.url.hasFragment ||
        !(r.url.path.startsWith('$prefix/') ||
            r.url.path.startsWith('$prefix:')) ||
        r.headers.containsKey('authorization') ||
        !writer && !read)
      throw const DeploymentFailure('DEPLOYMENT_EMULATOR_TRANSPORT_REJECTED');
    r.followRedirects = false;
    return inner.send(r).timeout(const Duration(seconds: 15));
  }

  @override
  void close() => inner.close();
}
