import 'dart:io';
import 'package:sqlite3/sqlite3.dart';
import 'package:admin_server/database/database_service.dart';

enum SyntheticSchema { compatible, missingAdminZone, legacy, empty, partial }

/// Only new synthetic files supplied by tests; no init(), Seed or production path.
Database createSyntheticSchema(String path, SyntheticSchema kind) {
  final db = sqlite3.open(path);
  try {
    if (kind == SyntheticSchema.empty) return db;
    final source = File(
      'lib/database/database_service.dart',
    ).readAsStringSync();
    for (final table in [
      'admins',
      'users',
      'health_reports',
      'inventory',
      'allocations',
      'supply_requests',
      'emergency_requests',
      'stations',
      'station_inventory',
    ]) {
      final sql = RegExp(
        "'''\\s*(CREATE TABLE IF NOT EXISTS $table\\s*\\([\\s\\S]*?)'''",
      ).firstMatch(source)!.group(1)!;
      db.execute(sql);
      if (kind == SyntheticSchema.partial) break;
    }
    if (kind != SyntheticSchema.missingAdminZone) {
      db.execute('ALTER TABLE admins ADD COLUMN zoneId TEXT');
    }
    if (kind != SyntheticSchema.legacy && kind != SyntheticSchema.partial) {
      DatabaseService.createStationTransferSchema(db);
      DatabaseService.ensureSupplyRequestSchema(db);
    }
    return db;
  } catch (_) {
    db.dispose();
    rethrow;
  }
}
