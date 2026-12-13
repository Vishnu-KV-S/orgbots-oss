import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:orgbots/main.dart';
import 'package:orgbots/src/conversation.dart' as convo;
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/bot3d/snapshots.dart';
import 'package:orgbots/src/screens/chat.dart';
import 'package:orgbots/src/screens/home.dart';
import 'package:orgbots/src/screens/new_bot.dart';
import 'package:orgbots/src/session.dart';
import 'package:orgbots/src/widgets/common.dart';

import 'support.dart';

void main() {
  _newBotTests();

  testWidgets('home lists bots, the one waiting on you first', (tester) async {
    await pump(tester, const HomeScreen());
    expect(find.text('Researcher'), findsOneWidget);
    expect(find.text('Price Tracker'), findsOneWidget);
    // One status line per agent (plan §6.3): "Needs you" first.
    expect(find.text('Needs you'), findsOneWidget);
    expect(find.text('The cheapest is £23.21'), findsOneWidget);
    final researcher = tester.getTopLeft(find.text('Researcher')).dy;
    final tracker = tester.getTopLeft(find.text('Price Tracker')).dy;
    expect(researcher, lessThan(tracker));

    await tester.enterText(find.byType(TextField), 'price');
    await tester.pump();
    expect(find.text('Researcher'), findsNothing);
    expect(find.text('Price Tracker'), findsOneWidget);
  });

  testWidgets('chat folds steps, renders replies and asks with cards', (tester) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(server.writes.any((w) => w.$2 == '/bots/b1/read'), isTrue);
    expect(find.text('Sign in to books.toscrape.com'), findsOneWidget);
    expect(find.text('Needs approval'), findsOneWidget);
    expect(find.text('Click “Buy now”'), findsOneWidget);
    final work = find.textContaining('Browsed 1 page');
    expect(work, findsOneWidget);
    expect(find.textContaining('1 failed'), findsOneWidget);
    expect(
      find.text('The cheapest is The Road to Little Dribbling at £23.21.', findRichText: true),
      findsWidgets,
    );
    expect(find.text('Find the cheapest travel book'), findsOneWidget);

    // The steps open in a sheet, and a step opens to what came of it.
    await tester.tap(work);
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('Open https://books.toscrape.com'), findsOneWidget);
    expect(find.text('Click “Travel”'), findsOneWidget);
    await tester.tap(find.text('Click “Travel”'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('Error'), findsOneWidget);
    expect(find.text('504'), findsOneWidget);
  });

  testWidgets('a helper\'s turn shows its face and opens to the question and answer', (
    tester,
  ) async {
    await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    final row = find.textContaining('Researcher answered');
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    // The two bots' conversation: the question, the answer, and where it stands.
    expect(find.text('Check two other shops'), findsOneWidget);
    expect(find.text('Both shops are dearer than £23.21.', findRichText: true), findsWidgets);
    expect(find.textContaining('Replied'), findsOneWidget);
    expect(find.text('Chat with Researcher'), findsOneWidget);
    // The asking bot's reasoning stays out of the way until asked for.
    expect(find.text('Researcher knows the travel shelves better.'), findsNothing);
    await tester.tap(find.text('Why?'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('Researcher knows the travel shelves better.'), findsOneWidget);
  });

  testWidgets('a message from another bot is on the bots\' side, under its name', (tester) async {
    await pump(tester, ChatScreen(bot: Bot.fromJson({...bots.first, 'id': 'b9'})));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Researcher wrote', findRichText: true), findsOneWidget);
    final text = find.text('I found a cheaper copy at another shop.', findRichText: true).first;
    // Left, where the bots speak, not right in your bubble.
    expect(tester.getTopLeft(text).dx, lessThan(100));

    // Tapped, it opens the conversation with that bot.
    await tester.tap(find.text('Researcher wrote', findRichText: true));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('Chat with Researcher'), findsOneWidget);
  });

  testWidgets('approving sends the decision', (tester) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Allow once'), findsOneWidget);
    await tester.tap(find.text('Allow once'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      server.writes,
      contains(
        predicate<(String, String, Object?)>(
          (w) => w.$2 == '/bots/b1/pending/p1' && (w.$3 as Map)['decision'] == 'once',
        ),
      ),
    );
  });

  testWidgets('a sign-in card sends the fields once, then clears them', (tester) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    final fields = find.descendant(of: find.byType(ListView), matching: find.byType(TextField));
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), 'me@example.com');
    await tester.enterText(fields.at(1), 'hunter2');
    await tester.tap(find.text('Sign in'));
    await tester.pump(const Duration(milliseconds: 100));
    final sent = server.writes.firstWhere((w) => w.$2 == '/bots/b1/credentials/c1');
    expect(sent.$3, {
      'values': {'email': 'me@example.com', 'pw': 'hunter2'},
      'save': true,
    });
    expect(find.text('hunter2'), findsNothing);
  });

  testWidgets('sending a message posts it and clears the composer', (tester) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    final composer = find.widgetWithText(TextField, 'Message Price Tracker');
    await tester.enterText(composer, 'Thanks — order it');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pump(const Duration(milliseconds: 100));
    final sent = server.writes.firstWhere((w) => w.$2 == '/bots/b1/messages');
    expect((sent.$3 as Map)['text'], 'Thanks — order it');
    expect(find.text('Thanks — order it'), findsNothing);
  });

  testWidgets('a sent message rises to the top, with room under it for the answer', (tester) async {
    await pumpAt(tester, ChatScreen(bot: Bot.fromJson(bots.first)), server: FakeServer(echo: true));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.widgetWithText(TextField, 'Message Price Tracker'), 'Order it');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    final sent = find.text('Order it');
    expect(sent, findsOneWidget);
    // Not at the foot by the composer, as a reply list would leave it, but up under
    // the header, with the screen below it open for what the bot does.
    expect(tester.getTopLeft(sent).dy, lessThan(844 / 3));
  });

  testWidgets('ending the session closes an open chat', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    BotSnapshots.instance.enabled = false;
    final server = FakeServer();
    final session = Session(api: Api(client: server.client))
      ..api.server = 'https://bots.example.com'
      ..status = Status.ready;
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(OrgbotsApp(session: session));
    await tester.pump(const Duration(milliseconds: 300));
    // The app opens on the main chat; the bots are a tab over.
    await tester.tap(find.byTooltip('Agents'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Price Tracker'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ChatScreen), findsOneWidget);

    await session.disconnect();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ChatScreen), findsNothing);
    expect(find.text('Server address'), findsOneWidget);
    expect(server.writes.any((w) => w.$2 == '/auth/sign-out'), isFalse);
  });

  testWidgets('a lost connection says so in the chat, and clears when it is back', (tester) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    const banner = 'Can’t reach the server — reconnecting…';
    expect(find.text(banner), findsNothing);

    server.failMessages = true;
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(banner), findsOneWidget);
    expect(find.text('Find the cheapest travel book'), findsOneWidget);

    server.failMessages = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(banner), findsNothing);
  });
}

