import 'dart:convert';
import 'package:http/http.dart' as http;
import '../services/firebase/firebase_admin_auth.dart';

/// Password/refresh proxy only; every returned ID Token is verified by existing Auth.
class DeploymentAuthGateway {
  final FirebaseAdminAuth auth;
  final http.Client client;
  DeploymentAuthGateway(this.auth, this.client);
  Future<Map<String, dynamic>> execute(Map<String, dynamic> input) async {
    if (input.keys.any((k) => !{'type', 'operation', 'data'}.contains(k)) ||
        input['data'] is! Map) {
      throw const FirebaseAdminException(400, 'DEPLOYMENT_AUTH_ARGUMENT');
    }
    final data = Map<String, dynamic>.from(input['data'] as Map);
    final refresh = input['operation'] == 'refresh';
    if ((refresh &&
            (data.keys.toSet().difference({
                  'grant_type',
                  'refresh_token',
                }).isNotEmpty ||
                data['grant_type'] != 'refresh_token' ||
                data['refresh_token'] is! String)) ||
        (!refresh &&
            (input['operation'] != 'signInWithPassword' ||
                data.keys.toSet().difference({
                  'email',
                  'password',
                  'returnSecureToken',
                }).isNotEmpty ||
                data['email'] is! String ||
                data['password'] is! String ||
                data['returnSecureToken'] != true))) {
      throw const FirebaseAdminException(400, 'DEPLOYMENT_AUTH_ARGUMENT');
    }
    final cloudUri = Uri.https(
      refresh ? 'securetoken.googleapis.com' : 'identitytoolkit.googleapis.com',
      refresh ? '/v1/token' : '/v1/accounts:signInWithPassword',
      {'key': auth.apiKey},
    );
    final uri = auth.emulator == null
        ? cloudUri
        : auth.emulator!.replace(
            path:
                '/${refresh ? 'securetoken' : 'identitytoolkit'}.googleapis.com/v1/${refresh ? 'token' : 'accounts:signInWithPassword'}',
            queryParameters: {'key': auth.apiKey},
          );
    final request = http.Request('POST', uri)..followRedirects = false;
    if (refresh) {
      request.bodyFields = data.cast<String, String>();
    } else {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(data);
    }
    final r = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode == 429 || r.statusCode >= 500) {
      throw const FirebaseAdminException(
        503,
        'DEPLOYMENT_AUTH_TEMPORARILY_UNAVAILABLE',
      );
    }
    if (r.statusCode != 200) {
      throw const FirebaseAdminException(401, 'DEPLOYMENT_AUTH_REJECTED');
    }
    final response = jsonDecode(r.body) as Map<String, dynamic>;
    final token = response[refresh ? 'id_token' : 'idToken'];
    if (token is! String) {
      throw const FirebaseAdminException(
        503,
        'DEPLOYMENT_AUTH_RESPONSE_INVALID',
      );
    }
    final principal = await auth.authenticate('Bearer $token');
    if (response[refresh ? 'user_id' : 'localId'] != principal.uid) {
      throw const FirebaseAdminException(
        401,
        'DEPLOYMENT_AUTH_IDENTITY_MISMATCH',
      );
    }
    final refreshToken = response[refresh ? 'refresh_token' : 'refreshToken'];
    if (refreshToken is! String) {
      throw const FirebaseAdminException(
        503,
        'DEPLOYMENT_AUTH_RESPONSE_INVALID',
      );
    }
    return refresh
        ? {
            'id_token': token,
            'refresh_token': refreshToken,
            'user_id': principal.uid,
            'expires_in': response['expires_in'],
          }
        : {
            'idToken': token,
            'refreshToken': refreshToken,
            'localId': principal.uid,
            'expiresIn': response['expiresIn'],
          };
  }
}
