import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/group_chat.dart';
import 'package:orgbots/src/screens/home.dart';
import 'package:orgbots/src/screens/new_group.dart';
import 'package:orgbots/src/screens/skills.dart';
import 'package:orgbots/src/screens/vault.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

List<Bot> get allBots => [...bots, awkwardBot].map(Bot.fromJson).toList();

bool wrote(FakeServer server, String method, String path, [bool Function(Object?)? body]) =>
    server.writes.any((w) => w.$1 == method && w.$2 == path && (body?.call(w.$3) ?? true));

void main() {
  testWidgets('home lists groups on its Groups tab', (tester) async {
    await pump(tester, const HomeScreen());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Book buying'), findsNothing);
    await tester.tap(find.text('Groups'));
    await tester.pump();
    expect(find.text('Book buying'), findsOneWidget);
    expect(find.text('Researcher working…'), findsOneWidget);
    expect(find.byTooltip('New group'), findsOneWidget);
  });

  testWidgets('a search also looks through every conversation', (tester) async {
    await pump(tester, const HomeScreen());
    await tester.enterText(find.byType(TextField), 'cheapest');
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('In messages'), findsOneWidget);
  });

  testWidgets('a group chat shows its transcript and posts', (tester) async {
    final (_, server) = await pump(
      tester,
      GroupChatScreen(group: Group.fromJson(groups.first), bots: allBots),
    );
    await settle(tester);
    expect(wrote(server, 'POST', '/groups/g1/read'), isTrue);
    expect(find.text('Researcher is working…'), findsWidgets);
    expect(find.text('Researcher joined'), findsOneWidget);
    expect(
      find.text('Found three: The Road, Notes and Neither Here.', findRichText: true),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), 'Thanks both');
    await tester.tap(find.byTooltip('Send'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      wrote(
        server,
        'POST',
        '/groups/g1/messages',
        (b) => (b as Map)['text'] == 'Thanks both' && b['thread_root'] == null,
      ),
      isTrue,
    );
  });

  testWidgets('typing @ offers the members by name', (tester) async {
    await pump(tester, GroupChatScreen(group: Group.fromJson(groups.first), bots: allBots));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'hey @Pr');
    await tester.pump();
    expect(find.text('@Price Tracker'), findsOneWidget);
    expect(find.text('@Researcher'), findsNothing);
    await tester.tap(find.text('@Price Tracker'));
    await tester.pump();
    expect(find.text('hey @Price Tracker '), findsOneWidget);
  });

  testWidgets('a new group needs two bots and sends its lead', (tester) async {
    final (_, server) = await pump(tester, NewGroupScreen(bots: allBots));
    await tester.tap(find.text('Start the group'));
    await tester.pump();
    expect(find.text('Pick at least two agents'), findsOneWidget);
    expect(wrote(server, 'POST', '/groups'), isFalse);
    await tester.tap(find.text('Price Tracker'));
    await tester.tap(find.text('Researcher'));
    await tester.pump();
    await tester.tap(find.text('Start the group'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      wrote(
        server,
        'POST',
        '/groups',
        (b) => (b as Map)['lead'] == 'b1' && (b['members'] as List).length == 2,
      ),
      isTrue,
    );
  });

  testWidgets('a group’s members and lead change from its members sheet', (tester) async {
    final (_, server) = await pump(
      tester,
      GroupChatScreen(group: Group.fromJson(groups.first), bots: allBots),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Members'));
    await settle(tester);
    await tester.tap(find.text('Edit members'));
    await settle(tester);
    expect(find.text('Edit group'), findsOneWidget);
    // Price Tracker (the lead) and Researcher are in; add the third bot, lead with it.
    await tester.tap(find.text(longName).first);
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, longName));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 100));
    final patch = server.writes.lastWhere((w) => w.$1 == 'PATCH' && w.$2 == '/groups/g1');
    expect(patch.$3, {
      'members': ['b1', 'b2', 'b3'],
      'lead': 'b3',
    });
  });

  testWidgets('taking out the lead hands the lead to another member', (tester) async {
    final (_, server) = await pump(
      tester,
      NewGroupScreen(bots: allBots, group: Group.fromJson(groups.first)),
    );
    await tester.tap(find.text('Price Tracker').first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    // One bot is not a group.
    expect(find.text('Pick at least two agents'), findsOneWidget);
    await tester.tap(find.text(longName).first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 100));
    final patch = server.writes.lastWhere((w) => w.$1 == 'PATCH' && w.$2 == '/groups/g1');
    expect(patch.$3, {
      'members': ['b2', 'b3'],
      'lead': 'b2',
    });
  });

  testWidgets('home’s group menu edits members', (tester) async {
    await pump(tester, const HomeScreen());
    await settle(tester);
    await tester.tap(find.text('Groups'));
    await tester.pump();
    await tester.longPress(find.text('Book buying'));
    await settle(tester);
    await tester.tap(find.text('Edit members'));
    await settle(tester);
    expect(find.text('Edit group'), findsOneWidget);
  });

  testWidgets('skills list, and a draft is marked ready', (tester) async {
    final (_, server) = await pump(tester, const SkillsScreen());
    await settle(tester);
    expect(find.text('Write the weekly price report'), findsOneWidget);
    expect(find.textContaining('1 draft to review'), findsOneWidget);
    await tester.tap(find.textContaining('Check out with the saved card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark ready'));
    await tester.pumpAndSettle();
    expect(wrote(server, 'PATCH', '/skills/sk2', (b) => (b as Map)['status'] == 'ready'), isTrue);

    await tester.tap(find.text('Browse'));
    await settle(tester);
    await tester.tap(find.text('Install'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(wrote(server, 'POST', '/marketplace/skills/summarize-page'), isTrue);
  });

  testWidgets('a skill names who it is for, and the editor narrows it', (tester) async {
    final (_, server) = await pump(tester, SkillsScreen(current: Bot.fromJson(bots[1])));
    await settle(tester);
    // Opened from Researcher: only what it can use, until All is chosen.
    expect(find.text('Write the weekly price report'), findsOneWidget);
    expect(find.textContaining('Check out with the saved card'), findsNothing);
    await tester.tap(find.text('All'));
    await settle(tester);
    expect(find.textContaining('Price Tracker · '), findsOneWidget, reason: 'its scope');
    expect(find.textContaining('Every agent'), findsOneWidget);

    await tester.tap(find.text('Write the weekly price report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    final mine = find.text('Only the agents I choose — the others never see it');
    await tester.scrollUntilVisible(mine, 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(mine);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      wrote(server, 'PATCH', '/skills/sk1', (b) => ((b as Map)['bot_ids'] as List).single == 'b2'),
      isTrue,
      reason: 'narrowed to the agent it was opened from',
    );
  });

  testWidgets('saved logins switch auto-fill', (tester) async {
    final (_, server) = await pump(tester, const VaultScreen());
    await settle(tester);
    expect(find.text('books.toscrape.com'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 100));
    expect(wrote(server, 'PATCH', '/vault/v1', (b) => (b as Map)['auto_use'] == false), isTrue);
  });

  // Every new screen through the same layout and accessibility checks as
  // `layout_test.dart`.
  setUpAll(loadRealFonts);
  final screens = <String, Widget Function()>{
    'group chat': () => GroupChatScreen(group: Group.fromJson(groups.first), bots: allBots),
    'empty group chat': () => GroupChatScreen(group: Group.fromJson(groups.last), bots: allBots),
    'new group': () => NewGroupScreen(bots: allBots),
    'edit group': () => NewGroupScreen(bots: allBots, group: Group.fromJson(groups.last)),
    'skills': () => const SkillsScreen(),
    'vault': () => const VaultScreen(),
    // Switched to its Groups tab by `show`.
    'home on groups': () => const HomeScreen(),
  };

  Future<void> show(WidgetTester tester, String screen) async {
    if (screen == 'home on groups') {
      await tester.tap(find.text('Groups'));
      await settle(tester);
    }
  }

  checkLayouts(screens, prepare: show);
}