void _newBotTests() {
  /// The new-bot sheet, opened the way the app opens it, over a button.
  Future<FakeServer> openSheet(WidgetTester tester, {FakeServer? server}) async {
    final (_, fake) = await pumpAt(
      tester,
      Builder(
        builder: (context) => Center(
          child: TextButton(onPressed: () => NewBotScreen.show(context), child: const Text('Hire')),
        ),
      ),
      size: const Size(390, 3000),
      server: server,
    );
    await tester.tap(find.text('Hire'));
    await tester.pumpAndSettle();
    return fake;
  }

  Future<void> create(WidgetTester tester, String name) async {
    await tester.scrollUntilVisible(
      find.text('Create $name'),
      300,
      scrollable: find
          .descendant(of: find.byKey(const ValueKey('designer')), matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(find.text('Create $name'));
    await tester.pumpAndSettle();
  }

  testWidgets('a gallery bot is made through the template import, with its kit', (tester) async {
    final server = await openSheet(tester);
    expect(find.text('Researcher'), findsWidgets);
    expect(find.text('2 skills'), findsOneWidget, reason: 'the row counts its kit');
    expect(find.text('Shopper'), findsNothing, reason: "the server's gallery, not the app's");

    await tester.tap(find.text('Researcher').first);
    await tester.pumpAndSettle();
    // The kit, reviewed before the agent exists: each skill with its own switch.
    expect(find.textContaining('/research-brief'), findsOneWidget);
    expect(find.textContaining('/source-check'), findsOneWidget);
    final skip = find.bySemanticsLabel('Add the /source-check skill');
    await tester.scrollUntilVisible(
      skip,
      300,
      scrollable: find
          .descendant(of: find.byKey(const ValueKey('designer')), matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(find.descendant(of: skip, matching: find.byType(Switch)).first);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'Scout');
    await tester.pump();
    await create(tester, 'Scout');

    final made = server.writes.firstWhere((w) => w.$2 == '/templates/import');
    final sent = made.$3! as Map;
    expect(sent['catalog'], 'researcher');
    expect(sent['name'], 'Scout');
    expect((sent['brief'] as Map)['boundaries'], [
      'Never pay for access',
    ], reason: 'the kit brief, with only the mission from the form');
    expect(sent['appearance'], isA<Map<String, dynamic>>(), reason: 'the head as designed');
    expect((sent['leave_out'] as Map)['skills'], ['source-check'], reason: 'switched off');
    expect(sent['keep_allows'], false, reason: 'allow rules are opt-in');
    expect(server.writes.where((w) => w.$2 == '/bots'), isEmpty);
  });

  testWidgets('an admin reads a waiting template and approves it', (tester) async {
    final server = await openSheet(tester, server: FakeServer(reviewer: true));
    expect(find.textContaining('Waiting for approval'), findsOneWidget);
    await tester.tap(find.text('Deal finder'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Published by Sam'), findsOneWidget);
    expect(
      tester.widget<PillButton>(find.widgetWithText(PillButton, 'Create Deal finder')).onPressed,
      isNull,
      reason: 'a waiting template cannot be used yet',
    );
    await tester.tap(find.text('Approve and publish'));
    await tester.pumpAndSettle();
    final sent = server.writes.firstWhere((w) => w.$2 == '/templates/catalogue/deal-finder/review');
    expect((sent.$3! as Map)['status'], 'published');
  });

  testWidgets('a server without a gallery still makes a bot from the app list', (tester) async {
    final server = await openSheet(tester, server: FakeServer(noGallery: true));
    await tester.tap(find.text('Researcher').first);
    await tester.pumpAndSettle();
    await create(tester, 'Researcher');
    expect(server.writes.where((w) => w.$2 == '/bots'), hasLength(1));
    expect(server.writes.where((w) => w.$2 == '/templates/import'), isEmpty);
  });

  test('turns with bots back to back share one line, each answer with its ask', () {
    Map<String, dynamic> step(int seq, String type, String bot) => message(seq, 'activity', '', {
      'action': {'type': type, 'bot': bot, 'text': 'task'},
      'ok': true,
    });
    final items = convo.group([
      for (final m in [
        message(1, 'user', 'Plan the launch'),
        step(2, 'ask_bot', 'Researcher'),
        step(3, 'bot_answer', 'Researcher'),
        step(4, 'ask_bot', 'Writer'),
        step(5, 'bot_answer', 'Writer'),
        message(6, 'bot', 'Done.'),
      ])
        BotMessage.fromJson(m),
    ]);
    expect(items.map((i) => i.runtimeType), [
      convo.MessageItem,
      convo.TalksItem,
      convo.MessageItem,
    ]);
    final talks = (items[1] as convo.TalksItem).talks;
    expect(
      [for (final t in talks) (t.botName, t.answer?.id)],
      [('Researcher', 'm3'), ('Writer', 'm5')],
    );
  });
}
