import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'sqlite_schema_contract.dart';

class DatabaseStartupException implements Exception {
  final String code;
  final String message;
  const DatabaseStartupException(this.code, this.message);
  @override
  String toString() => '$code: $message';
}

/// Production never creates a database, schema, accounts or demo data.
class ProductionDatabase {
  static String configuredPath(Map<String, String> environment) {
    final value = environment['ADMIN_SQLITE_PATH'];
    if (value == null || value.isEmpty) {
      throw const DatabaseStartupException(
        'DATABASE_PATH_REQUIRED',
        'Set ADMIN_SQLITE_PATH to an existing absolute SQLite file',
      );
    }
    try {
      validatePath(value);
    } on FileSystemException {
      throw const DatabaseStartupException(
        'DATABASE_PATH_UNREADABLE',
        'Cannot inspect the configured file or its ancestors; check filesystem permissions',
      );
    }
    return value;
  }

  static void validatePath(String value) {
    if (!p.isAbsolute(value) ||
        p.normalize(value) != value ||
        value.trim() != value ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      throw const DatabaseStartupException(
        'DATABASE_PATH_INVALID',
        'ADMIN_SQLITE_PATH must be a normalized absolute file path',
      );
    }
    var current = value;
    while (true) {
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (current == value && type == FileSystemEntityType.notFound) {
        throw const DatabaseStartupException(
          'DATABASE_NOT_FOUND',
          'Configured SQLite file must already exist; no fallback is allowed',
        );
      }
      final expected = current == value
          ? FileSystemEntityType.file
          : FileSystemEntityType.directory;
      if (type != expected) {
        throw const DatabaseStartupException(
          'DATABASE_PATH_UNSAFE',
          'Database and ancestors must not be links or unexpected file types',
        );
      }
      final resolved = current == value
          ? File(current).resolveSymbolicLinksSync()
          : Directory(current).resolveSymbolicLinksSync();
      if (!p.equals(resolved, current)) {
        throw const DatabaseStartupException(
          'DATABASE_PATH_UNSAFE',
          'Database path aliases are not allowed',
        );
      }
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
  }

  /// Existing API contract only. No ALTER/CREATE, version upgrade or backfill.
  static const requiredColumns = <String, List<String>>{
    'admins': ['id', 'username', 'password', 'zoneId'],
    'users': [
      'id',
      'name',
      'phone',
      'area',
      'emergencyContactName',
      'emergencyContactPhone',
      'emergencyContactRelation',
      'bloodType',
      'medicalInfo',
      'registeredAt',
    ],
    'health_reports': [
      'id',
      'uuid',
      'reporterId',
      'name',
      'phone',
      'bloodType',
      'status',
      'description',
      'lat',
      'lng',
      'address',
      'reportTime',
      'receiverAdminId',
      'hopCount',
      'receivedAt',
    ],
    'inventory': [
      'id',
      'name',
      'category',
      'unit',
      'stockQty',
      'reservedQty',
      'neededQty',
      'updatedAt',
    ],
    'allocations': [
      'id',
      'itemId',
      'zoneId',
      'quantity',
      'status',
      'createdAt',
    ],
    'supply_requests': [
      'id',
      'requestId',
      'userId',
      'itemId',
      'qty',
      'stationId',
      'lat',
      'lng',
      'address',
      'status',
      'createdAt',
      'receiverAdminId',
      'hopCount',
      'receivedAt',
      'volunteerId',
      'claimedAt',
      'completedAt',
      'reportedAt',
      'assignmentType',
      'assignedBy',
      'reservedAt',
      'dispatchedAt',
      'dispatchedBy',
      'completedBy',
      'reviewStatus',
      'reviewReasons',
      'reviewedBy',
      'reviewedAt',
      'reviewNote',
    ],
    'emergency_requests': [
      'id',
      'emergencyId',
      'userId',
      'userName',
      'phone',
      'latitude',
      'longitude',
      'address',
      'status',
      'receiverAdminId',
      'hopCount',
      'sentAt',
      'receivedAt',
    ],
    'stations': ['stationId', 'name', 'type', 'lat', 'lng', 'address'],
    'station_inventory': [
      'stationId',
      'itemId',
      'stockQty',
      'reservedQty',
      'updatedAt',
    ],
    'station_transfers': [
      'transferId',
      'fromStationId',
      'toStationId',
      'itemId',
      'qty',
      'status',
      'createdBy',
      'createdAt',
      'shippedAt',
      'receivedAt',
    ],
  };

  static Database openExisting(String path) {
    Database? db;
    try {
      validatePath(path);
      // readWrite, unlike the package default readWriteCreate, cannot create a file.
      db = sqlite3.open(path, mode: OpenMode.readWrite);
      for (final entry in requiredColumns.entries) {
        final table = db.select("SELECT type FROM sqlite_master WHERE name=?", [
          entry.key,
        ]);
        if (table.isEmpty || table.single['type'] != 'table') {
          throw DatabaseStartupException(
            'DATABASE_SCHEMA_INCOMPATIBLE',
            'Required table missing: ${entry.key}; apply a reviewed migration separately',
          );
        }
        final info = db.select('PRAGMA table_info(${entry.key})');
        final columns = info.map((row) => row['name']).toSet();
        final missing = entry.value
            .where((name) => !columns.contains(name))
            .toList();
        if (missing.isNotEmpty) {
          throw DatabaseStartupException(
            'DATABASE_SCHEMA_INCOMPATIBLE',
            'Required columns missing: ${entry.key}.${missing.join(',')}; no automatic migration',
          );
        }
        final issues = SqliteSchemaContract.issues(
          db,
          entry.key,
          info,
          entry.value,
        );
        if (issues.isNotEmpty) {
          throw DatabaseStartupException(
            'DATABASE_SCHEMA_INCOMPATIBLE',
            'Structural contract mismatch: ${issues.join('; ')}; no automatic migration',
          );
        }
      }
      if (db.select('PRAGMA quick_check(1)').single.values.single != 'ok') {
        throw const DatabaseStartupException(
          'DATABASE_INTEGRITY_FAILED',
          'SQLite integrity validation failed',
        );
      }
      return db;
    } on DatabaseStartupException {
      db?.dispose();
      rethrow;
    } catch (_) {
      db?.dispose();
      throw const DatabaseStartupException(
        'DATABASE_VALIDATION_FAILED',
        'Cannot open or validate SQLite; check path, permissions and schema offline',
      );
    }
  }
}
