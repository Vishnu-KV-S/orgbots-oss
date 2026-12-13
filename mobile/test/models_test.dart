import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/chat.dart';
import 'package:orgbots/src/screens/models.dart';
import 'package:orgbots/src/screens/settings.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

Future<void> settle(WidgetTester tester) async {
  // The conversation's animations never settle: step time on instead.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('writing opens the composer with the model chip, which switches the model', (
    tester,
  ) async {
    final (_, server) = await pump(tester, ChatScreen(bot: Bot.fromJson(bots.first)));
    await settle(tester);
    expect(find.bySemanticsLabel('Model: Auto'), findsNothing);

    await tester.tap(find.byType(TextField).last);
    await settle(tester);
    expect(find.bySemanticsLabel('Model: Auto'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Model: Auto'));
    await settle(tester);
    // Each model with its version beside it.
    expect(find.textContaining('Pro 4  deepseek-v4-pro', findRichText: true), findsOneWidget);
    expect(find.text('Fastest for quick answers'), findsOneWidget);

    await tester.tap(find.textContaining('Pro 4', findRichText: true));
    await settle(tester);
    final patch = server.writes.lastWhere((w) => w.$1 == 'PATCH' && w.$2 == '/bots/b1');
    expect(patch.$3, {'model_id': 'm1', 'effort': null});
    expect(find.bySemanticsLabel('Model: Pro 4 High'), findsOneWidget);
  });

  testWidgets('an admin finds the models in settings', (tester) async {
    await pump(tester, const SettingsScreen());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Models'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byType(ModelsScreen), findsOneWidget);
    expect(find.text('Pro 4 · default'), findsOneWidget);
    expect(find.text('deepseek · deepseek-v4-flash'), findsOneWidget);
  });

  checkLayouts({
    'models': () => const ModelsScreen(),
    'add a model': () => const EditModelScreen(),
    'edit a model': () => EditModelScreen(model: AiModel.fromJson(models.first)),
  });
}
