import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';

void main() {
  test('a bot has one status line, in the order the plan gives', () {
    Bot bot(Map<String, dynamic> extra) => Bot.fromJson({'id': 'b', 'name': 'Writer', ...extra});
    expect(bot({'status': 'needs_you'}).statusLine, 'Needs you');
    expect(bot({'status': 'working_for', 'working_for': 'Chief'}).statusLine, 'Working for Chief');
    expect(bot({'status': 'queued', 'queued': 2}).statusLine, 'Queued (2)');
    expect(bot({'status': 'idle'}).statusLine, isNull);
    // An older server sends only the flags.
    expect(bot({'needs_attention': true}).statusLine, 'Needs you');
    expect(bot({'working': true}).statusLine, 'Working…');
  });

  test('threads with other agents come from peers, or from inner on an older server', () {
    final now = ChatHistory.fromJson({
      'conversations': <Object>[],
      'peers': [
        {'id': 'p1', 'kind': 'peer', 'title': 'With Chief', 'peer_name': 'Chief'},
        {'id': 'p2', 'kind': 'peer', 'title': 'With Scout', 'peer_name': 'Scout'},
      ],
      'inner': {'id': 'p1', 'kind': 'peer', 'title': 'With Chief'},
    });
    expect(now.threads.map((t) => t.title), ['With Chief', 'With Scout']);
    final older = ChatHistory.fromJson({
      'conversations': <Object>[],
      'inner': {'id': 'i', 'kind': 'inner', 'title': 'Agents'},
    });
    expect(older.threads.map((t) => t.id), ['i']);
  });

  test('a message page carries cards from other conversations and the queue', () {
    final page = MessagePage.fromJson({
      'messages': <Object>[],
      'pending': <Object>[],
      'working': true,
      'cards': [
        {
          'id': 'c',
          'kind': 'approval',
          'conversation_id': 't',
          'here': false,
          'origin': "From Writer's work for Chief",
        },
      ],
      'queued': ['m1'],
      'working_for': 'Chief',
    });
    expect(page.cards.single.origin, "From Writer's work for Chief");
    expect(page.cards.single.here, isFalse);
    expect(page.queued, ['m1']);
    expect(page.workingFor, 'Chief');
    expect(Sent.fromJson({'admitted': true, 'queued': true}).queued, isTrue);
  });

  test('inbox items and requests parse', () {
    final item = InboxItem.fromJson({
      'id': 'approval:x',
      'kind': 'approval',
      'title': 'Writer (working for Chief) needs approval',
      'detail': 'a purchase',
      'bot_id': 'b',
      'bot_name': 'Writer',
      'since': '2026-01-01T10:00:00Z',
      'actions': ['approve', 'always', 'deny'],
    });
    expect(item.actions, ['approve', 'always', 'deny']);
    final r = AgentRequest.fromJson({
      'id': 'r',
      'kind': 'message',
      'state': 'dropped',
      'state_reason': 'Writer was working for 6 hours',
      'summary': 'Write the post',
      'from_name': 'Chief',
      'to_bot_id': 'w',
      'to_name': 'Writer',
      'open': false,
    });
    expect(r.open, isFalse);
    expect(r.stateReason, contains('6 hours'));
  });
}
