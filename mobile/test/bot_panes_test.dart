import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/screens/memory.dart';
import 'package:orgbots/src/screens/routines.dart';
import 'package:orgbots/src/screens/rules.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

bool wrote(FakeServer server, String method, String path, [bool Function(Object?)? body]) =>
    server.writes.any((w) => w.$1 == method && w.$2 == path && (body?.call(w.$3) ?? true));

final screens = <String, Widget Function()>{
  'memory': () => MemoryScreen(bot: Bot.fromJson(bots.first)),
  'routines': () => RoutinesScreen(bot: Bot.fromJson(bots.first)),
  // Opened by `open` below.
  'new event routine': () => RoutinesScreen(bot: Bot.fromJson(bots.first)),
  'edit event routine': () => RoutinesScreen(bot: Bot.fromJson(bots.first)),
  'rules': () => RulesScreen(bot: Bot.fromJson(awkwardBot)),
};

/// The phone says it is in [zone]; null: it can't say (no plugin), as in a browser.
void phoneIn(String? zone) {
  forgetPhoneZone();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('flutter_timezone'),
    zone == null ? null : (call) async => zone,
  );
}

Map<dynamic, dynamic> posted(FakeServer server) =>
    server.writes.lastWhere((w) => w.$1 == 'POST' && w.$2 == '/bots/b1/routines').$3! as Map;

/// Puts a sheet on screen for the layout checks.
Future<void> open(WidgetTester tester, String screen) async {
  if (screen == 'new event routine') {
    await tester.tap(find.byTooltip('New routine'));
    await settle(tester);
    await tester.tap(find.text('When something happens'));
    await settle(tester);
  } else if (screen == 'edit event routine') {
    await tester.tap(find.textContaining('When a new issue is opened'));
    await settle(tester);
    await tester.tap(find.byTooltip('Edit routine'));
    await settle(tester);
  }
}

