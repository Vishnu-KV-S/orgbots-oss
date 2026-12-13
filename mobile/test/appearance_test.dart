import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/appearance.dart';

/// Expected values are `randomAppearance(id)` (and `appearanceFor`) from `ui/features/bots/avatar/appearance.ts`:
/// a bot that saved no look must get the same one on the phone as in the browser.
void main() {
  const expected = {
    'b1': {'shape': 'square', 'body': '#c8372d', 'trim': '#c4c9d2', 'screen': '#7dff9a'},
    'anonymous': {'shape': 'pentagon', 'body': '#2f8f58', 'trim': '#2a2c31', 'screen': '#ff8fd0'},
    '3f6c2a1e-9b7d-4c1a-8e2f-0a1b2c3d4e5f': {
      'shape': 'octagon',
      'body': '#1f8189',
      'trim': '#2a2c31',
      'screen': '#e8f2ff',
    },
    'Price Tracker': {'shape': 'square', 'body': '#2f8f58', 'trim': '#c27a52', 'screen': '#ff8fd0'},
    'ünïcödé 🤖': {'shape': 'square', 'body': '#3a3d44', 'trim': '#c27a52', 'screen': '#ffc46b'},
  };

  expected.forEach((id, look) {
    test('derives the web app\'s look for "$id"', () {
      expect(randomAppearance(id), look);
    });
  });

  test('a saved look wins over the derived one, field by field', () {
    final look = appearanceFor('b1', {'screen': '#18c8ff'});
    expect(look['screen'], '#18c8ff');
    expect(look['shape'], 'square');
  });

  test('a look saved before robot heads becomes a head', () {
    final look = appearanceFor('b1', {
      'shape': 'orb',
      'body': '#ecebe7',
      'glow': '#f5a623',
      'eyes': 'pill',
      'top': 'ring',
      'finish': 'matte',
    });
    expect(look, {'shape': 'circle', 'body': '#ecebe7', 'trim': '#c4c9d2', 'screen': '#f5a623'});
  });

  group('moods', () {
    Bot bot({
      bool working = false,
      bool needs = false,
      String? lastRole,
      Duration ago = Duration.zero,
    }) => Bot.fromJson({
      'id': 'x',
      'working': working,
      'needs_attention': needs,
      'updated_at': DateTime.now().subtract(ago).toIso8601String(),
      'last_message': lastRole == null
          ? null
          : {
              'id': 'm',
              'seq': 1,
              'role': lastRole,
              'content': '',
              'created_at': DateTime.now().subtract(ago).toIso8601String(),
            },
    });

    test('working thinks; waiting on you wins over an old reply', () {
      expect(moodOfBot(bot(working: true)), 'thinking');
      expect(
        moodOfBot(bot(needs: true, lastRole: 'bot', ago: const Duration(hours: 1))),
        'waiting',
      );
    });

    test('a fresh reply is happy, a quiet bot sleeps', () {
      expect(moodOfBot(bot(lastRole: 'bot')), 'happy');
      expect(moodOfBot(bot(lastRole: 'bot', ago: const Duration(hours: 7))), 'sleeping');
      expect(moodOfBot(bot(lastRole: 'bot', ago: const Duration(minutes: 5))), 'idle');
    });

    test('a conversation mood follows the last step', () {
      BotMessage step(String type, {bool ok = true}) => BotMessage.fromJson({
        'id': type,
        'seq': 1,
        'role': 'activity',
        'content': '',
        'payload': {
          'action': {'type': type},
          'ok': ok,
        },
        'created_at': DateTime.now().toIso8601String(),
      });
      expect(moodOfConversation([step('navigate')], working: true, waiting: 0), 'browsing');
      expect(moodOfConversation([step('type')], working: true, waiting: 0), 'typing');
      expect(moodOfConversation([step('click', ok: false)], working: true, waiting: 0), 'error');
      expect(moodOfConversation([step('click')], working: true, waiting: 1), 'waiting');
      expect(moodOfConversation([], working: false, waiting: 0), 'idle');
    });
  });

  test('server addresses are normalised as typed', () {
    expect(normalizeServer('bots.example.com'), 'https://bots.example.com');
    expect(normalizeServer('http://192.168.1.5:3000/some/path'), 'http://192.168.1.5:3000');
    expect(normalizeServer('  '), isNull);
    expect(normalizeServer('http://bots.example.com'), isNull);
    expect(normalizeServer('192.168.220.12:3000'), 'http://192.168.220.12:3000');
    expect(normalizeServer('localhost:3000'), 'http://localhost:3000');
    expect(normalizeServer('8.8.8.8'), 'https://8.8.8.8');
    expect(normalizeServer('someone@gmail.com'), isNull);
  });
}
