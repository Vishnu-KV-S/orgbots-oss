import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/new_bot.dart';
import 'package:orgbots/src/widgets/look_designer.dart';

import 'support.dart';

void main() {
  testWidgets('an app template opens the designer, and Create makes the bot', (tester) async {
    Bot? made;
    // The app's own templates: a server with a gallery shows its own (screens_test).
    final (_, server) = await pumpAt(
      tester,
      Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async => made = await NewBotScreen.show(context),
            child: const Text('Hire'),
          ),
        ),
      ),
      size: const Size(390, 3000),
      server: FakeServer(noGallery: true),
    );
    await tester.tap(find.text('Hire'));
    await tester.pumpAndSettle();
    expect(find.text('Shopper'), findsOneWidget);
    expect(find.text('New main agent'), findsOneWidget);

    await tester.tap(find.text('Shopper'));
    await tester.pumpAndSettle();
    expect(find.byType(LookDesigner), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Deal Finder');
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Create Deal Finder'),
      300,
      scrollable: find
          .descendant(of: find.byKey(const ValueKey('designer')), matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(find.text('Create Deal Finder'));
    await tester.pumpAndSettle();

    final posted = server.writes.firstWhere((w) => w.$1 == 'POST' && w.$2 == '/bots');
    expect((posted.$3! as Map)['name'], 'Deal Finder');
    expect((posted.$3! as Map)['kind'], 'main', reason: 'made from Agents, it is a main agent');
    expect(made?.id, bots.first['id']);
  });

  testWidgets('a project makes its own agent, from its own shelves', (tester) async {
    final (_, server) = await pumpAt(
      tester,
      Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => NewBotScreen.show(context, projectId: 'p1', projectName: 'Launch'),
            child: const Text('Hire'),
          ),
        ),
      ),
      size: const Size(390, 3000),
      server: FakeServer(),
    );
    await tester.tap(find.text('Hire'));
    await tester.pumpAndSettle();
    expect(find.text('New project agent'), findsOneWidget);
    final asked = server.requests.where((u) => u.path.endsWith('/templates/catalogue'));
    expect(asked.single.queryParameters['level'], 'project');

    await tester.tap(find.text('Custom agent'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Launch Writer');
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Create Launch Writer'),
      300,
      scrollable: find
          .descendant(of: find.byKey(const ValueKey('designer')), matching: find.byType(Scrollable))
          .first,
    );
    await tester.tap(find.text('Create Launch Writer'));
    await tester.pumpAndSettle();

    final posted = server.writes.firstWhere((w) => w.$1 == 'POST' && w.$2 == '/bots');
    expect((posted.$3! as Map)['project_id'], 'p1');
    expect((posted.$3! as Map).containsKey('kind'), isFalse);
  });
}
