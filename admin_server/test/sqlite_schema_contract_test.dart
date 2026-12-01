import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:admin_server/database/production_database.dart';
import 'package:admin_server/database/sqlite_schema_contract.dart';
import 'package:admin_server/core/models/admin.dart';
import '../bin/admin_server.dart' as api;
import 'support/sqlite_schema_fixture.dart';

void main() {
  late Directory root;
  late String path;
  setUp(() {
    root = Directory.systemTemp.createTempSync('hucares_schema_contract_');
    path = p.join(root.path, 'synthetic.sqlite');
  });
  tearDown(() {
    expect(p.basename(root.path), startsWith('hucares_schema_contract_'));
    root.deleteSync(recursive: true);
  });
  String digest() => sha256.convert(File(path).readAsBytesSync()).toString();
  Future<void> rejectBeforeBind({String? reason}) async {
    final before = digest();
    var bind = false, services = false, ready = false;
    await expectLater(
      api.runProductionServer(
        environment: {
          'ADMIN_SQLITE_PATH': path,
          'FIREBASE_ENABLED': 'false',
          'NOTIFICATIONS_ENABLED': 'false',
        },
        initializeServices: (_) async {
          services = true;
        },
        bindServer: () async {
          bind = true;
          throw StateError('MUST_NOT_BIND');
        },
        announce: (_) {
          ready = true;
        },
      ),
      throwsA(
        isA<DatabaseStartupException>()
            .having((e) => e.code, 'safe code', 'DATABASE_SCHEMA_INCOMPATIBLE')
            .having(
              (e) => e.message,
              'diagnostic',
              reason == null ? isNotEmpty : contains(reason),
            ),
      ),
    );
    expect(bind, false);
    expect(services, false);
    expect(ready, false);
    expect(digest(), before);
  }

  test(
    'complete real-DDL fixture satisfies column, affinity, PK, unique and FK contract without writes',
    () async {
      createSyntheticSchema(path, SyntheticSchema.compatible).dispose();
      final before = digest();
      var ready = false;
      await api.runProductionServer(
        environment: {'ADMIN_SQLITE_PATH': path, 'FIREBASE_ENABLED': 'false'},
        initializeServices: (_) async {},
        bindServer: () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        requestLoop: (_) async {},
        announce: (_) {
          ready = true;
        },
      );
      expect(ready, true);
      expect(digest(), before);
    },
  );
  for (final spec in [
    (SyntheticSchema.missingAdminZone, 'admins.zoneId'),
    (SyntheticSchema.legacy, 'supply_requests'),
    (SyntheticSchema.empty, 'admins'),
    (SyntheticSchema.partial, 'users'),
  ]) {
    test(
      '${spec.$1.name} is rejected before services or bind with no automatic repair',
      () async {
        createSyntheticSchema(path, spec.$1).dispose();
        await rejectBeforeBind(reason: spec.$2);
      },
    );
  }
  for (final table in ProductionDatabase.requiredColumns.keys) {
    test('missing table $table is diagnosed without schema creation', () async {
      final db = createSyntheticSchema(path, SyntheticSchema.compatible);
      db.execute('DROP TABLE "$table"');
      db.dispose();
      await rejectBeforeBind(reason: table);
    });
  }
  test(
    'matching column names with TEXT stock are structurally incompatible',
    () async {
      final db = createSyntheticSchema(path, SyntheticSchema.compatible);
      db.execute('DROP TABLE inventory');
      db.execute(
        'CREATE TABLE inventory(id INTEGER PRIMARY KEY,name TEXT,category TEXT,unit TEXT,stockQty TEXT,reservedQty INTEGER,neededQty INTEGER,updatedAt TEXT)',
      );
      db.dispose();
      await rejectBeforeBind(reason: 'inventory.stockQty type affinity');
    },
  );
  test(
    'legacy NOT NULL GPS rejects before listening rather than inventing zero coordinates',
    () async {
      final db = createSyntheticSchema(path, SyntheticSchema.compatible);
      final ddl =
          db
                  .select(
                    "SELECT sql FROM sqlite_master WHERE name='health_reports'",
                  )
                  .single['sql']
              as String;
      db.execute('DROP TABLE health_reports');
      db.execute(ddl.replaceFirst('lat REAL', 'lat REAL NOT NULL'));
      db.dispose();
      await rejectBeforeBind(reason: 'health_reports.lat must allow NULL');
    },
  );
  test('required compound primary key cannot be omitted', () async {
    final db = createSyntheticSchema(path, SyntheticSchema.compatible);
    db.execute('DROP TABLE station_inventory');
    db.execute(
      'CREATE TABLE station_inventory(stationId TEXT,itemId INTEGER,stockQty INTEGER,reservedQty INTEGER,updatedAt TEXT,FOREIGN KEY(stationId) REFERENCES stations(stationId),FOREIGN KEY(itemId) REFERENCES inventory(id))',
    );
    db.dispose();
    await rejectBeforeBind(reason: 'station_inventory primary key');
  });
  test(
    'username uniqueness is required; a partial unique index is not a replacement',
    () async {
      final db = createSyntheticSchema(path, SyntheticSchema.compatible);
      db.execute('DROP TABLE admins');
      db.execute(
        'CREATE TABLE admins(id INTEGER PRIMARY KEY,username TEXT,password TEXT,zoneId TEXT)',
      );
      db.execute(
        'CREATE UNIQUE INDEX partial_admin ON admins(username) WHERE id>0',
      );
      db.dispose();
      await rejectBeforeBind(reason: 'admins.username unique key');
    },
  );
  test('inventory upsert tables must retain declared foreign keys', () async {
    final db = createSyntheticSchema(path, SyntheticSchema.compatible);
    db.execute('DROP TABLE station_inventory');
    db.execute(
      'CREATE TABLE station_inventory(stationId TEXT NOT NULL,itemId INTEGER NOT NULL,stockQty INTEGER NOT NULL,reservedQty INTEGER NOT NULL,updatedAt TEXT NOT NULL,PRIMARY KEY(stationId,itemId))',
    );
    db.dispose();
    await rejectBeforeBind(reason: 'foreign key declaration');
  });
  test('view cannot substitute for a required writable table', () async {
    final db = createSyntheticSchema(path, SyntheticSchema.compatible);
    db.execute('ALTER TABLE admins RENAME TO renamed_admins');
    db.execute('CREATE VIEW admins AS SELECT * FROM renamed_admins');
    db.dispose();
    await rejectBeforeBind(reason: 'admins');
  });
  test(
    'nonunique transfer lookup indexes are documented performance aids, not an automatic migration',
    () {
      final fixture = createSyntheticSchema(path, SyntheticSchema.compatible);
      fixture.execute('DROP INDEX station_transfers_destination_status');
      fixture.execute('DROP INDEX station_transfers_source_status');
      fixture.dispose();
      final before = digest();
      final db = ProductionDatabase.openExisting(path);
      try {
        expect(
          db.select(
            "SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'station_transfers_%'",
          ),
          isEmpty,
        );
      } finally {
        db.dispose();
      }
      expect(digest(), before);
    },
  );
  test(
    'nullable zoneId remains NULL; model fallback is not persisted or treated as authorization',
    () {
      final fixture = createSyntheticSchema(path, SyntheticSchema.compatible);
      fixture.execute(
        'INSERT INTO admins(id,username,password,zoneId) VALUES(9,?,?,NULL)',
        ['SYNTHETIC_ADMIN', 'SYNTHETIC-ONLY-PASSWORD'],
      );
      fixture.dispose();
      final before = digest();
      final db = ProductionDatabase.openExisting(path);
      try {
        final row = db.select('SELECT * FROM admins').single;
        expect(row['zoneId'], isNull);
        expect(Admin.fromMap(Map<String, Object?>.from(row)).zoneId, 'unknown');
        expect(db.select('SELECT zoneId FROM admins').single['zoneId'], isNull);
      } finally {
        db.dispose();
      }
      expect(digest(), before);
    },
  );
  test('stock source and SQL aliases are not new physical columns', () {
    final db = createSyntheticSchema(path, SyntheticSchema.compatible);
    try {
      final inventory = db
          .select('PRAGMA table_info(inventory)')
          .map((r) => r['name'])
          .toSet();
      expect(inventory, contains('id'));
      expect(inventory, isNot(contains('itemId')));
      expect(inventory, isNot(contains('availableQty')));
      final supply = db
          .select('PRAGMA table_info(supply_requests)')
          .map((r) => r['name'])
          .toSet();
      expect(supply, isNot(contains('itemName')));
      expect(supply, isNot(contains('stationName')));
    } finally {
      db.dispose();
    }
  });
  test(
    'known dormant getHotZones SQL references undefined columns; do not invent a migration',
    () {
      final db = createSyntheticSchema(path, SyntheticSchema.compatible);
      final source = File(
        'lib/database/database_service.dart',
      ).readAsStringSync();
      final sql = RegExp(
        "getHotZones\\(\\) async \\{[\\s\\S]*?select\\('''([\\s\\S]*?)'''",
        multiLine: true,
      ).firstMatch(source)!.group(1)!;
      try {
        expect(() => db.prepare(sql), throwsA(isA<SqliteException>()));
        final names = db
            .select('PRAGMA table_info(supply_requests)')
            .map((r) => r['name']);
        expect(names, isNot(contains('gridId')));
        expect(names, isNot(contains('zoneId')));
      } finally {
        db.dispose();
      }
    },
  );
  test('SQLite affinity synonyms remain compatible with declared types', () {
    expect(SqliteSchemaContract.affinity('BIGINT'), 'INTEGER');
    expect(SqliteSchemaContract.affinity('VARCHAR(80)'), 'TEXT');
    expect(SqliteSchemaContract.affinity('DOUBLE PRECISION'), 'REAL');
    final fixture = createSyntheticSchema(path, SyntheticSchema.compatible);
    fixture.execute('ALTER TABLE admins ADD COLUMN harmlessExtra TEXT');
    fixture.dispose();
    final db = ProductionDatabase.openExisting(path);
    db.dispose();
  });
}
