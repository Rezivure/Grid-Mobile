import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:grid_frontend/services/push_notification_service.dart';

void main() {
  test('turns off pushes for encrypted events with an override rule', () async {
    final requests = <http.Request>[];
    final client = MatrixApi(
      homeserver: Uri.parse('https://matrix.example.org'),
      accessToken: 'token',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );

    await PushNotificationService.silenceEncryptedEventPushes(client);

    expect(requests, hasLength(1));
    final request = requests.single;
    expect(request.method, 'PUT');
    expect(
      request.url.path,
      '/_matrix/client/v3/pushrules/global/override/'
      '${PushNotificationService.silentEncryptedRuleId}',
    );
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['actions'], isEmpty);
    expect(body['conditions'], [
      {'kind': 'event_match', 'key': 'type', 'pattern': 'm.room.encrypted'},
    ]);
  });

  test('a failed request does not throw', () async {
    final client = MatrixApi(
      homeserver: Uri.parse('https://matrix.example.org'),
      accessToken: 'token',
      httpClient: MockClient((_) async => http.Response(
            '{"errcode":"M_UNKNOWN","error":"nope"}',
            500,
          )),
    );

    await PushNotificationService.silenceEncryptedEventPushes(client);
  });
}
