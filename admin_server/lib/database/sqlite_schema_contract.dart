import 'package:sqlite3/sqlite3.dart';

/// Read-only structural requirements derived from existing DDL/SQL, not a migration.
class SqliteSchemaContract {
  static const integerColumns = <String, Set<String>>{
    'admins': {'id'},
    'health_reports': {'id', 'hopCount'},
    'inventory': {'id', 'stockQty', 'reservedQty', 'neededQty'},
    'allocations': {'id', 'itemId', 'quantity'},
    'supply_requests': {
      'id',
      'itemId',
      'qty',
      'hopCount',
      'assignedBy',
      'dispatchedBy',
      'completedBy',
      'reviewedBy',
    },
    'emergency_requests': {'id', 'hopCount'},
    'station_inventory': {'itemId', 'stockQty', 'reservedQty'},
    'station_transfers': {'itemId', 'qty'},
  };
  static const realColumns = <String, Set<String>>{
    'health_reports': {'lat', 'lng'},
    'supply_requests': {'lat', 'lng'},
    'emergency_requests': {'latitude', 'longitude'},
    'stations': {'lat', 'lng'},
  };
  static const primaryKeys = <String, List<String>>{
    'admins': ['id'],
    'users': ['id'],
    'health_reports': ['id'],
    'inventory': ['id'],
    'allocations': ['id'],
    'supply_requests': ['id'],
    'emergency_requests': ['id'],
    'stations': ['stationId'],
    'station_inventory': ['stationId', 'itemId'],
    'station_transfers': ['transferId'],
  };
  static const uniqueKeys = <String, List<List<String>>>{
    'admins': [
      ['username'],
    ],
    'health_reports': [
      ['uuid'],
    ],
    'supply_requests': [
      ['requestId'],
    ],
    'emergency_requests': [
      ['emergencyId'],
    ],
  };
  static const foreignKeys = <String, Map<String, String>>{
    'station_inventory': {
      'stationId': 'stations.stationId',
      'itemId': 'inventory.id',
    },
    'station_transfers': {
      'fromStationId': 'stations.stationId',
      'toStationId': 'stations.stationId',
      'itemId': 'inventory.id',
    },
  };
  // Existing ingestion explicitly stores unknown location/event time as NULL.
  // zoneId policy remains undecided: accept nullable TEXT without backfill.
  static const nullableColumns = <String, Set<String>>{
    'health_reports': {'lat', 'lng', 'address', 'reportTime'},
    'emergency_requests': {'latitude', 'longitude', 'address', 'sentAt'},
    'supply_requests': {'lat', 'lng', 'address', 'reportedAt'},
  };

  static String expectedAffinity(String table, String column) {
    if (integerColumns[table]?.contains(column) == true) return 'INTEGER';
    if (realColumns[table]?.contains(column) == true) return 'REAL';
    return 'TEXT';
  }

  static String affinity(String declared) {
    final type = declared.toUpperCase();
    if (type.contains('INT')) return 'INTEGER';
    if (type.contains('CHAR') ||
        type.contains('CLOB') ||
        type.contains('TEXT')) {
      return 'TEXT';
    }
    if (type.isEmpty || type.contains('BLOB')) return 'BLOB';
    if (type.contains('REAL') ||
        type.contains('FLOA') ||
        type.contains('DOUB')) {
      return 'REAL';
    }
    return 'NUMERIC';
  }

  /// Returns only canonical contract identifiers, never row values/raw SQL errors.
  static List<String> issues(
    Database db,
    String table,
    ResultSet info,
    List<String> requiredColumns,
  ) {
    final result = <String>[];
    for (final name in requiredColumns) {
      final row = info.firstWhere((row) => row['name'] == name);
      if (affinity(row['type'] as String) != expectedAffinity(table, name)) {
        result.add('$table.$name type affinity');
      }
      if (nullableColumns[table]?.contains(name) == true &&
          row['notnull'] == 1) {
        result.add('$table.$name must allow NULL');
      }
    }
    final keys = info.where((row) => (row['pk'] as int) > 0).toList()
      ..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
    if (keys.map((r) => r['name']).join(',') != primaryKeys[table]!.join(',')) {
      result.add('$table primary key');
    }
    final unique = <String>[];
    for (final index in db.select('PRAGMA index_list("$table")')) {
      if (index['unique'] == 1 && index['partial'] == 0) {
        // Index names come from SQLite metadata and are escaped, never interpolated raw.
        final name = (index['name'] as String).replaceAll('"', '""');
        final columns = db.select('PRAGMA index_info("$name")');
        unique.add(columns.map((r) => r['name']).join(','));
      }
    }
    for (final key in uniqueKeys[table] ?? const <List<String>>[]) {
      if (!unique.contains(key.join(','))) {
        result.add('$table.${key.join(',')} unique key');
      }
    }
    final references = db.select('PRAGMA foreign_key_list("$table")');
    for (final entry
        in (foreignKeys[table] ?? const <String, String>{}).entries) {
      if (!references.any(
        (row) =>
            row['from'] == entry.key &&
            '${row['table']}.${row['to']}' == entry.value,
      )) {
        result.add('$table.${entry.key} foreign key declaration');
      }
    }
    return result;
  }
}
