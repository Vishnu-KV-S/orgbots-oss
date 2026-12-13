import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/screens/settings.dart';

import 'support.dart';

void main() {
  testWidgets('settings switch the app between the phone’s look, light and dark', (tester) async {
    final (session, _) = await pump(tester, const SettingsScreen());
    expect(session.themeMode.value, ThemeMode.system);

    expect(find.text('System'), findsOneWidget);

    Future<void> pick(String label) async {
      await tester.tap(find.text('Appearance'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await pick('Dark');
    expect(session.themeMode.value, ThemeMode.dark);
    expect(find.text('Dark'), findsOneWidget);
    await pick('Light');
    expect(session.themeMode.value, ThemeMode.light);
    await pick('System');
    expect(session.themeMode.value, ThemeMode.system);
  });
}
