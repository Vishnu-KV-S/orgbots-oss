import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orgbots/src/api.dart';

/// A Google or GitHub sign-in for a member with two-step sign-in on: the handoff gives
/// the app a challenge instead of a session, and only the code turns it into one.
void main() {
  test('a handoff waits for the code, then the code is the session', () async {
    final sent = <Map<String, dynamic>>[];
    final api = Api(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        sent.add({'path': request.url.path, ...body});
        if (request.url.path.endsWith('/auth/handoff')) {
          return http.Response(
            jsonEncode({'member': null, 'session': null, 'second_step': 'challenge-1'}),
            200,
          );
        }
        if (body['code'] == '123456') {
          return http.Response(jsonEncode({'member': {}, 'session': 'session-1'}), 200);
        }
        return http.Response(jsonEncode({'detail': "that code isn't right"}), 401);
      }),
    )..server = 'https://bots.example.com';

    final handed = await api.redeemHandoff('code', 'verifier');
    expect(handed.session, isNull);
    expect(handed.challenge, 'challenge-1');
    await expectLater(
      api.finishSecondStep('challenge-1', '000000'),
      throwsA(isA<ApiError>().having((e) => e.message, 'message', "that code isn't right")),
    );
    expect(await api.finishSecondStep('challenge-1', '123456'), 'session-1');
    expect(sent.last, {
      'path': '/rt/v1/auth/second-step',
      'challenge': 'challenge-1',
      'code': '123456',
    });
  });
}
