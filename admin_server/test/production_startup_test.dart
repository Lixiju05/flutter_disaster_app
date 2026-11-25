import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:admin_server/database/database_service.dart';
import 'package:admin_server/database/production_database.dart';
import 'package:admin_server/services/firebase/firebase_connection.dart';
import 'package:admin_server/services/firebase/firebase_config.dart';
import 'package:admin_server/services/firebase/firebase_reports_bootstrap.dart';
import '../bin/admin_server.dart' as api;

/// All paths below are freshly created synthetic fixtures, never admin.db.
void main() {
  late Directory root;
  late String path;
  setUp(() {
    root = Directory.systemTemp.createTempSync('hucares_startup_guard_');
    path = p.join(root.path, 'synthetic.sqlite');
  });
  tearDown(() {
    expect(p.basename(root.path), startsWith('hucares_startup_guard_'));
    root.deleteSync(recursive: true);
  });
  Map<String, String> config([String? database]) => {
    'ADMIN_SQLITE_PATH': ?database,
    'FIREBASE_ENABLED': 'false',
    'FIREBASE_USERS_ENABLED': 'false',
    'FIREBASE_REPORTS_ENABLED': 'false',
    'NOTIFICATIONS_ENABLED': 'false',
    'REVERSE_GEOCODING_DEMO': 'false',
  };
  String digest() => sha256.convert(File(path).readAsBytesSync()).toString();
  Future<void> fixture({bool zone = true}) async {
    await DatabaseService.init(
      databasePath: path,
      seedDemo: false,
      createDefaultAdmin: false,
    );
    final db = DatabaseService.instance;
    try {
      if (zone) await db.execute('ALTER TABLE admins ADD COLUMN zoneId TEXT');
      await db.execute(
        'INSERT INTO admins(id,username,password) VALUES(17,?,?)',
        ['SYNTHETIC_ADMIN', 'SYNTHETIC-ONLY-PASSWORD'],
      );
      await db.execute(
        "INSERT INTO inventory(id,name,category,unit,stockQty) VALUES(77,'SYNTHETIC_ITEM','test','unit',999)",
      );
      await db.execute(
        "INSERT INTO stations VALUES('OFFICE001','SYNTHETIC_CENTER','office',0,0,NULL)",
      );
      await db.execute(
        "INSERT INTO station_inventory VALUES('OFFICE001',77,41,3,'2026-01-01T00:00:00Z')",
      );
    } finally {
      db.close();
    }
  }

  Future<void> rejected(Map<String, String> env, {String? code}) async {
    var bound = false, services = false, announced = false;
    await expectLater(
      api.runProductionServer(
        environment: env,
        initializeServices: (_) async {
          services = true;
        },
        bindServer: () async {
          bound = true;
          throw StateError('MUST_NOT_BIND');
        },
        announce: (_) {
          announced = true;
        },
      ),
      throwsA(
        isA<DatabaseStartupException>().having(
          (e) => e.code,
          'safe error code',
          code ?? isNotEmpty,
        ),
      ),
    );
    expect(bound, false);
    expect(services, false);
    expect(announced, false);
  }

  test(
    'missing configuration refuses before services or HTTP and creates nothing',
    () async {
      await rejected(config(), code: 'DATABASE_PATH_REQUIRED');
      expect(root.listSync(), isEmpty);
    },
  );
  test(
    'relative path refuses without falling back to working-directory data',
    () async {
      await rejected(
        config('relative/synthetic.sqlite'),
        code: 'DATABASE_PATH_INVALID',
      );
      expect(root.listSync(), isEmpty);
    },
  );
  test(
    'nonexistent absolute file refuses and does not create its parent',
    () async {
      final missing = p.join(root.path, 'missing', 'synthetic.sqlite');
      await rejected(config(missing), code: 'DATABASE_NOT_FOUND');
      expect(Directory(p.dirname(missing)).existsSync(), false);
    },
  );
  test('directory path refuses as wrong file type', () async {
    await rejected(config(root.path), code: 'DATABASE_PATH_UNSAFE');
  });
  test('junction/linked ancestor refuses before services or HTTP', () async {
    await fixture();
    final alias = p.join(root.path, 'linked-parent');
    if (Platform.isWindows) {
      expect(
        Process.runSync('cmd', [
          '/c',
          'mklink',
          '/J',
          alias,
          root.path,
        ]).exitCode,
        0,
      );
    } else {
      Link(alias).createSync(root.path);
    }
    try {
      await rejected(
        config(p.join(alias, 'synthetic.sqlite')),
        code: 'DATABASE_PATH_UNSAFE',
      );
    } finally {
      Link(alias).deleteSync();
    }
  });
  test('file symlink refuses instead of opening its synthetic target', () async {
    await fixture();
    final before = digest();
    final alias = p.join(root.path, 'linked.sqlite');
    try {
      Link(alias).createSync(path);
    } on FileSystemException catch (error) {
      if (Platform.isWindows && [1314, 5].contains(error.osError?.errorCode)) {
        markTestSkipped(
          'Windows file-symlink privilege unavailable; junction tested separately',
        );
        return;
      }
      rethrow;
    }
    try {
      await rejected(config(alias), code: 'DATABASE_PATH_UNSAFE');
      expect(digest(), before);
    } finally {
      Link(alias).deleteSync();
    }
  });
  test('non-SQLite file refuses without modifying it', () async {
    File(path).writeAsStringSync('SYNTHETIC-NOT-SQLITE');
    final before = digest();
    await rejected(config(path), code: 'DATABASE_VALIDATION_FAILED');
    expect(digest(), before);
  });
  test('empty SQLite file refuses without creating schema or admin', () async {
    sqlite3.open(path).dispose();
    final before = digest();
    await rejected(config(path), code: 'DATABASE_SCHEMA_INCOMPATIBLE');
    expect(digest(), before);
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      expect(db.select('SELECT name FROM sqlite_master'), isEmpty);
    } finally {
      db.dispose();
    }
  });
  test(
    'missing zoneId refuses with reviewed-migration message, never ALTERs',
    () async {
      await fixture(zone: false);
      final before = digest();
      await rejected(config(path), code: 'DATABASE_SCHEMA_INCOMPATIBLE');
      expect(digest(), before);
      final db = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        expect(
          db.select('PRAGMA table_info(admins)').map((r) => r['name']),
          isNot(contains('zoneId')),
        );
      } finally {
        db.dispose();
      }
    },
  );
  test(
    'outdated supply schema refuses rather than running additive migration',
    () async {
      await fixture();
      final db = sqlite3.open(path, mode: OpenMode.readWrite);
      db.execute('ALTER TABLE supply_requests DROP COLUMN reviewNote');
      db.dispose();
      final before = digest();
      await rejected(config(path), code: 'DATABASE_SCHEMA_INCOMPATIBLE');
      expect(digest(), before);
    },
  );
  test('existing-only mode rejects accidental seed or admin options', () async {
    await fixture();
    final before = digest();
    for (final options in [(true, false), (false, true)]) {
      await expectLater(
        DatabaseService.init(
          databasePath: path,
          validateExistingOnly: true,
          seedDemo: options.$1,
          createDefaultAdmin: options.$2,
        ),
        throwsA(
          isA<DatabaseStartupException>().having(
            (e) => e.code,
            'code',
            'DATABASE_STARTUP_OPTIONS_UNSAFE',
          ),
        ),
      );
    }
    expect(digest(), before);
  });
  test(
    'repeated existing-only initialization preserves every byte and business data',
    () async {
      await fixture();
      final before = digest();
      for (var i = 0; i < 2; i++) {
        await DatabaseService.init(
          databasePath: path,
          validateExistingOnly: true,
          seedDemo: false,
          createDefaultAdmin: false,
        );
        try {
          expect(
            (await DatabaseService.instance.select(
              'SELECT COUNT(*) AS n FROM admins',
            )).single['n'],
            1,
          );
          expect(
            (await DatabaseService.instance.select(
              'SELECT COUNT(*) AS n FROM users',
            )).single['n'],
            0,
          );
          for (final table in [
            'health_reports',
            'emergency_requests',
            'allocations',
            'supply_requests',
            'station_transfers',
          ]) {
            expect(
              (await DatabaseService.instance.select(
                'SELECT COUNT(*) AS n FROM $table',
              )).single['n'],
              0,
            );
          }
          expect(
            (await DatabaseService.instance.select(
              'SELECT stockQty,reservedQty FROM station_inventory',
            )).single.values.toList(),
            [41, 3],
          );
          expect(
            (await DatabaseService.instance.select(
              'SELECT COUNT(*) AS n FROM stations',
            )).single['n'],
            1,
          );
        } finally {
          DatabaseService.instance.close();
        }
        expect(digest(), before);
      }
    },
  );
  test(
    'default services disabled starts only after validation and emits READY after bind',
    () async {
      await fixture();
      final before = digest();
      final events = <String>[];
      await api.runProductionServer(
        environment: config(path),
        bindServer: () async {
          events.add('bind');
          return HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        },
        announce: (message) {
          expect(message, startsWith('READY '));
          events.add('ready');
        },
        requestLoop: (_) async {
          events.add('serve');
        },
      );
      expect(events, ['bind', 'ready', 'serve']);
      expect(digest(), before);
    },
  );
  test(
    'delayed mock Firebase initialization prevents premature bind or READY',
    () async {
      await fixture();
      final entered = Completer<void>(), release = Completer<void>();
      final events = <String>[];
      final running = api.runProductionServer(
        environment: {
          ...config(path),
          'FIREBASE_ENABLED': 'true',
          'FIREBASE_PROJECT_ID': 'hucares-startup-test',
          'FIREBASE_READ_ONLY': 'true',
          'FIREBASE_REPORTS_ENABLED': 'true',
          'FIREBASE_REPORTS_SCOPE': 'project',
          'FIREBASE_REPORTS_ADMIN_IDS': '17',
        },
        initializeServices: (env) async {
          events.add('service-start');
          entered.complete();
          api.firebaseReportsReader =
              await createFirebaseReportsReaderFromEnvironment(
                environment: env,
                authenticatedClientFactory: () async {
                  await release.future;
                  return MockClient((_) async => http.Response('{}', 200));
                },
              );
          events.add('service-ready');
        },
        bindServer: () async {
          events.add('bind');
          return HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        },
        announce: (message) {
          expect(message, contains('firebaseReports=initialized'));
          events.add('ready');
        },
        requestLoop: (_) async {
          events.add('serve');
        },
      );
      await entered.future;
      expect(events, ['service-start']);
      release.complete();
      await running;
      expect(events, [
        'service-start',
        'service-ready',
        'bind',
        'ready',
        'serve',
      ]);
    },
  );
  test(
    'mock Firebase failure aborts before HTTP and closes validated SQLite',
    () async {
      await fixture();
      final before = digest();
      var bound = false;
      await expectLater(
        api.runProductionServer(
          environment: config(path),
          initializeServices: (_) async {
            throw const FirebaseConnectionException('ADC_REJECTED', 'adc');
          },
          bindServer: () async {
            bound = true;
            throw StateError('MUST_NOT_BIND');
          },
        ),
        throwsA(isA<FirebaseConnectionException>()),
      );
      expect(bound, false);
      expect(digest(), before);
      // Exclusive rename is also a Windows handle-release check on this test file.
      File(path).renameSync('$path.closed');
      File('$path.closed').renameSync(path);
    },
  );
  test(
    'invalid Firebase configuration fails before services or HTTP',
    () async {
      await fixture();
      var bound = false, initialized = false;
      await expectLater(
        api.runProductionServer(
          environment: {...config(path), 'FIREBASE_REPORTS_ENABLED': 'invalid'},
          initializeServices: (_) async {
            initialized = true;
          },
          bindServer: () async {
            bound = true;
            throw StateError('MUST_NOT_BIND');
          },
        ),
        throwsA(
          isA<DatabaseStartupException>().having(
            (e) => e.code,
            'code',
            'STARTUP_FLAG_INVALID',
          ),
        ),
      );
      expect(bound, false);
      expect(initialized, false);
    },
  );
  test(
    'enabled reports with missing approval scope fails actual bootstrap before bind without ADC',
    () async {
      await fixture();
      var bound = false;
      final before = digest();
      await expectLater(
        api.runProductionServer(
          environment: {
            ...config(path),
            'FIREBASE_ENABLED': 'true',
            'FIREBASE_PROJECT_ID': 'hucares-startup-test',
            'FIREBASE_READ_ONLY': 'true',
            'FIREBASE_REPORTS_ENABLED': 'true',
          },
          bindServer: () async {
            bound = true;
            throw StateError('MUST_NOT_BIND');
          },
        ),
        throwsA(
          isA<FirebaseConfigurationException>().having(
            (e) => e.code,
            'code',
            'FIREBASE_REPORTS_CONFIGURATION',
          ),
        ),
      );
      expect(bound, false);
      expect(digest(), before);
    },
  );
  test(
    'actual CLI failure from unrelated cwd creates no fallback DB and leaks no supplied path',
    () async {
      final executable = File(Platform.resolvedExecutable).parent;
      final dart =
          File(
            p.join(executable.path, Platform.isWindows ? 'dart.exe' : 'dart'),
          ).existsSync()
          ? p.join(executable.path, Platform.isWindows ? 'dart.exe' : 'dart')
          : Platform.resolvedExecutable;
      final missing = p.join(root.path, 'SYNTHETIC_PRIVATE_PATH.sqlite');
      final result = await Process.run(
        dart,
        [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          File('bin/admin_server.dart').absolute.path,
        ],
        workingDirectory: root.path,
        environment: config(missing),
      );
      expect(result.exitCode, 1);
      expect(result.stderr.toString(), contains('DATABASE_NOT_FOUND'));
      expect(
        result.stderr.toString(),
        isNot(contains('SYNTHETIC_PRIVATE_PATH')),
      );
      expect(result.stdout.toString(), isNot(contains('READY')));
      expect(root.listSync(), isEmpty);
    },
  );
}
