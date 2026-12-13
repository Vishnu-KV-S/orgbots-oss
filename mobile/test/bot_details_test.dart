import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/bot_brief.dart';
import 'package:orgbots/src/screens/bot_details.dart';
import 'package:orgbots/src/screens/bot_look.dart';
import 'package:orgbots/src/screens/chat.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

void main() {
  testWidgets('the chat header opens the bot’s details', (tester) async {
    await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    // Replies don't repeat the bot's name; the header is where it is.
    await tester.tap(find.text('Price Tracker').first);
    // The conversation's animations never settle: let the page transition finish.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BotDetailsScreen), findsOneWidget);
    expect(find.text('Brief'), findsOneWidget);
    expect(find.text('Find the best price.'), findsOneWidget);
  });

  testWidgets('details toggle Auto Review and pin', (tester) async {
    final (_, server) = await pump(tester, BotDetailsScreen(bot: Bot.fromJson(bots.first)));
    await tester.tap(find.text('Auto Review'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Pin'));
    await tester.pump(const Duration(milliseconds: 100));
    String patched(int i) => server.writes.where((w) => w.$1 == 'PATCH').elementAt(i).$3.toString();
    expect(patched(0), '{auto_review: true}');
    expect(patched(1), '{pinned: true}');
  });

  testWidgets('duplicate opens the copy', (tester) async {
    final (_, server) = await pump(tester, BotDetailsScreen(bot: Bot.fromJson(bots.first)));
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(server.writes.any((w) => w.$2 == '/bots/b1/duplicate'), isTrue);
    expect(find.byType(ChatScreen), findsOneWidget);
  });

  testWidgets('an agent is published to the gallery, for an admin to approve', (tester) async {
    final (_, server) = await pump(tester, BotDetailsScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    final row = find.text('Publish to the gallery');
    await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Research'));
    await tester.enterText(find.byType(TextField).last, 'Finds the cheapest copy');
    await tester.tap(find.text('Publish').last);
    await tester.pumpAndSettle();
    final sent = server.writes.firstWhere((w) => w.$2 == '/bots/b1/publish').$3! as Map;
    expect(sent['category'], 'research');
    expect(sent['blurb'], 'Finds the cheapest copy');
    expect(find.textContaining('Sent for approval'), findsOneWidget);
  });

  testWidgets('the brief saves its lines, without blanks', (tester) async {
    final (_, server) = await pump(tester, BotBriefScreen(bot: Bot.fromJson(awkwardBot)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Changed mission, responsibilities'), findsNothing);
    expect(find.textContaining('Learned the person wants the cheapest'), findsOneWidget);
    final boundaries = find.byType(TextField).at(2);
    await tester.enterText(boundaries, 'Never pay\n\n  Never post  ');
    await tester.pump();
    await tester.tap(find.text('Save brief'));
    await tester.pump(const Duration(milliseconds: 100));
    final saved = server.writes.firstWhere((w) => w.$1 == 'PATCH' && w.$2 == '/bots/b3');
    final brief = (saved.$3! as Map)['brief'] as Map;
    expect(brief['boundaries'], ['Never pay', 'Never post']);
    expect((brief['duties'] as List).length, 3);
  });

  testWidgets('restoring a revision posts it', (tester) async {
    final (_, server) = await pump(tester, BotBriefScreen(bot: Bot.fromJson(bots.first)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    await tester.tap(find.text('Restore').last);
    await tester.pump(const Duration(milliseconds: 100));
    expect(server.writes.any((w) => w.$2 == '/bots/b1/brief/revisions/1/restore'), isTrue);
  });

  testWidgets('a new look saves only once changed', (tester) async {
    final (_, server) = await pump(tester, BotLookScreen(bot: Bot.fromJson(bots.first)));
    await tester.tap(find.text('Sprout'));
    await tester.pump();
    await tester.tap(find.text('Save look'));
    await tester.pump(const Duration(milliseconds: 100));
    final saved = server.writes.firstWhere((w) => w.$2 == '/bots/b1');
    expect((saved.$3! as Map)['appearance'], {
      'shape': 'hexagon',
      'body': '#2f8f58',
      'trim': '#c9a45c',
      'screen': '#7dff9a',
    });
  });

  testWidgets('animations open on a page of their own, and the one picked stays', (tester) async {
    await pump(tester, BotLookScreen(bot: Bot.fromJson(bots.first)));
    expect(find.text('Done'), findsOneWidget);
    await tester.tap(find.text('Animation'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thinking'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Thinking'), findsOneWidget);

    await tester.tap(find.text('Act out a feeling'));
    await tester.pumpAndSettle();
    expect(find.text('Sceptical'), findsOneWidget);
  });

  checkLayouts({
    'bot details': () => BotDetailsScreen(bot: Bot.fromJson(awkwardBot)),
    'brief': () => BotBriefScreen(bot: Bot.fromJson(awkwardBot)),
    'look': () => BotLookScreen(bot: Bot.fromJson(awkwardBot)),
  });
}
