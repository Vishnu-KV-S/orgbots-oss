import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orgbots/src/api.dart';

void main() {
  test('a reply being written arrives as it grows, then says it has landed', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/rt/v1/bots/b1/draft');
        expect(request.headers['accept'], 'text/event-stream');
        return http.Response(
          ': open\n\n'
          'data: {"run_id":"r","step":3,"kind":"reply","text":"The cheap"}\n\n'
          ': keep-alive\n\n'
          'data: {"run_id":"r","step":3,"kind":"reply","text":"The cheapest is £23"}\n\n'
          'data: not json\n\n'
          'data: {"text":""}\n\n',
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }),
    )..server = 'http://server';
    final events = await api.draftStream('b1').toList();
    expect(events.map((e) => e['text']), ['The cheap', 'The cheapest is £23', '']);
  });

  test('a server that cannot stream says nothing', () async {
    final api = Api(client: MockClient((_) async => http.Response('{}', 404)))
      ..server = 'http://server';
    expect(await api.draftStream('b1').toList(), isEmpty);
  });
}
