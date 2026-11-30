// Browser file selection only. Never uploads or persists key contents.
// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:html' as html;

Future<String?> pickNoticeKey() async {
  final input = html.FileUploadInputElement()
    ..accept = '.key,.txt'
    ..style.display = 'none';
  html.document.body?.append(input);
  try {
    final selected =
        Future.any([input.onChange.first, input.on['cancel'].first]).timeout(
            const Duration(minutes: 2),
            onTimeout: () => html.Event('cancel'));
    input.click();
    await selected;
    final file = input.files?.firstOrNull;
    if (file == null) return null;
    if (file.size > 128)
      throw const FormatException('NOTICE_KEY_FILE_TOO_LARGE');
    final reader = html.FileReader()..readAsText(file);
    await reader.onLoadEnd.first;
    return reader.result is String ? reader.result as String : null;
  } finally {
    input.value = '';
    input.remove();
  }
}
