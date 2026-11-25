import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:admin_server/core/models/firebase_user.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/sos/sos_event.dart';
import 'package:admin_server/services/supply_firestore/supply_store.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/firebase/staging_acceptance.dart';
import 'package:admin_server/services/firebase/staging_business_check.dart';
import 'package:admin_server/services/firebase/staging_readiness.dart';
import 'package:admin_server/services/firebase/firestore_client_factory.dart';
import 'package:admin_server/services/firebase/staging_rules_check.dart';

String readToken(StagingConfig config, String key, String uid) {
  return stagingReadToken(config, key, uid);
}

class _ResidentClient extends http.BaseClient {
  final String token;
  final http.Client inner = http.Client();
  _ResidentClient(this.token);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer $token';
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}

Future<void> main(List<String> args) async {
  StagingManifest? manifest;
  final clients = <http.Client>[];
  FirebaseAdminAuth? auth;
  String? manifestPath;
  var recordManifest = false;
  try {
    if (args.isEmpty ||
        !{
          'plan',
          'probe',
          'reader-denial',
          'writer-test',
          'rules-test',
          'cleanup',
          'check',
        }.contains(args.first)) {
      throw const StagingFailure('STAGING_COMMAND_REQUIRED');
    }
    final command = args.first;
    final options = <String, String>{};
    for (var i = 1; i < args.length; i += 2) {
      if (i + 1 >= args.length ||
          !{
            '--manifest',
            '--preflight',
            '--confirm-write',
            '--confirm-cleanup',
            '--for',
          }.contains(args[i]) ||
          options.containsKey(args[i])) {
        throw const StagingFailure('STAGING_ARGUMENT_REJECTED');
      }
      options[args[i]] = args[i + 1];
    }
    final issues = StagingReadiness.inspect(
      Platform.environment,
      command: command == 'check' ? options['--for'] ?? 'all' : command,
      manifestPath: options['--manifest'],
      preflightPath: options['--preflight'],
    );
    if ({'reader-denial', 'writer-test', 'rules-test'}.contains(command) &&
        options['--confirm-write'] != StagingConfig.project) {
      issues.add({
        'setting': '--confirm-write',
        'code': 'STAGING_WRITE_CONFIRMATION_REQUIRED',
      });
    }
    if (command == 'cleanup' && options['--confirm-cleanup'] == null) {
      issues.add({
        'setting': '--confirm-cleanup',
        'code': 'STAGING_CLEANUP_CONFIRMATION_REQUIRED',
      });
    }
    if (issues.isNotEmpty) throw StagingReadinessFailure(issues);
    if (command == 'check') {
      stdout.writeln(
        jsonEncode({
          'status': 'locally_ready',
          'project': StagingConfig.project,
          'networkRequests': 0,
          'cloudSuccessClaimed': false,
          'pendingCloudChecks': [
            'live IAM and inherited grants',
            'Auth signature/account/roles and synthetic profile',
            'resident Rules enforcement',
            'actual query index coverage',
            'cleanup delete permission requires separate approval',
          ],
        }),
      );
      return;
    }
    // BOTH credential targets validated before OAuth, Auth, Firestore or gcloud.
    final config = StagingConfig.load(Platform.environment);
    manifestPath = options['--manifest'];
    if (manifestPath == null ||
        !p.isAbsolute(manifestPath) ||
        !manifestPath.endsWith('.json')) {
      throw const StagingFailure('STAGING_MANIFEST_PATH_REQUIRED');
    }
    if (command == 'plan') {
      if (File(manifestPath).existsSync()) {
        throw const StagingFailure('STAGING_MANIFEST_ALREADY_EXISTS');
      }
      manifest = StagingManifest.fresh();
      manifest.save(manifestPath);
      stdout.writeln(
        jsonEncode({
          'status': 'planned',
          'project': StagingConfig.project,
          'runId': manifest.runId,
          'plannedDocuments': manifest.paths.length,
          'networkRequests': 0,
        }),
      );
      return;
    }
    manifest = StagingManifest.fromJson(
      jsonDecode(File(manifestPath).readAsStringSync()) as Map,
    );
    config.preflight(options['--preflight'] ?? '');
    if ({'reader-denial', 'writer-test', 'rules-test'}.contains(command) &&
        options['--confirm-write'] != StagingConfig.project) {
      throw const StagingFailure('STAGING_WRITE_CONFIRMATION_REQUIRED');
    }
    if (command == 'cleanup') {
      if (options['--confirm-cleanup'] != manifest.runId) {
        throw const StagingFailure('STAGING_CLEANUP_CONFIRMATION_REQUIRED');
      }
      final preflight =
          jsonDecode(File(options['--preflight']!).readAsStringSync()) as Map;
      if (preflight['cleanupDeleteAllowed'] != true) {
        throw const StagingFailure(
          'STAGING_CLEANUP_DELETE_PERMISSION_REQUIRED',
        );
      }
    }
    String? token;
    final shared = <String>{};
    if (command == 'writer-test' || command == 'rules-test') {
      final admin = config.require('STAGING_ADMIN_UID'),
          resident = config.require('STAGING_RESIDENT_UID');
      if (!FirebaseUser.validUid(admin) ||
          !FirebaseUser.validUid(resident) ||
          admin == resident) {
        throw const StagingFailure('STAGING_AUTH_IDENTITIES_REJECTED');
      }
      token = readToken(
        config,
        command == 'writer-test'
            ? 'STAGING_ADMIN_TOKEN_FILE'
            : 'STAGING_RESIDENT_TOKEN_FILE',
        command == 'writer-test' ? admin : resident,
      );
      config.require('STAGING_AUTH_API_KEY');
      shared.addAll({
        'admin_roles/$admin',
        'admin_roles/$resident',
        'users/$resident',
      });
    }
    final factory = config.factory();
    final reader = StagingTransport(
      await (command == 'reader-denial'
          ? factory.createStagingReaderDenialClient()
          : factory.createReader()),
      manifest,
      sharedReads: shared,
    );
    clients.add(reader);
    Map<String, Object?> result;
    if (command == 'probe') {
      final metadata = await reader
          .get(stagingUri(''))
          .timeout(const Duration(seconds: 20));
      if (metadata.statusCode != 200 ||
          jsonDecode(metadata.body)['name'] != StagingConfig.db) {
        throw const StagingFailure('STAGING_DATABASE_PROBE_FAILED');
      }
      final sample = await stagingGet(reader, 'sos_events/${manifest.event}');
      result = {
        'status': 'read_ok',
        'httpStatus': 200,
        'project': StagingConfig.project,
        'database': StagingConfig.database,
        'identity': 'reader',
        'writes': 0,
        'documentsRead': sample == null ? 0 : 1,
      };
    } else if (command == 'reader-denial') {
      recordManifest = true;
      result = await stagingReaderDenial(reader, manifest);
    } else if (command == 'rules-test') {
      if (manifest.state != 'passed') {
        throw const StagingFailure('STAGING_WRITER_RUN_REQUIRED');
      }
      auth = FirebaseAdminAuth(
        project: StagingConfig.project,
        database: StagingConfig.database,
        apiKey: config.require('STAGING_AUTH_API_KEY'),
        client: http.Client(),
        roles: FirestoreReadonlyReader(reader),
      );
      try {
        await auth.authenticate('Bearer $token');
        throw const StagingFailure('STAGING_RESIDENT_HAS_ADMIN_ROLE');
      } on FirebaseAdminException catch (e) {
        if (e.statusCode != 403 || e.code != 'FIREBASE_ADMIN_REQUIRED') rethrow;
      }
      final resident = StagingTransport(
        _ResidentClient(token!),
        manifest,
        rulesProbe: true,
      );
      clients.add(resident);
      recordManifest = true;
      result = await stagingRulesCheck(reader, resident, manifest);
    } else {
      final writer = StagingTransport(
        await factory.createStagingWriterFromImpersonatedAdc(),
        manifest,
        sharedReads: shared,
        cleanup: command == 'cleanup',
      );
      clients.add(writer);
      recordManifest = true;
      if (command == 'cleanup') {
        result = await stagingCleanup(
          writer,
          manifest,
          options['--confirm-cleanup']!,
        );
      } else {
        auth = FirebaseAdminAuth(
          project: StagingConfig.project,
          database: StagingConfig.database,
          apiKey: config.require('STAGING_AUTH_API_KEY'),
          client: http.Client(),
          roles: FirestoreReadonlyReader(reader),
        );
        result = await StagingBusinessCheck(
          manifest,
          reader,
          writer,
          auth,
          'Bearer $token',
          config.require('STAGING_RESIDENT_UID'),
          checkpoint: () => manifest!.save(manifestPath!),
        ).run();
      }
    }
    if (recordManifest) manifest.save(manifestPath);
    stdout.writeln(jsonEncode({...result, 'runId': manifest.runId}));
  } catch (error) {
    if (recordManifest && manifest != null && manifestPath != null) {
      try {
        manifest.save(manifestPath);
      } catch (_) {
        /* Do not disclose paths or credentials. */
      }
    }
    final code = error is StagingFailure
        ? error.code
        : error is FirestoreAuthException
        ? error.code
        : error is TimeoutException
        ? 'STAGING_TIMEOUT_RECONCILE_MANIFEST'
        : error is FirebaseAdminException
        ? error.code
        : error is FirebaseConnectionException
        ? error.code
        : error is SosException
        ? error.code
        : error is SupplyException
        ? error.code
        : 'STAGING_ACCEPTANCE_FAILED';
    stderr.writeln(
      jsonEncode({
        'status': 'failed',
        'code': code,
        'cloudSuccessClaimed': false,
        if (error is StagingReadinessFailure) 'issues': error.issues,
        if (error is StagingReadinessFailure) 'networkRequests': 0,
      }),
    );
    exitCode = 1;
  } finally {
    auth?.close();
    for (final client in clients.reversed) {
      client.close();
    }
  }
}
