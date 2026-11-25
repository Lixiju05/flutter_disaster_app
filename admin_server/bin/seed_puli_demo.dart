import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:admin_server/services/firebase/firebase_admin_bootstrap.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/supply_firestore/supply_bootstrap.dart';
import 'package:admin_server/services/notifications/notification_bootstrap.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show
        NotificationException,
        encodeFirestoreFields,
        decodeFirestoreFields,
        FirestoreNotificationStore;
import 'package:admin_server/services/sos/sos_bootstrap.dart';
import 'package:admin_server/services/sos/sos_event_service.dart';
import 'package:admin_server/services/admin_session_store.dart';

const demoProject = 'demo-hucares-sos', demoDatabase = 'puli-demo';
const db = 'projects/$demoProject/databases/$demoDatabase';
const names = [
  '林俊安',
  '陳雅雯',
  '黃柏翰',
  '張惠玲',
  '李承恩',
  '王怡婷',
  '劉志明',
  '吳佳蓉',
  '蔡宗翰',
  '楊淑芬',
  '許家豪',
  '鄭美玲',
  '洪子晴',
  '曾文傑',
  '徐佩珊',
  '邱奕辰',
  '賴玉蘭',
  '蘇冠廷',
];
const clinical = [
  '重傷',
  '輕傷',
  '未宣告',
  '重傷',
  '輕傷',
  '輕傷',
  '輕傷',
  '安全',
  '重傷',
  '安全',
  '輕傷',
  '安全',
  '安全',
  '安全',
  '輕傷',
  '安全',
  '安全',
  '安全',
];
const areas = [
  '南投縣埔里鎮南門里',
  '南投縣埔里鎮西門里',
  '南投縣埔里鎮北門里',
  '南投縣埔里鎮清新里',
  '南投縣埔里鎮東門里',
  '南投縣埔里鎮愛蘭里',
];
const reasons = [
  '震後落物造成腿部受傷，需協助就醫',
  '巷道受阻，家中長者需要協助',
  '與家人失聯，目前位置待補送',
  '樓梯受損，已在安全處等候協助',
  '水管破裂，需協助行動不便家人離開',
  '身體無受傷，但受困路段無法自行通行',
  '已由中心協助，等待家人接應',
  '已與家人會合，撤回本次求救',
  '受落物波及，需急救協助',
];
final goods = [
  {
    'key': 'water',
    'name': '瓶裝飲用水 600ml',
    'unit': '瓶',
    'category': '食品飲水',
    'stockQty': 80,
  },
  {
    'key': 'rice',
    'name': '白米 3公斤裝',
    'unit': '包',
    'category': '食品飲水',
    'stockQty': 24,
  },
  {
    'key': 'noodles',
    'name': '即食泡麵',
    'unit': '包',
    'category': '食品飲水',
    'stockQty': 50,
  },
  {
    'key': 'biscuit',
    'name': '營養餅乾',
    'unit': '包',
    'category': '食品飲水',
    'stockQty': 30,
  },
  {
    'key': 'blanket',
    'name': '保暖毛毯',
    'unit': '條',
    'category': '生活用品',
    'stockQty': 18,
  },
  {
    'key': 'mat',
    'name': '防潮睡墊',
    'unit': '張',
    'category': '生活用品',
    'stockQty': 12,
  },
  {
    'key': 'mask',
    'name': '醫療口罩 50入',
    'unit': '盒',
    'category': '醫療衛生',
    'stockQty': 10,
  },
  {
    'key': 'firstaid',
    'name': '簡易急救包',
    'unit': '組',
    'category': '醫療衛生',
    'stockQty': 8,
  },
  {
    'key': 'raincoat',
    'name': '成人輕便雨衣',
    'unit': '件',
    'category': '衣物',
    'stockQty': 15,
  },
  {
    'key': 'diaper',
    'name': '嬰兒紙尿褲 M號',
    'unit': '包',
    'category': '生活用品',
    'stockQty': 1,
  },
];

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  if (env['FIREBASE_PROJECT_ID'] != demoProject ||
      env['FIREBASE_DATABASE_ID'] != demoDatabase ||
      env['LOCAL_DEMO_DATASET'] != 'puli' ||
      env['FIREBASE_ADMIN_ENV'] != 'emulator' ||
      env['FIREBASE_READ_ONLY'] != 'true' ||
      env['NOTIFICATIONS_ENABLED'] != 'false' ||
      env['FIRESTORE_WRITER_ENABLED'] != 'false' ||
      env['FIREBASE_AUTH_EMULATOR_HOST'] != '127.0.0.1:9098' ||
      env['FIRESTORE_EMULATOR_HOST'] != '127.0.0.1:9099') {
    stderr.writeln('PULI_LOCAL_SCOPE_REQUIRED');
    exitCode = 64;
    return;
  }
  final client = http.Client();
  FirebaseAdminAuth? auth;
  try {
    final email = env['PULI_DEMO_ADMIN_EMAIL'],
        password = env['PULI_DEMO_ADMIN_PASSWORD'];
    if (email != 'puli.admin@example.invalid' ||
        password == null ||
        password.length < 6) {
      throw StateError('LOCAL_CREDENTIAL_REQUIRED');
    }
    Future<Map<String, dynamic>> request(
      String method,
      String path, {
      Map<String, Object?>? body,
      int expected = 200,
      bool missing = false,
    }) async {
      final uri = Uri.parse(path);
      if (uri.scheme != 'http' ||
          uri.host != '127.0.0.1' ||
          ![9098, 9099].contains(uri.port)) {
        throw StateError('LOCAL_ENDPOINT_REQUIRED');
      }
      final r = http.Request(method, uri)..followRedirects = false;
      r.headers['content-type'] = 'application/json';
      if (body != null) r.body = jsonEncode(body);
      final result = await client
          .send(r)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 15));
      if (missing && result.statusCode == 404) return {};
      if (result.statusCode != expected) {
        throw StateError('LOCAL_REQUEST_FAILED_${result.statusCode}');
      }
      return jsonDecode(utf8.decode(result.bodyBytes)) as Map<String, dynamic>;
    }

    Future<Map<String, dynamic>> signIn(String email, String secret) async {
      const prefix =
          'http://127.0.0.1:9098/identitytoolkit.googleapis.com/v1/accounts:';
      final body = {
        'email': email,
        'password': secret,
        'returnSecureToken': true,
      };
      try {
        return await request(
          'POST',
          '${prefix}signUp?key=synthetic-local-only',
          body: body,
        );
      } catch (_) {
        return await request(
          'POST',
          '${prefix}signInWithPassword?key=synthetic-local-only',
          body: body,
        );
      }
    }

    final admin = await signIn(email!, password);
    final adminUid = admin['localId'] as String;
    final claims =
        jsonDecode(
              utf8.decode(
                base64Url.decode(
                  base64Url.normalize(
                    (admin['idToken'] as String).split('.')[1],
                  ),
                ),
              ),
            )
            as Map;
    if (claims['aud'] != demoProject || claims['sub'] != adminUid) {
      throw StateError('AUTH_PROJECT_MISMATCH');
    }
    final bearer = 'Bearer ${admin['idToken']}';
    const base = 'http://127.0.0.1:9099/v1/$db/documents';
    Future<Map<String, Object?>?> read(String path) async {
      final r = await request('GET', '$base/$path', missing: true);
      return r.isEmpty
          ? null
          : decodeFirestoreFields(r['fields'] as Map? ?? {});
    }

    Future<void> create(String path, Map<String, Object?> data) async {
      if (!RegExp(
        r'^(users|health_reports|sos_events|admin_roles|demo_seed_manifests|supply_pledges|supply_requests)/[A-Za-z0-9_-]+$',
      ).hasMatch(path)) {
        throw StateError('SEED_PATH_REJECTED');
      }
      if (await read(path) != null) {
        return; // create-only; never reset professor actions on rerun.
      }
      await request(
        'POST',
        '$base:commit',
        body: {
          'writes': [
            {
              'update': {
                'name': '$db/documents/$path',
                'fields': encodeFirestoreFields(data),
              },
              'currentDocument': {'exists': false},
            },
          ],
        },
      );
    }

    Future<int> upgradeReportContract() async {
      final raw = await request('GET', '$base/users?pageSize=100');
      final profiles = <int, String>{};
      for (final d in (raw['documents'] as List? ?? []).whereType<Map>()) {
        final f = decodeFirestoreFields(d['fields'] as Map? ?? {});
        final match = RegExp(
          r'^resident([0-9]{2})@puli[.]example[.]invalid$',
        ).firstMatch('${f['email']}');
        if (match != null)
          profiles[int.parse(match[1]!)] = (d['name'] as String)
              .split('/')
              .last;
      }
      if (profiles.length != 18)
        throw StateError('PULI_CONTRACT_OWNERSHIP_REQUIRED');
      var changed = 0;
      for (final entry in profiles.entries) {
        final i = entry.key - 1, uid = entry.value;
        final raw = await request(
          'GET',
          '$base/health_reports/$uid',
          missing: true,
        );
        if (raw.isEmpty) continue;
        final f = decodeFirestoreFields(raw['fields'] as Map? ?? {});
        if (f['reporterId'] != uid)
          throw StateError('PULI_HEALTH_UID_MISMATCH');
        final patch = <String, Object?>{};
        // Only known synthetic seed defects; never rewrite normal user updates.
        if (f['status'] == '未宣告' && f['sos'] != true) patch['status'] = '安全';
        if (f['status'] == '安全' && f['sos'] == true) patch['status'] = '輕傷';
        if (!f.containsKey('taskStatus')) {
          patch['taskStatus'] = i == 1 || i == 3
              ? 'accepted'
              : i == 10
              ? 'done'
              : 'waiting';
          patch['helperId'] = i == 1
              ? profiles[18]
              : i == 3
              ? profiles[16]
              : i == 10
              ? profiles[15]
              : null;
        }
        if (patch.isEmpty) continue;
        await request(
          'POST',
          '$base:commit',
          body: {
            'writes': [
              {
                'update': {
                  'name': '$db/documents/health_reports/$uid',
                  'fields': encodeFirestoreFields(patch),
                },
                'updateMask': {'fieldPaths': patch.keys.toList()},
                'currentDocument': {'updateTime': raw['updateTime']},
              },
            ],
          },
        );
        changed++;
      }
      // Two create-only review records. They never add available stock.
      final itemPage = await request('GET', '$base/supply_items?pageSize=100');
      final itemDocs = (itemPage['documents'] as List? ?? [])
          .whereType<Map>()
          .where((d) {
            final f = decodeFirestoreFields(d['fields'] as Map? ?? {});
            return f['name'] == '瓶裝飲用水 600ml' && f['unit'] == '瓶';
          })
          .toList();
      if (itemDocs.length == 1) {
        final itemName = itemDocs.single['name'] as String;
        final itemId = itemName.split('/').last;
        for (final pledge in [false, true]) {
          final path = pledge
              ? 'supply_pledges/puli-step93-pledge'
              : 'supply_requests/puli-step93-request';
          if (await read(path) != null) continue;
          final index = pledge ? 17 : 18, qty = pledge ? 3 : 2;
          final uid = profiles[index]!;
          await request(
            'POST',
            '$base:commit',
            body: {
              'writes': [
                {
                  'update': {
                    'name': '$db/documents/$path',
                    'fields': encodeFirestoreFields({
                      'userId': uid,
                      'userName': names[index - 1],
                      'itemId': itemId,
                      'itemName': '瓶裝飲用水 600ml',
                      'unit': '瓶',
                      if (pledge) 'qty': qty else 'quantity': qty,
                      'status': pledge ? 'delivered' : 'pending',
                      if (pledge)
                        'pledgedAt': DateTime.now().toUtc()
                      else
                        'createdAt': DateTime.now().toUtc(),
                    }),
                  },
                  'currentDocument': {'exists': false},
                },
                {
                  'transform': {
                    'document': itemName,
                    'fieldTransforms': [
                      {
                        'fieldPath': pledge
                            ? 'totalPledgedQty'
                            : 'totalRequestedQty',
                        'increment': {'integerValue': '$qty'},
                      },
                    ],
                  },
                  'currentDocument': {'exists': true},
                },
              ],
            },
          );
        }
      }
      return changed;
    }

    Future<int> upgradeContacts() async {
      final raw = await request('GET', '$base/users?pageSize=100');
      final docs = (raw['documents'] as List? ?? []).whereType<Map>().where((
        d,
      ) {
        final f = decodeFirestoreFields(d['fields'] as Map? ?? {});
        return f['email'] is String &&
            RegExp(
              r'^resident[0-9]{2}@puli[.]example[.]invalid$',
            ).hasMatch(f['email'] as String);
      }).toList();
      if (docs.length != 18)
        throw StateError('PULI_CONTACT_OWNERSHIP_REQUIRED');
      var updated = 0;
      for (final raw in docs) {
        final path = raw['name'] as String;
        if (!path.startsWith('$db/documents/users/'))
          throw StateError('PULI_CONTACT_SCOPE');
        final uid = path.split('/').last,
            old = decodeFirestoreFields(raw['fields'] as Map);
        final index = int.parse((old['email'] as String).substring(8, 10)) - 1;
        final values = <String, Object?>{
          'phone': '09XX-00-${(index + 1).toString().padLeft(2, '0')}（示意）',
          'emergencyContactName': names[(index + 1) % names.length],
          'emergencyContactPhone':
              '09XX-88-${(index + 1).toString().padLeft(2, '0')}（示意）',
          'emergencyContactRelation': '家屬（合成）',
          'bloodType': ['A型', 'B型', 'O型', 'AB型'][index % 4],
          'medicalInfo': index % 5 == 0 ? '合成示例：藥物過敏史，救援前需再確認' : '合成示例：無已知特殊病史',
        };
        final sensitive = await request(
          'GET',
          '$base/health_report_sensitive/$uid',
          missing: true,
        );
        final sensitiveOld = decodeFirestoreFields(
          sensitive['fields'] as Map? ?? {},
        );
        final profilePatch = {
          for (final e in values.entries)
            if (old[e.key] == null || old[e.key] == '') e.key: e.value,
        };
        final sensitivePatch = {
          for (final e in {'reporterId': uid, ...values}.entries)
            if (sensitiveOld[e.key] == null || sensitiveOld[e.key] == '')
              e.key: e.value,
        };
        if (profilePatch.isEmpty && sensitivePatch.isEmpty) continue;
        await request(
          'POST',
          '$base:commit',
          body: {
            'writes': [
              if (profilePatch.isNotEmpty)
                {
                  'update': {
                    'name': path,
                    'fields': encodeFirestoreFields(profilePatch),
                  },
                  'updateMask': {'fieldPaths': profilePatch.keys.toList()},
                  'currentDocument': {'updateTime': raw['updateTime']},
                },
              if (sensitivePatch.isNotEmpty)
                {
                  'update': {
                    'name': '$db/documents/health_report_sensitive/$uid',
                    'fields': encodeFirestoreFields(sensitivePatch),
                  },
                  'updateMask': {'fieldPaths': sensitivePatch.keys.toList()},
                  'currentDocument': sensitive.isEmpty
                      ? {'exists': false}
                      : {'updateTime': sensitive['updateTime']},
                },
            ],
          },
        );
        updated++;
      }
      return updated;
    }

    final manifest = await read('demo_seed_manifests/puli-v1');
    if (manifest != null &&
        (manifest['schemaVersion'] != 1 || manifest['ownerUid'] != adminUid)) {
      throw StateError('DEMO_OWNERSHIP_MISMATCH');
    }
    final baseTime =
        manifest?['baseTime'] as DateTime? ??
        DateTime.now().toUtc().subtract(const Duration(hours: 3));
    await create('demo_seed_manifests/puli-v1', {
      'schemaVersion': 1,
      'ownerUid': adminUid,
      'baseTime': baseTime,
      'complete': false,
      'synthetic': true,
    });
    await create('admin_roles/$adminUid', {
      'schemaVersion': 1,
      'role': 'admin',
      'enabled': true,
      'permissions': FirebaseAdminAuth.permissions.toList(),
    });
    auth = await createFirebaseAdminAuth(env);
    if (auth == null) throw StateError('LOCAL_AUTH_DISABLED');
    await auth.authenticate(bearer, permission: 'inventory.write');
    if (manifest?['complete'] == true) {
      final changed = await upgradeContacts();
      final reportsChanged = await upgradeReportContract();
      stdout.writeln(
        'PULI_CONTRACT_UPDATED reports=$reportsChanged (local synthetic only)',
      );
      stdout.writeln(
        'PULI_DEMO_ALREADY_READY profiles=18 retained=true contactProfilesUpdated=$changed',
      );
      return;
    }
    final uids = <String>[];
    for (var i = 0; i < names.length; i++) {
      final index = (i + 1).toString().padLeft(2, '0');
      final secret = Hmac(
        sha256,
        utf8.encode(password),
      ).convert(utf8.encode('puli-v1-resident-$index')).toString();
      final account = await signIn(
        'resident$index@puli.example.invalid',
        secret,
      );
      final uid = account['localId'] as String;
      uids.add(uid);
      final declared = baseTime.add(Duration(minutes: i * 7));
      final noGps = i == 2 || i == 7 || i == 16;
      // Synthetic public-area reference points only, not actual resident addresses.
      final lat = noGps ? null : 23.9625 + (i % 6) * 0.0013,
          lng = noGps ? null : 120.9615 + (i % 5) * 0.0016;
      await create('users/$uid', {
        'id': uid,
        'email': 'resident$index@puli.example.invalid',
        'name': names[i],
        'phone': '09XX-00-$index（示意）',
        'area': areas[i % areas.length],
        'registeredAt': baseTime.subtract(Duration(days: 50 + i)),
      });
      final eventId = const Uuid().v5(
        Namespace.url.value,
        'hucares/puli-v1/sos/$i',
      );
      final active = i < 9 && i != 7;
      await create('health_reports/$uid', {
        'id': eventId,
        'reporterId': uid,
        'name': names[i],
        'status': clinical[i],
        'description': i < 9 ? reasons[i] : '已回報身體狀況，等待社區後續聯繫',
        'sos': active,
        'lat': lat,
        'lng': lng,
        'reportTime': declared,
      });
      if (i < 9) {
        await create('sos_events/$eventId', {
          'schemaVersion': 1,
          'sosEventId': eventId,
          'reporterUid': uid,
          'name': names[i],
          'createdAt': declared,
          'resident': {
            'state': i == 7 ? 'withdrawn' : 'active',
            'healthStatus': clinical[i],
            'description': reasons[i],
            'reportedAt': declared,
            'withdrawnAt': i == 7
                ? declared.add(const Duration(minutes: 10))
                : null,
            'location': {
              'latitude': lat,
              'longitude': lng,
              'capturedAt': noGps ? null : declared,
              'accuracyMeters': noGps ? null : 60,
              'source': 'synthetic_test',
            },
          },
          'handling': {
            'status': 'pending',
            'version': 0,
            'startedAt': null,
            'completedAt': null,
            'updatedAt': null,
          },
        });
      }
    }
    final supply = await createFirestoreSupplyService(env, auth);
    if (supply == null) throw StateError('SUPPLY_DISABLED');
    final sos = await createSosEventService(
      environment: env,
      sessions: AdminSessionStore(),
      adminExists: (_) async => false,
      adminGuard: SosAdminGuard.firebase(auth),
      approvedReaderClientFactory: () => createFirebaseBusinessReader(env),
      approvedWriterClientFactory: () => createFirebaseBusinessReader(env),
      emulator: Uri.parse('http://127.0.0.1:9099'),
    );
    if (sos == null) throw StateError('SOS_DISABLED');
    final notices = await createLocalNotificationService(env);
    if (notices == null) throw StateError('LOCAL_NOTIFICATIONS_DISABLED');
    try {
      final itemIds = <String>[];
      for (final g in goods) {
        final r = await supply.execute(bearer, {
          'type': 'addInventory',
          'name': g['name'],
          'unit': g['unit'],
          'category': g['category'],
          'stockQty': g['stockQty'],
          'clientRequestId': 'puli-v1-stock-${g['key']}',
        });
        itemIds.add(r['itemId'] as String);
      }
      for (var i = 0; i < 12; i++) {
        final requestId = 'puli-request-${i + 1}', g = goods[i % goods.length];
        await supply.execute(bearer, {
          'type': 'addSupplyRequest',
          'requestId': requestId,
          'userId': uids[i],
          'itemId': itemIds[i % goods.length],
          'qty': i % 3 + 1,
          'unit': g['unit'],
          'clientRequestId': 'puli-v1-request-${i + 1}',
        });
        if ([1, 3, 5, 7].contains(i)) {
          await supply.execute(bearer, {
            'type': 'startSupplyRequestProcessing',
            'requestId': requestId,
            'expectedVersion': 0,
            'clientRequestId': 'puli-v1-request-start-$i',
          });
        }
        if ([3, 7].contains(i)) {
          await supply.execute(bearer, {
            'type': 'completeSupplyRequestProcessing',
            'requestId': requestId,
            'expectedVersion': 1,
            'clientRequestId': 'puli-v1-request-complete-$i',
          });
        }
        if (i == 10) {
          await supply.execute(bearer, {
            'type': 'updateSupplyRequestStatus',
            'requestId': requestId,
            'status': 'cancelled',
            'clientRequestId': 'puli-v1-request-cancel-$i',
          });
        }
      }
      for (var i = 0; i < 8; i++) {
        final g = goods[i],
            qty = [10, 12, 8, 5, 6, 4, 3, 2][i],
            pledgeId = 'puli-pledge-${i + 1}';
        if (await read('supply_pledges/$pledgeId') == null) {
          // Mirrors the resident pledge transaction: preserve cumulative promised qty.
          await request(
            'POST',
            '$base:commit',
            body: {
              'writes': [
                {
                  'update': {
                    'name': '$db/documents/supply_pledges/$pledgeId',
                    'fields': encodeFirestoreFields({
                      'userId': uids[i + 8],
                      'userName': names[i + 8],
                      'itemId': itemIds[i],
                      'itemName': g['name'],
                      'unit': g['unit'],
                      'qty': qty,
                      'status': i >= 6
                          ? 'cancelled'
                          : i.isEven
                          ? 'pledged'
                          : 'delivered',
                      'pledgedAt': baseTime.add(Duration(minutes: 30 + i * 9)),
                    }),
                  },
                  'currentDocument': {'exists': false},
                },
                {
                  'transform': {
                    'document': '$db/documents/supply_items/${itemIds[i]}',
                    'fieldTransforms': [
                      {
                        'fieldPath': 'totalPledgedQty',
                        'increment': {'integerValue': '$qty'},
                      },
                    ],
                  },
                  'currentDocument': {'exists': true},
                },
              ],
            },
          );
        }
        if (i < 2) {
          await supply.execute(bearer, {
            'type': 'confirmSupplyPledgeReceipt',
            'pledgeId': pledgeId,
            'receivedQty': i == 0 ? 8 : 12,
            'expectedVersion': 0,
            'clientRequestId': 'puli-v1-receive-$i',
          });
        }
      }
      await supply.execute(bearer, {
        'type': 'updateStock',
        'itemId': itemIds[4],
        'qty': 6,
        'clientRequestId': 'puli-v1-intake-blanket',
      });
      await supply.execute(bearer, {
        'type': 'issueInventory',
        'itemId': itemIds[0],
        'qty': 6,
        'clientRequestId': 'puli-v1-issue-water',
      });
      await supply.execute(bearer, {
        'type': 'issueInventory',
        'itemId': itemIds[9],
        'qty': 1,
        'clientRequestId': 'puli-v1-issue-diaper',
      });
      for (final i in [1, 3, 5, 6]) {
        final id = const Uuid().v5(
          Namespace.url.value,
          'hucares/puli-v1/sos/$i',
        );
        await sos.transition(bearer, {
          'type': 'startSosEventProcessing',
          'sosEventId': id,
          'expectedVersion': 0,
          'clientRequestId': 'puli-v1-sos-start-$i',
        });
        if (i == 3 || i == 6) {
          await sos.transition(bearer, {
            'type': 'completeSosEventProcessing',
            'sosEventId': id,
            'expectedVersion': 1,
            'clientRequestId': 'puli-v1-sos-complete-$i',
          });
        }
      }
      final principal = await auth.authenticate(
        bearer,
        permission: 'notifications.send',
      );
      for (var i = 0; i < 3; i++) {
        await notices.send(
          principal,
          {
            'audience': i == 0 ? 'broadcast' : 'users',
            if (i != 0)
              'recipientUids': i == 1 ? [uids[0]] : [uids[1], uids[4]],
            'title': ['埔里社區服務提醒', '物資需求已受理', '飲用水領取時間提醒'][i],
            'body': [
              '社區管理中心已開放物資登記，請留意後續通知。本訊息為專題模擬，並非真實災害公告。',
              '您的申請已由管理中心受理，後續將由中心聯繫。本訊息為虛構居民展示資料。',
              '飲用水已備妥，請依中心聯繫時段辦理領取。此為本機展示通知，不代表手機已收件。',
            ][i],
            'category': 'general',
            'expiresAt': baseTime
                .add(const Duration(days: 2))
                .toIso8601String(),
            'clientRequestId': 'puli-v1-notice-$i',
          },
          recheck: () async {
            await auth!.authenticate(bearer, permission: 'notifications.send');
          },
        );
      }
      await request(
        'PATCH',
        '$base/demo_seed_manifests/puli-v1?updateMask.fieldPaths=complete',
        body: {
          'fields': {
            'complete': {'booleanValue': true},
          },
        },
      );
      await upgradeContacts();
      await upgradeReportContract();
      stdout.writeln(
        'PULI_DEMO_READY project=$demoProject database=$demoDatabase residents=18 health=18 sos=9 items=10 requests=12 pledges=8 notices=3',
      );
      stdout.writeln(
        'synthetic=true cloudWrites=0 existingTestDatabaseModified=false phoneDeliveryVerified=false',
      );
    } finally {
      supply.close();
      sos.close();
      final store = notices.store;
      if (store is FirestoreNotificationStore) store.client.close();
    }
  } catch (error) {
    final code = error is StateError
        ? error.message
        : error is NotificationException
        ? error.code
        : error.runtimeType.toString();
    stderr.writeln('Local seed error category: $code');
    stderr.writeln(
      'PULI_SEED_NOT_COMPLETED: local data retained; rerun with the same credential. No cloud fallback.',
    );
    exitCode = 1;
  } finally {
    auth?.close();
    client.close();
  }
}
