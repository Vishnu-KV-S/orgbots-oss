import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/chat.dart';
import 'package:orgbots/src/screens/projects.dart';
import 'package:orgbots/src/session.dart';

import 'support.dart';

Future<void> step(WidgetTester tester) async {
  // A chat's animations never settle: step time on instead.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('a chat lists its history, starts a new chat and opens an old one', (tester) async {
    final (_, server) = await pumpAt(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await step(tester);
    await tester.tap(find.byTooltip('Chats and history'));
    await step(tester);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.textContaining('Compare book prices'), findsOneWidget);
    expect(find.textContaining('Plan the trip'), findsOneWidget);
    // One thread per agent, by name, instead of a single "Between agents".
    expect(find.textContaining('With Chief'), findsOneWidget, reason: 'apart from the chats');

    await tester.tap(find.text('New chat'));
    await step(tester);
    expect(
      server.writes.where((w) => w.$1 == 'POST' && w.$2.endsWith('/conversations')),
      hasLength(1),
    );

    await tester.tap(find.byTooltip('Chats and history'));
    await step(tester);
    await tester.tap(find.textContaining('Plan the trip'));
    await step(tester);
    expect(server.writes.any((w) => w.$2.endsWith('/conversations/c1/open')), isTrue);
  });

  testWidgets('the inner conversation is read, not written in', (tester) async {
    final (_, server) = await pumpAt(
      tester,
      ChatScreen(bot: Bot.fromJson(bots.first), conversationId: 'ci'),
    );
    await step(tester);
    expect(find.byTooltip('Chats and history'), findsNothing);
    expect(find.textContaining('Only agents write here'), findsOneWidget);
    expect(server.requests.any((u) => u.queryParameters['conversation'] == 'ci'), isTrue);
  });

  test('the main agent picked is remembered across restarts, and forgotten on sign-out', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = Session(api: Api());
    await first.setMainAgent('m2');
    final again = Session(api: Api());
    await again.load();
    expect(again.mainAgent, 'm2');
    await again.setMainAgent(null);
    final after = Session(api: Api());
    await after.load();
    expect(after.mainAgent, isNull);
  });

  testWidgets('a project makes a group chat of its own agents', (tester) async {
    final project = Project.fromJson(projectJson);
    await pumpAt(tester, ProjectScreen(project: project), size: const Size(390, 1600));
    await step(tester);
    await tester.tap(find.byTooltip('Add agents'));
    await step(tester);
    expect(find.text('New project agent'), findsOneWidget);
    expect(find.text('New group chat'), findsOneWidget);
  });

  testWidgets('a project shows what its team knows, and who recorded it', (tester) async {
    final server = FakeServer();
    final project = Project.fromJson(projectJson);
    await pumpAt(
      tester,
      ProjectScreen(project: project),
      server: server,
      size: const Size(390, 1600),
    );
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    expect(find.text('What the team knows'), findsOneWidget);
    expect(find.text('Hill Country Hotel · first delivery'), findsOneWidget);
    expect(find.text('Earliest first delivery Thu 24 Dec'), findsOneWidget);
    expect(find.textContaining('Omar'), findsOneWidget);
  });

  testWidgets('a project runs on a task board and roles, which the person can change', (
    tester,
  ) async {
    final project = Project.fromJson(projectJson);
    final (_, server) = await pumpAt(
      tester,
      ProjectScreen(project: project),
      size: const Size(390, 1600),
    );
    await step(tester);
    await tester.tap(find.text('Tasks'));
    await step(tester);
    // Blocked first, then in review — with who has each.
    expect(find.text('Blocked · 1'), findsOneWidget);
    expect(find.text('In review · 1'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Blocked · 1')).dy,
      lessThan(tester.getTopLeft(find.text('In review · 1')).dy),
    );
    expect(find.textContaining('Researcher · Researcher: Draft in /post.md'), findsOneWidget);

    await tester.tap(find.text('#1  Draft the launch post'));
    await step(tester);
    expect(find.text('Under 300 words'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await step(tester);
    final moved = server.writes.lastWhere((w) => w.$2 == '/projects/p1/tasks/1');
    expect(moved.$3, {'status': 'done'});
    await tester.tap(find.byTooltip('Close'));
    await step(tester);

    await tester.tap(find.text('Team'));
    await step(tester);
    expect(find.text('Lead'), findsOneWidget);
    await tester.tap(find.text('Researcher'));
    await step(tester);
    await tester.tap(find.text('Reviewer'));
    await step(tester);
    final role = server.writes.lastWhere((w) => w.$2 == '/bots/b2');
    expect(role.$3, {'role': 'reviewer'});
  });
}
