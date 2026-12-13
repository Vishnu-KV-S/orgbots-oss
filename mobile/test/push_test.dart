import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/push.dart';
import 'package:orgbots/src/screens/settings.dart';

import 'support.dart';

void main() {
  test('a notification opens the bot its url names', () {
    expect(Push.botOf({'url': '/?bot=b1'}), 'b1');
    expect(Push.botOf({'url': '/'}), isNull);
    expect(Push.botOf({'url': '/?bot='}), isNull);
    expect(Push.botOf({}), isNull);
  });

  test('a build without a Firebase project has no push', () {
    expect(Push.built, isFalse);
  });

  testWidgets('settings say why notifications are unavailable', (tester) async {
    final (session, _) = await pump(tester, const SettingsScreen());
    await session.push.start();
    await tester.pump();
    expect(session.push.state, PushState.unsupported);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.textContaining('wasn’t given a Firebase project'), findsOneWidget);
    expect(find.text('Send a test notification'), findsNothing);
  });
}
