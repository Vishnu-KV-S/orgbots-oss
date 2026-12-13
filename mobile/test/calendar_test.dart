import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/screens/calendar.dart';
import 'package:orgbots/src/screens/routines.dart' show forgetPhoneZone;

import 'support.dart';

void main() {
  setUp(() {
    // The phone is in Kolkata, as the routines' tests have it.
    forgetPhoneZone();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter_timezone'),
      (call) async => 'Asia/Kolkata',
    );
  });

  testWidgets('the calendar shows today’s events and what an event is', (tester) async {
    await pump(tester, const CalendarScreen());

    expect(find.textContaining('Today · '), findsOneWidget);
    expect(find.text('Stand-up'), findsOneWidget);
    expect(find.text('10:00–10:15'), findsOneWidget);
    expect(find.textContaining('Agents: Price Tracker'), findsOneWidget);
    // With no projects there is no space to switch to.
    expect(find.byType(ChoiceChip), findsNothing);

    await tester.tap(find.text('Stand-up'));
    await tester.pumpAndSettle();
    expect(find.text('Every weekday'), findsOneWidget);
    expect(find.text('Price Tracker (agent)'), findsOneWidget);
    expect(find.text('Reminder 10 min before'), findsOneWidget);
    expect(find.text('Cancel only this one'), findsOneWidget);
  });

  testWidgets('a new event is added with its title, time and repeat', (tester) async {
    final (_, server) = await pump(tester, const CalendarScreen());

    await tester.tap(find.byTooltip('New event'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(find.text('Give the event a title.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Vendor call');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    final (method, path, body) = server.writes.last;
    expect((method, path), ('POST', '/calendar/events'));
    final sent = body! as Map;
    expect(sent['title'], 'Vendor call');
    expect(sent['timezone'], 'Asia/Kolkata');
    expect(sent['repeat'], 'none');
    expect(sent['reminders'], [10]);
    expect(sent['start'], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:00$')));
  });
}
