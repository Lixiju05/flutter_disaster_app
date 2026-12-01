import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'sos_event.dart';

/// Opaque, authenticated process-local cursors. Never persist/log them.
class SosPageToken {
  final List<int> _key = List.generate(32, (_) => Random.secure().nextInt(256));
  String encode(Map<String, Object?> data) {
    final payload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          ...data,
          'expires': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 15))
              .millisecondsSinceEpoch,
        }),
      ),
    );
    return '$payload.${Hmac(sha256, _key).convert(utf8.encode(payload))}';
  }

  Map<String, dynamic> decode(String token, Map<String, Object?> binding) {
    try {
      if (token.length > 8192) throw const FormatException();
      final parts = token.split('.');
      if (parts.length != 2) throw const FormatException();
      final expected = Hmac(
        sha256,
        _key,
      ).convert(utf8.encode(parts[0])).toString();
      if (parts[1].length != expected.length) throw const FormatException();
      var difference = 0;
      for (var i = 0; i < expected.length; i++) {
        difference |= expected.codeUnitAt(i) ^ parts[1].codeUnitAt(i);
      }
      if (difference != 0) throw const FormatException();
      final data =
          jsonDecode(utf8.decode(base64Url.decode(parts[0])))
              as Map<String, dynamic>;
      for (final e in binding.entries) {
        if (data[e.key] != e.value) throw const FormatException();
      }
      if (data['expires'] is! int ||
          data['expires'] as int <
              DateTime.now().toUtc().millisecondsSinceEpoch) {
        throw const SosException(400, 'SOS_PAGE_TOKEN_EXPIRED');
      }
      if (!validSosId(data['lastId']) ||
          data['lastTime'] is! Map ||
          data['readTime'] is! String ||
          DateTime.tryParse(data['readTime'] as String) == null) {
        throw const FormatException();
      }
      return data;
    } on SosException {
      rethrow;
    } catch (_) {
      throw const SosException(400, 'SOS_INVALID_PAGE_TOKEN');
    }
  }
}