void main() {
  setUp(() => phoneIn('Asia/Colombo'));

  testWidgets('memory lists pinned first, filters by kind, and adds one', (tester) async {
    final (_, server) = await pump(tester, screens['memory']!());
    await settle(tester);
    expect(find.text('Prefers paperbacks under £25, delivered to the office.'), findsOneWidget);
    expect(find.textContaining('Added by you · Recalled 7 times'), findsOneWidget);
    expect(find.textContaining('Learned by Price Tracker · Never recalled'), findsOneWidget);

    await tester.tap(find.text('Facts · 1'));
    await tester.pump();
    expect(find.text('Prefers paperbacks under £25, delivered to the office.'), findsNothing);

    await tester.tap(find.byTooltip('Add a memory'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Works from Bengaluru');
    await tester.pump();
    await tester.tap(find.text('Add memory'));
    await tester.pumpAndSettle();
    expect(
      wrote(server, 'POST', '/bots/b1/memories', (b) {
        final m = b! as Map;
        return m['content'] == 'Works from Bengaluru' && m['kind'] == 'fact';
      }),
      isTrue,
    );
  });

  testWidgets('memory pins, forgets one, and forgets everything', (tester) async {
    final (_, server) = await pump(tester, screens['memory']!());
    await settle(tester);
    await tester.tap(find.byTooltip('Pin'));
    await tester.pump();
    expect(
      wrote(server, 'PATCH', '/bots/b1/memories/mem2', (b) => (b! as Map)['pinned'] == true),
      isTrue,
    );

    await tester.tap(find.byTooltip('Forget this').first);
    await tester.pump();
    expect(wrote(server, 'DELETE', '/bots/b1/memories/mem1'), isTrue);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget everything'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget everything').last);
    await tester.pumpAndSettle();
    expect(wrote(server, 'DELETE', '/bots/b1/memories'), isTrue);
  });

  testWidgets('routines toggle, open, and run now', (tester) async {
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    expect(find.text('Morning price check'), findsOneWidget);
    expect(find.textContaining('Needs a signing secret'), findsOneWidget);

    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(
      wrote(server, 'PATCH', '/bots/b1/routines/rt1', (b) => (b! as Map)['active'] == false),
      isTrue,
    );

    await tester.tap(find.text('Morning price check'));
    await tester.pumpAndSettle();
    expect(
      find.text('Check the prices of every book on my list and tell me what dropped.'),
      findsOneWidget,
    );
    expect(find.text('Recent runs'), findsOneWidget);
    await tester.tap(find.text('Run now'));
    await tester.pumpAndSettle();
    expect(wrote(server, 'POST', '/bots/b1/routines/rt1/test'), isTrue);
    expect(find.textContaining('is running it now'), findsOneWidget);
  });

  testWidgets('a new routine runs at the phone’s time, in the phone’s zone', (tester) async {
    phoneIn('Asia/Colombo');
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    await tester.tap(find.byTooltip('New routine'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'Daily digest');
    await tester.enterText(find.byType(TextField).at(1), 'Summarise what changed');
    await tester.pump();
    await tester.tap(find.text('Create routine'));
    await tester.pumpAndSettle();
    final draft = posted(server);
    expect(draft['name'], 'Daily digest');
    expect(draft['kind'], 'schedule');
    expect(draft['timezone'], 'Asia/Colombo');
    expect(draft['cron'], '0 9 * * 1-5');
    expect(draft['approval'], 'default');
    expect(draft['source'], isNull);
    expect(draft['match'], {'events': <String>[], 'contains': '', 'actor': ''});
  });

  testWidgets('a phone that can’t name its zone schedules in UTC', (tester) async {
    phoneIn(null);
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    await tester.tap(find.byTooltip('New routine'));
    await tester.pumpAndSettle();
    // The phone never answers: it gives up after two seconds.
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Your phone’s time, saved in UTC.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'Daily digest');
    await tester.enterText(find.byType(TextField).at(1), 'Summarise what changed');
    await tester.pump();
    await tester.tap(find.text('Create routine'));
    await tester.pumpAndSettle();
    final draft = posted(server);
    expect(draft['timezone'], 'UTC');
    expect(
      draft['cron'],
      scheduleCron(
        'weekdays',
        const TimeOfDay(hour: 9, minute: 0),
        1,
        DateTime.now().timeZoneOffset,
      ),
    );
  });

  testWidgets('a routine can start on an event, with a signing secret', (tester) async {
    phoneIn('Asia/Colombo');
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    await tester.tap(find.byTooltip('New routine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('When something happens'));
    await tester.pump();
    await tester.tap(find.text('Slack'));
    await tester.pump();
    expect(find.text('Signing secret · required'), findsOneWidget);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Answer mentions');
    await tester.enterText(fields.at(1), 'Reply in the thread');
    await tester.enterText(fields.at(2), 'app_mention, message ,');
    await tester.enterText(fields.at(3), 'invoice');
    await tester.enterText(fields.at(5), 's3cret');
    await tester.pump();
    await tester.tap(find.text('Drafts only'));
    await tester.pump();
    await tester.ensureVisible(find.text('Create routine'));
    await tester.tap(find.text('Create routine'));
    await tester.pumpAndSettle();
    final draft = posted(server);
    expect(draft['kind'], 'event');
    expect(draft['cron'], isNull);
    expect(draft['source'], 'slack');
    expect(draft['match'], {
      'events': ['app_mention', 'message'],
      'contains': 'invoice',
      'actor': '',
    });
    expect(draft['signing_secret'], 's3cret');
    expect(draft['approval'], 'drafts');
  });

  testWidgets('editing a routine sends only what changed', (tester) async {
    phoneIn('Asia/Colombo');
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    await tester.tap(find.text('Morning price check'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit routine'));
    await tester.pumpAndSettle();
    // `0 8 * * 1-5` reads back as weekdays at 08:00.
    expect(find.text('At 8:00 AM'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'Early price check');
    await tester.pump();
    await tester.tap(find.text('Every day'));
    await tester.pump();
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final patch = server.writes.lastWhere(
      (w) => w.$1 == 'PATCH' && w.$2 == '/bots/b1/routines/rt1',
    );
    expect(patch.$3, {'name': 'Early price check', 'cron': '0 8 * * *'});
  });

  testWidgets('editing an event routine keeps its filter unless replaced', (tester) async {
    phoneIn('Asia/Colombo');
    final (_, server) = await pump(tester, screens['routines']!());
    await settle(tester);
    await tester.tap(find.textContaining('When a new issue is opened'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit routine'));
    await tester.pumpAndSettle();
    expect(find.text('When something happens'), findsNothing);
    await tester.enterText(find.byType(TextField).at(5), 'new-secret');
    await tester.pump();
    await tester.tap(find.text('Drafts only'));
    await tester.pump();
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final patch = server.writes.lastWhere(
      (w) => w.$1 == 'PATCH' && w.$2 == '/bots/b1/routines/rt2',
    );
    expect(patch.$3, {'approval': 'default', 'signing_secret': 'new-secret'});
  });

  test('a schedule in the routine’s own zone is the time as picked', () {
    const nine = TimeOfDay(hour: 9, minute: 30);
    expect(scheduleCron('day', nine, 1), '30 9 * * *');
    expect(scheduleCron('weekdays', nine, 1), '30 9 * * 1-5');
    expect(scheduleCron('week', nine, 0), '30 9 * * 0');
    expect(scheduleCron('hour', nine, 1), '30 * * * *');
  });

  test('saved in UTC, schedules move with the offset, the day with them', () {
    const nine = TimeOfDay(hour: 9, minute: 0);
    const plus530 = Duration(hours: 5, minutes: 30);
    expect(scheduleCron('day', nine, 1, plus530), '30 3 * * *');
    expect(scheduleCron('weekdays', const TimeOfDay(hour: 2, minute: 0), 1, plus530), '30 20 * * 0-4');
    expect(scheduleCron('week', const TimeOfDay(hour: 2, minute: 0), 0, plus530), '30 20 * * 6');
    expect(
      scheduleCron('weekdays', const TimeOfDay(hour: 20, minute: 0), 1, const Duration(hours: -8)),
      '0 4 * * 2-6',
    );
    expect(scheduleCron('hour', const TimeOfDay(hour: 0, minute: 0), 1, plus530), '30 * * * *');
  });

  testWidgets('rules change a decision, remove one, add one, and turn on review', (tester) async {
    final (_, server) = await pump(tester, screens['rules']!());
    await settle(tester);
    expect(find.text('Clicking'), findsOneWidget);
    expect(find.text('On books.toscrape.com'), findsOneWidget);

    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never').last);
    await tester.pumpAndSettle();
    expect(
      wrote(server, 'POST', '/bots/b3/rules', (b) {
        final r = b! as Map;
        return r['action_type'] == 'click' && r['decision'] == 'deny';
      }),
      isTrue,
    );

    // The fake server keeps its rules as they were: r1 still allows.
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove rule'));
    await tester.pumpAndSettle();
    expect(wrote(server, 'DELETE', '/bots/b3/rules/r1'), isTrue);

    await tester.tap(find.text('Add a rule'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Shop.Example.com');
    await tester.tap(find.text('Add rule'));
    await tester.pumpAndSettle();
    expect(
      wrote(server, 'POST', '/bots/b3/rules', (b) {
        final r = b! as Map;
        return r['host'] == 'shop.example.com' && r['decision'] == 'ask' && r['action_type'] == '*';
      }),
      isTrue,
    );

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(wrote(server, 'PATCH', '/bots/b3', (b) => (b! as Map)['auto_review'] == true), isTrue);
  });

  checkLayouts(screens, prepare: open);
}
