import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/theme.dart';
import 'package:orgbots/src/widgets/rich_text.dart';

Widget _host(String text, {bool still = false}) => MaterialApp(
  theme: ThemeData(extensions: const [Palette.dark]),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(body: StreamingText(text)),
  ),
);

String _shown(WidgetTester tester) => tester.widget<BotText>(find.byType(BotText)).text;

void main() {
  testWidgets('a reply flows in, keeps up with what arrives, and settles', (tester) async {
    await tester.pumpWidget(_host('The cheapest is'));
    expect(_shown(tester), isEmpty); // nothing pops in all at once
    await tester.pump(); // the first frame starts the clock
    await tester.pump(const Duration(milliseconds: 100));
    final early = _shown(tester).length;
    expect(early, inExclusiveRange(0, 'The cheapest is'.length));

    // Mid-stream, every letter that has come in is drawn — none dropped while arriving.
    await tester.pump(const Duration(milliseconds: 60));
    final shown = _shown(tester);
    final drawn = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((r) => r.text.toPlainText())
        .join();
    expect(drawn, shown);

    await tester.pumpWidget(_host('The cheapest is **The Road** at £23.21.'));
    await tester.pumpAndSettle();
    expect(_shown(tester), 'The cheapest is **The Road** at £23.21.');
    expect(tester.widget<BotText>(find.byType(BotText)).fresh, 0); // all settled
  });

  testWidgets('a long burst shows at once but for its last words', (tester) async {
    final long = List.filled(60, 'word').join(' ');
    await tester.pumpWidget(_host(long));
    expect(_shown(tester).length, greaterThan(long.length - 60));
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<BotText>(find.byType(BotText)).fresh, lessThanOrEqualTo(48));
    }
    await tester.pumpAndSettle();
    expect(_shown(tester), long);
  });

  testWidgets('with reduce motion on, the text is simply there', (tester) async {
    await tester.pumpWidget(_host('Done.', still: true));
    expect(_shown(tester), 'Done.');
  });
}
