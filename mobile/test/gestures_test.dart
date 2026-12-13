import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/shell.dart';

import 'support.dart';

Future<void> step(WidgetTester tester) async {
  // The main chat's animations never settle: step time on instead.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('a swipe right from the middle of the page opens the side menu', (tester) async {
    await pumpAt(tester, const AppShell());
    await step(tester);
    expect(find.text('Main agents'), findsNothing);
    await tester.flingFrom(const Offset(200, 420), const Offset(240, 0), 1200);
    await step(tester);
    expect(find.text('Main agents'), findsOneWidget);
  });

  testWidgets('a swipe right from the middle of a page goes back', (tester) async {
    await pumpAt(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Center(child: Text('Second'))),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsOneWidget);

    // A leftward drag does nothing.
    await tester.dragFrom(const Offset(300, 400), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsOneWidget);

    await tester.flingFrom(const Offset(160, 400), const Offset(220, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('the tab bar\'s drop picks a tab by a tap, or by sliding it across', (tester) async {
    await pumpAt(tester, const AppShell());
    await step(tester);
    bool selected(String tab) => tester.any(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == tab && w.properties.selected == true,
      ),
    );
    expect(selected('Chat'), isTrue);

    await tester.tap(find.byTooltip('Files'));
    await step(tester);
    expect(selected('Files'), isTrue);

    // Held on Files and slid to Agents, it lands there.
    final from = tester.getCenter(find.byTooltip('Files'));
    final to = tester.getCenter(find.byTooltip('Agents'));
    await tester.timedDragFrom(from, to - from, const Duration(milliseconds: 400));
    await step(tester);
    expect(selected('Agents'), isTrue);
    expect(selected('Files'), isFalse);
  });
}
