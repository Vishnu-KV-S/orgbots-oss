import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/screens/apps.dart';

import 'support.dart';

void main() {
  testWidgets('apps lists what is connected and what can be added', (tester) async {
    await pump(tester, const AppsScreen());

    expect(find.text('Gmail'), findsWidgets);
    expect(find.text('Built in · 2 tools'), findsOneWidget);
    expect(find.text('Mail (any mailbox)'), findsOneWidget);
    expect(find.text('Connected'), findsWidgets);
    // Each app shows its mark, or its initial where there is none.
    expect(find.byType(AppTile), findsNWidgets(4));
    expect(find.text('O'), findsOneWidget);
    // A sign-in app this server has not set up says so, rather than failing in the browser.
    await tester.tap(find.bySemanticsLabel('Set up Outlook Mail'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ask your admin'), findsOneWidget);
    expect(find.textContaining('RUNTIME_'), findsNothing);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'outlook');
    await tester.pump();
    expect(find.text('Mail (any mailbox)'), findsNothing);
  });

  testWidgets('a mailbox is connected with its address and app password', (tester) async {
    final (_, server) = await pump(tester, const AppsScreen());

    await tester.tap(find.bySemanticsLabel('Set up Mail (any mailbox)'));
    await tester.pumpAndSettle();
    expect(find.text('An app password.'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fill in: Email address, App password'), findsOneWidget);

    final fields = find.descendant(of: find.byType(LoginForm), matching: find.byType(TextField));
    await tester.enterText(fields.at(0), 'team@zoho.in');
    await tester.enterText(fields.at(1), 'app-pw');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();

    final (method, path, body) = server.writes.last;
    expect((method, path), ('POST', '/marketplace/connectors/mail'));
    expect(body, {
      'fields': {'email': 'team@zoho.in', 'password': 'app-pw'},
    });
    expect(find.text('Connected Mail (any mailbox).'), findsOneWidget);
  });

  testWidgets('a connected app shows what agents can do with it', (tester) async {
    await pump(tester, const AppsScreen());
    await tester.tap(find.text('Built in · 2 tools'));
    await tester.pumpAndSettle();
    expect(find.text('search_mail'), findsOneWidget);
    expect(find.text('reads'), findsOneWidget);
    expect(find.text('asks first'), findsOneWidget);
    expect(find.text('Sign in again'), findsOneWidget);
  });
}
