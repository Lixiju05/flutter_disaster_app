import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:admin_server/deployment/deployment_auth_gateway.dart';
import 'support/firebase_admin_fixture.dart';

void main() {
  test(
    'hosted sign-in and refresh retain actual Auth signature/account/role checks',
    () async {
      final f = FirebaseAdminFixture();
      final auth = f.auth();
      final token = f.token();
      var calls = 0;
      final proxy = MockClient((r) async {
        calls++;
        expect(r.url.scheme, 'https');
        expect(r.followRedirects, false);
        return http.Response(
          jsonEncode(
            r.url.host == 'securetoken.googleapis.com'
                ? {
                    'id_token': token,
                    'refresh_token': 'synthetic-refresh',
                    'user_id': FirebaseAdminFixture.uid,
                    'expires_in': '3600',
                  }
                : {
                    'idToken': token,
                    'refreshToken': 'synthetic-refresh',
                    'localId': FirebaseAdminFixture.uid,
                    'expiresIn': '3600',
                  },
          ),
          200,
        );
      });
      final gateway = DeploymentAuthGateway(auth, proxy);
      try {
        expect(
          (await gateway.execute({
            'type': 'cloudAuth',
            'operation': 'signInWithPassword',
            'data': {
              'email': 'synthetic@example.invalid',
              'password': 'synthetic-only',
              'returnSecureToken': true,
            },
          }))['localId'],
          FirebaseAdminFixture.uid,
        );
        expect(
          (await gateway.execute({
            'type': 'cloudAuth',
            'operation': 'refresh',
            'data': {
              'grant_type': 'refresh_token',
              'refresh_token': 'synthetic-refresh',
            },
          }))['user_id'],
          FirebaseAdminFixture.uid,
        );
        f.missingRole = true;
        await expectLater(
          gateway.execute({
            'type': 'cloudAuth',
            'operation': 'refresh',
            'data': {
              'grant_type': 'refresh_token',
              'refresh_token': 'synthetic-refresh',
            },
          }),
          throwsA(anything),
        );
        expect(calls, 3);
      } finally {
        auth.close();
        proxy.close();
      }
    },
  );
  test(
    'malformed proxy data has zero network, temporary Auth outage stays error',
    () async {
      final f = FirebaseAdminFixture();
      final a = f.auth();
      var calls = 0;
      final c = MockClient((_) async {
        calls++;
        return http.Response('{}', 503);
      });
      final g = DeploymentAuthGateway(a, c);
      try {
        await expectLater(
          g.execute({
            'type': 'cloudAuth',
            'operation': 'refresh',
            'data': {'grant_type': 'password'},
          }),
          throwsA(anything),
        );
        expect(calls, 0);
        await expectLater(
          g.execute({
            'type': 'cloudAuth',
            'operation': 'signInWithPassword',
            'data': {
              'email': 'synthetic@example.invalid',
              'password': 'synthetic',
              'returnSecureToken': true,
            },
          }),
          throwsA(anything),
        );
        expect(calls, 1);
      } finally {
        a.close();
        c.close();
      }
    },
  );
}
