import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart';
import 'package:admin_server/services/firebase/firebase_admin_auth.dart';
import 'package:admin_server/services/firebase/firestore_readonly_reader.dart';
import 'package:admin_server/services/notifications/notification_store.dart'
    show encodeFirestoreFields;

/// Only generated synthetic RSA test material; never service account credentials.
class FirebaseAdminFixture {
  static const project = 'demo-hucares-sos';
  static const uid = 'synthetic-admin';
  static final now = DateTime.utc(2026, 11, 22, 12);
  static final pair = _generate();
  static AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey> _generate() {
    final random = FortunaRandom()
      ..seed(
        KeyParameter(
          Uint8List.fromList(
            List.generate(32, (_) => Random.secure().nextInt(256)),
          ),
        ),
      );
    final generator = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          random,
        ),
      );
    final result = generator.generateKeyPair();
    return AsymmetricKeyPair(
      result.publicKey as RSAPublicKey,
      result.privateKey as RSAPrivateKey,
    );
  }

  bool disabled = false,
      roleEnabled = true,
      missingRole = false,
      outage = false;
  String accountUid = uid;
  String role = 'admin';
  int validSince = 0, requests = 0;
  Set<String> grants = {...FirebaseAdminAuth.permissions};
  Map<String, Object?> claims([Map<String, Object?> extra = const {}]) => {
    'sub': accountUid,
    'user_id': accountUid,
    'aud': project,
    'iss': 'https://securetoken.google.com/$project',
    'iat': now.millisecondsSinceEpoch ~/ 1000 - 20,
    'auth_time': now.millisecondsSinceEpoch ~/ 1000 - 20,
    'exp': now.millisecondsSinceEpoch ~/ 1000 + 3600,
    ...extra,
  };
  String token({Map<String, Object?>? content, bool unsigned = false}) {
    String encode(Object data) =>
        base64Url.encode(utf8.encode(jsonEncode(data))).replaceAll('=', '');
    final header = encode({
      'alg': unsigned ? 'none' : 'RS256',
      if (!unsigned) 'kid': 'synthetic-key',
    });
    final payload = encode(content ?? claims());
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
      ..init(true, PrivateKeyParameter<RSAPrivateKey>(pair.privateKey));
    final signature = unsigned
        ? ''
        : base64Url
              .encode(
                signer
                    .generateSignature(
                      Uint8List.fromList(utf8.encode('$header.$payload')),
                    )
                    .bytes,
              )
              .replaceAll('=', '');
    return '$header.$payload.$signature';
  }

  String get bearer => 'Bearer ${token()}';
  String integer(BigInt value) {
    var hex = value.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    return base64Url
        .encode([
          for (var i = 0; i < hex.length; i += 2)
            int.parse(hex.substring(i, i + 2), radix: 16),
        ])
        .replaceAll('=', '');
  }

  http.Client authClient() => MockClient((request) async {
    requests++;
    if (outage) throw http.ClientException('SYNTHETIC_PRIVATE_ERROR');
    Object body;
    if (request.method == 'GET' && request.url.host == 'www.googleapis.com') {
      body = {
        'keys': [
          {
            'kid': 'synthetic-key',
            'kty': 'RSA',
            'alg': 'RS256',
            'n': integer(pair.publicKey.modulus!),
            'e': integer(pair.publicKey.exponent!),
          },
        ],
      };
    } else if (request.url.path.endsWith(':signInWithPassword')) {
      body = {'idToken': token(), 'refreshToken': 'synthetic-never-returned'};
    } else {
      if (!request.url.path.endsWith(':lookup')) {
        throw StateError('Unexpected auth method');
      }
      body = {
        'users': [
          {
            'localId': accountUid,
            'disabled': disabled,
            'validSince': '$validSince',
          },
        ],
      };
    }
    return http.Response(
      jsonEncode(body),
      200,
      headers: {
        'content-type': 'application/json',
        'cache-control': 'max-age=300',
      },
    );
  });
  http.Client roleClient() => MockClient((request) async {
    requests++;
    if (request.method != 'GET' || !request.url.path.contains('/admin_roles/')) {
      throw StateError('Unexpected role request');
    }
    if (missingRole) return http.Response('{}', 404);
    return http.Response(
      jsonEncode({
        'name':
            'projects/$project/databases/(default)/documents/admin_roles/$accountUid',
        'fields': encodeFirestoreFields({
          'schemaVersion': 1,
          'role': role,
          'enabled': roleEnabled,
          'permissions': grants.toList(),
        }),
      }),
      200,
    );
  });
  FirebaseAdminAuth auth({
    bool emulator = false,
    bool singleCenterAdmins = false,
    FirestoreReadonlyReader? roles,
  }) => FirebaseAdminAuth(
    singleCenterAdmins: singleCenterAdmins,
    project: project,
    database: '(default)',
    apiKey: 'synthetic-api-key',
    client: authClient(),
    roles: roles ?? FirestoreReadonlyReader(roleClient()),
    clock: () => now,
    emulator: emulator ? Uri.parse('http://127.0.0.1:9098') : null,
  );
}
