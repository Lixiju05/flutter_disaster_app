import 'package:http/http.dart' as http;
import '../admin_session_store.dart';
import '../firebase/firebase_connection.dart';
import '../firebase/firestore_client_factory.dart';
import 'firestore_sos_event_store.dart';
import 'sos_event.dart';
import 'sos_event_service.dart';

/// A separate capability, never changes FIREBASE_READ_ONLY or reader ADC.
Future<SosEventService?> createSosEventService({
  required Map<String, String> environment,
  required AdminSessionStore sessions,
  required Future<bool> Function(int) adminExists,
  Future<http.Client> Function()? approvedWriterClientFactory,
  Future<http.Client> Function()? approvedReaderClientFactory,
  FirestoreClientFactory? firestoreClientFactory,
  SosAdminGuard? adminGuard,
  Uri? emulator,
}) async {
  bool flag(String key) {
    final value = environment[key] ?? 'false';
    if (!const ['true', 'false'].contains(value)) {
      throw const SosException(503, 'SOS_CONFIGURATION_INVALID');
    }
    return value == 'true';
  }

  final enabled = flag('SOS_ENABLED');
  final writes = flag('SOS_WRITES_ENABLED');
  final reads = flag('SOS_READS_ENABLED');
  if (!enabled) {
    if (writes || reads) {
      throw const SosException(503, 'SOS_CONFIGURATION_INVALID');
    }
    return null; // No client factory, ADC discovery or network.
  }
  final project = environment['SOS_FIREBASE_PROJECT_ID']?.trim();
  final database = environment['SOS_FIREBASE_DATABASE_ID']?.trim();
  final sharedProject = environment['FIREBASE_PROJECT_ID']?.trim();
  final ids = (environment['SOS_ADMIN_IDS'] ?? '')
      .split(',')
      .map((s) => int.tryParse(s.trim()))
      .toList();
  if ((!writes && !reads) ||
      project == null ||
      database == null ||
      !RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(project) ||
      (database != '(default)' &&
          !RegExp(r'^[a-z][a-z0-9-]{2,61}[a-z0-9]$').hasMatch(database)) ||
      (sharedProject != null && project != sharedProject) ||
      (environment.containsKey('FIREBASE_DATABASE_ID') &&
          environment['FIREBASE_DATABASE_ID']?.trim() != database) ||
      environment['SOS_SCOPE'] != 'project' ||
      (adminGuard == null && ids.any((id) => id == null || id <= 0))) {
    throw const SosException(503, 'SOS_CONFIGURATION_INVALID');
  }
  var writerFactory = approvedWriterClientFactory;
  if (writes && writerFactory == null) {
    final shared =
        firestoreClientFactory ??
        FirestoreClientFactory(
          environment: environment,
          projectId: project,
          databaseId: database,
        );
    if (shared.projectId != project || shared.databaseId != database) {
      throw const SosException(503, 'SOS_CONFIGURATION_INVALID');
    }
    if (!shared.writerEnabled) {
      throw const SosException(503, 'SOS_APPROVED_WRITER_REQUIRED');
    }
    writerFactory = shared.createWriter;
  }
  http.Client? reader;
  http.Client? writer;
  try {
    if (reads) {
      reader = await (approvedReaderClientFactory ?? createFirebaseAdcClient)();
    }
    if (writes) writer = await writerFactory!();
    return SosEventService(
      FirestoreSosEventStore(
        project,
        writer ?? reader!,
        databaseId: database,
        readClient: reader,
        allowWrites: writes,
        emulator: emulator,
      ),
      adminGuard ??
          SosAdminGuard(sessions, adminExists, ids.cast<int>().toSet()),
      writesEnabled: writes,
      readsEnabled: reads,
    );
  } catch (_) {
    reader?.close();
    if (!identical(writer, reader)) writer?.close();
    rethrow;
  }
}
