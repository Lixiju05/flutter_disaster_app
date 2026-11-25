import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:admin_server/services/sos/sos_read_dto.dart';

void main() {
  test('UI Mock JSON matches the actual whitelist serializer contract', () {
    final fixture =
        jsonDecode(
              File('docs/examples/sos_events_mock.json').readAsStringSync(),
            )
            as Map;
    expect(fixture['mockOnly'], true);
    final responses = fixture['responses'] as Map;
    expect(responses.length, 5);
    final event = Map<String, Object?>.from(
      responses['getSosEventById']['data']['event'] as Map,
    );
    expect(sosEventJson(event['sosEventId'] as String, event), event);
    expect(responses['getSosEvents']['data']['events'], [event]);
    final action = Map<String, Object?>.from(
      responses['getSosEventActions']['data']['actions'][0] as Map,
    );
    expect(
      sosActionJson(
        event['sosEventId'] as String,
        action['operationId'] as String,
        action,
      ),
      action,
    );
    for (final e in responses.entries) {
      expect(e.value['success'], true);
      expect(e.value['source'], 'firestore');
      expect(fixture['requests'][e.key]['type'], e.key);
    }
  });
}
