import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'src/api.dart';
import 'src/bot3d/snapshots.dart';
import 'src/screens/chat.dart';
import 'src/screens/connect.dart';
import 'src/screens/routines.dart' show phoneZone;
import 'src/screens/signin.dart';
import 'src/session.dart';
import 'src/shell.dart';
import 'src/theme.dart';
import 'src/widgets/glass.dart';

void main() {
  // Ship only the icon glyphs the app draws, not every stroke weight's whole font.
  LucideIcons.forceCompileTimeTreeShaking();
  WidgetsFlutterBinding.ensureInitialized();
  final session = Session()..load();
  // Where the phone is, sent with every request from here on (`Api.timezone`), so the
  // server and the agents know whose "10 tomorrow" it is.
  unawaited(phoneZone().then((zone) => session.api.timezone = zone));
  // The phone's Liquid Glass setting, read once now and followed after.
  unawaited(GlassLook.listen());
  runApp(OrgbotsApp(session: session));
}

class OrgbotsApp extends StatefulWidget {
  const OrgbotsApp({super.key, required this.session});
  final Session session;

  @override
  State<OrgbotsApp> createState() => _OrgbotsAppState();
}

class _OrgbotsAppState extends State<OrgbotsApp> {
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    // A tapped notification opens its bot's conversation, over whatever is open.
    session.push.onOpenBot = _openBot;
    // One that arrives while the app is open is a quiet line at the bottom instead.
    session.push.onForeground = (title, body, botId) {
      _messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(body.isEmpty ? title : '$title: $body', maxLines: 2),
          action: botId == null
              ? null
              : SnackBarAction(label: 'Open', onPressed: () => _openBot(botId)),
        ),
      );
    };
  }

  Future<void> _openBot(String botId) async {
    if (session.status != Status.ready) return;
    try {
      final bot = await session.api.getBot(botId);
      await _navigator.currentState?.push(
        MaterialPageRoute<void>(builder: (_) => ChatScreen(bot: bot)),
      );
    } on ApiError {
      // Deleted since, or not this account's: the bots list is where the app already is.
    }
  }

  @override
  Widget build(BuildContext context) {
    return SessionScope(
      session: session,
      // Light, dark or the phone's: Settings → Appearance.
      child: ValueListenableBuilder(
        valueListenable: session.themeMode,
        builder: (context, mode, _) => MaterialApp(
          navigatorKey: _navigator,
          // The bots' heads hold still while pages move ([ClipClock.hold]).
          navigatorObservers: [MotionObserver()],
          scaffoldMessengerKey: _messenger,
          title: 'Orgbots',
          debugShowCheckedModeBanner: false,
          theme: themeFor(Palette.light),
          darkTheme: themeFor(Palette.dark),
          themeMode: mode,
          // The renderer for list avatars sits behind every screen: it has to be laid out
          // to draw, but the screens' opaque backgrounds cover it.
          builder: (context, child) {
            // Status and navigation bar icons that read on the theme's background, for the
            // screens without an app bar (an app bar sets its own).
            final dark = Theme.of(context).brightness == Brightness.dark;
            final bg = Palette.of(context).bg;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: bg,
              ),
              // One shared backdrop for every pane of glass on screen, so the bars,
              // tab bar and composer blur from a single read of what is behind them.
              // A tap anywhere that is not a field or a control puts the keyboard away;
              // a control's own tap still wins the gesture.
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                child: HoldWhileScrolling(
                  child: GlassLookScope(
                    child: BackdropGroup(
                      child: Stack(children: [const SnapshotRenderer(), ?child]),
                    ),
                  ),
                ),
              ),
            );
          },
          home: const _Gate(),
        ),
      ),
    );
  }
}

/// Sends the person to whichever first step they are missing: a server, then a
/// session. Screens only mount once the saved server is known, since they fetch as
/// they mount. When the session ends (signed out, or expired mid-conversation), any
/// screen still open over the bots list closes, so sign-in is what the person sees.
class _Gate extends StatefulWidget {
  const _Gate();

  @override
  State<_Gate> createState() => _GateState();
}

class _GateState extends State<_Gate> {
  Status? _shown;

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final status = session.status == Status.offline ? Status.ready : session.status;
    if (_shown == Status.ready && status != Status.ready) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      });
    }
    _shown = status;
    final Widget screen = switch (status) {
      Status.loading => const Scaffold(body: Center(child: CircularProgressIndicator.adaptive())),
      Status.noServer => const ConnectScreen(),
      Status.signedOut => SignInScreen(link: Uri.base.queryParameters['link']),
      Status.ready || Status.offline => const AppShell(),
    };
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: KeyedSubtree(key: ValueKey(status), child: screen),
    );
  }
}
