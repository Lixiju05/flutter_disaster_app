import 'dart:convert';
import 'package:http/http.dart' as http;
import '../services/notifications/notification_store.dart'
    show decodeFirestoreFields;

/// Read-only capability provider. Notice commits never receive a service-account client.
class ProductionNoticePolicy {
  static const project = 'bitchat-android-disaster-app';
  static const gate =
      'projects/$project/databases/(default)/documents/admin_deployment_policies/production-notice';
  final String approvalId;
  final DateTime until;
  final DateTime Function() clock;
  ProductionNoticePolicy._(this.approvalId, this.until, this.clock);
  factory ProductionNoticePolicy.load(
    Map<String, String> env, {
    DateTime Function()? clock,
  }) {
    final now = clock ?? DateTime.now;
    final until = DateTime.tryParse(env['DEPLOYMENT_NOTICE_UNTIL'] ?? '');
    final id = env['DEPLOYMENT_NOTICE_APPROVAL'] ?? '';
    if (env['DEPLOYMENT_PRODUCTION_NOTICE_ENABLED'] != 'true' ||
        !{
          'production-readonly',
          'production-readwrite',
        }.contains(env['DEPLOYMENT_MODE']) ||
        env['FIREBASE_PROJECT_ID'] != project ||
        env['FIREBASE_DATABASE_ID'] != '(default)' ||
        env['DEPLOYMENT_CONTAINER'] != 'true' ||
        env['DEPLOYMENT_CREDENTIAL_MODE'] != 'metadata' ||
        env['FIREBASE_ADMIN_ROLE_COLLECTION'] != 'admins' ||
        !RegExp(r'^prod-notice-[a-z0-9-]{8,64}$').hasMatch(id) ||
        until == null ||
        !until.isUtc ||
        until.difference(now()) > const Duration(days: 7)) {
      throw const FormatException('PRODUCTION_NOTICE_CONFIGURATION_REJECTED');
    }
    return ProductionNoticePolicy._(id, until, now);
  }
  Future<Map<String, Object?>> capability(
    http.Client reader,
    String adminUid,
  ) async {
    var enabled = false;
    if (clock().isBefore(until)) {
      try {
        final r = await reader
            .get(Uri.https('firestore.googleapis.com', '/v1/$gate'))
            .timeout(const Duration(seconds: 10));
        if (r.statusCode == 200) {
          final d = jsonDecode(r.body) as Map;
          final f = decodeFirestoreFields(d['fields'] as Map);
          enabled =
              d['name'] == gate &&
              f['enabled'] == true &&
              f['schemaVersion'] == 1 &&
              f['approvalId'] == approvalId &&
              DateTime.tryParse('${f['expiresAt']}') == until;
        }
      } catch (_) {
        /* unavailable gate is disabled, never permissive */
      }
    }
    return {
      'authority': 'production-notice-v1',
      'projectId': project,
      'databaseId': '(default)',
      'adminUid': adminUid,
      'enabled': enabled,
      'approvalId': approvalId,
      'expiresAt': until.toIso8601String(),
      'transport': 'firebase-user-rules',
      'keyId': 1,
      'maxMessages': 2,
      'maxDevicesPerMessage': 5,
    };
  }
}
