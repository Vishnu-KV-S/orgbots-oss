import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../push.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/rows.dart';
import '../widgets/model_picker.dart';
import 'apps.dart';
import 'billing.dart' show AccountRows;
import 'models.dart';
import 'skills.dart';
import 'vault.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.scroll});

  /// The sheet's, so dragging the list down from its top closes the sheet.
  final ScrollController? scroll;

  /// Settings rise from the bottom as a sheet over whatever is showing.
  static Future<void> show(BuildContext context) =>
      showPageSheet<void>(context, (_, scroll) => SettingsScreen(scroll: scroll));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final session = SessionScope.of(context);
    final me = session.me;

    Future<void> leave(Future<void> Function() action) async {
      // Out of the sheet and anything over it, to the app's first page.
      Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
      await action();
    }

    Future<void> changeServer() async {
      final sure = await showGlassDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Change server?'),
          content: const Text('You’ll be signed out of this one.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Change server', style: TextStyle(color: p.danger)),
            ),
          ],
        ),
      );
      if (sure == true) await leave(session.disconnect);
    }

    return Scaffold(
      // The header floats; the list scrolls up under it into the blur.
      extendBodyBehindAppBar: true,
      appBar: SheetHeader(
        title: 'Settings',
        action: GlassButton(
          outlined: true,
          icon: Ic.infoOutline,
          tooltip: 'About Orgbots',
          onPressed: () => showAboutSheet(context, session.server),
        ),
      ),
      body: SoftEdges(
        overSheet: true,
        topFade: 76,
        bottom: MediaQuery.paddingOf(context).bottom > 0,
        bottomFade: MediaQuery.paddingOf(context).bottom + 8,
        child: Readable(
          // Grouped cards and nothing over them, as iOS's settings are: who you are,
          // how the app looks and tells you things, what your bots share, the server.
          child: ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 76, 16, 32),
            children: [
              RowGroup(
                children: [
                  ListTile(
                    minTileHeight: 72,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                    horizontalTitleGap: 14,
                    leading: CircleAvatar(
                      radius: 24,
                      backgroundColor: p.raised,
                      child: Text(
                        me?.initial ?? 'O',
                        style: TextStyle(color: p.text, fontSize: 19, fontWeight: FontWeight.w500),
                      ),
                    ),
                    title: Text(
                      me == null ? 'You' : (me.name.isEmpty ? me.email : me.name),
                      style: TextStyle(color: p.text, fontSize: 17.5),
                    ),
                    subtitle: Text(
                      me == null
                          ? 'Single user · ${_host(session.server)}'
                          : '${me.email} · ${_role(me.role)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textDim, fontSize: 14.5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              RowGroup(
                children: [
                  ValueListenableBuilder(
                    valueListenable: session.themeMode,
                    builder: (context, mode, _) => NavRow(
                      icon: switch (mode) {
                        ThemeMode.light => Ic.lightMode,
                        ThemeMode.dark => Ic.darkMode,
                        ThemeMode.system => Ic.phoneIphone,
                      },
                      label: 'Appearance',
                      value: switch (mode) {
                        ThemeMode.light => 'Light',
                        ThemeMode.dark => 'Dark',
                        ThemeMode.system => 'System',
                      },
                      onTap: () async {
                        final picked = await showActions<ThemeMode>(
                          context,
                          title: 'Appearance',
                          actions: const [
                            SheetAction(ThemeMode.system, 'System', Ic.phoneIphone),
                            SheetAction(ThemeMode.light, 'Light', Ic.lightMode),
                            SheetAction(ThemeMode.dark, 'Dark', Ic.darkMode),
                          ],
                        );
                        if (picked != null) await session.setThemeMode(picked);
                      },
                    ),
                  ),
                  const _Notifications(),
                ],
              ),
              const SizedBox(height: 18),
              RowGroup(
                children: [
                  NavRow(
                    icon: Ic.skills,
                    label: 'Skills',
                    onTap: () =>
                        Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => const SkillsScreen())),
                  ),
                  // Only for an admin: the models people pick from.
                  FutureBuilder(
                    future: ModelCatalog.load(SessionScope.read(context).api),
                    builder: (context, snap) => snap.data?.canManage != true
                        ? const SizedBox.shrink()
                        : NavRow(
                            icon: Ic.models,
                            label: 'Models',
                            value: '${snap.data!.models.length}',
                            onTap: () => Navigator.of(
                              context,
                            ).push(MaterialPageRoute<void>(builder: (_) => const ModelsScreen())),
                          ),
                  ),
                  NavRow(
                    icon: Ic.apps,
                    label: 'Apps',
                    onTap: () =>
                        Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => const AppsScreen())),
                  ),
                  NavRow(
                    icon: Ic.keyOutlined,
                    label: 'Saved logins',
                    onTap: () =>
                        Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => const VaultScreen())),
                  ),
                ],
              ),
              // Billing, AI providers, and the platform's or a reseller's panel.
              const AccountRows(),
              const SizedBox(height: 18),
              RowGroup(
                children: [
                  NavRow(icon: Ic.dnsOutlined, label: 'Server', value: _host(session.server)),
                  NavRow(
                    icon: Ic.openInNew,
                    label: 'Open the web app',
                    onTap: () =>
                        launchUrl(Uri.parse(session.server), mode: LaunchMode.externalApplication),
                  ),
                  NavRow(icon: Ic.swapHoriz, label: 'Change server', onTap: changeServer),
                ],
              ),
              // Last, in a card of its own, so it is easy to find.
              if (session.mode == 'members') ...[
                const SizedBox(height: 18),
                RowGroup(
                  children: [
                    NavRow(
                      icon: Ic.logout,
                      label: 'Sign out',
                      detail: me == null ? null : 'Signed in as ${me.email}',
                      danger: true,
                      onTap: () => leave(session.signOut),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _host(String server) => server.replaceFirst(RegExp('^https?://'), '');

String _role(String role) => role.isEmpty ? role : '${role[0].toUpperCase()}${role.substring(1)}';

/// What Orgbots is and where it is connected, from Settings' ⓘ.
Future<void> showAboutSheet(BuildContext context, String server) => showGlassSheet<void>(
  context: context,
  builder: (context) {
    final p = Palette.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Text(
              'Orgbots',
              style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
            ),
            Text(
              'Persistent AI employees that work in their own browser, remember what you '
              'teach them and ask before anything consequential.',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textDim, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 4),
            Text(
              'Connected to ${_host(server)} · open source, MIT',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textFaint, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  },
);

/// The phone's notifications: a switch when the build and the server can do it,
/// otherwise what is missing and where to set it up.
class _Notifications extends StatelessWidget {
  const _Notifications();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final push = SessionScope.of(context).push;
    return ListenableBuilder(
      listenable: push,
      builder: (context, _) {
        final (String? why, bool can) = switch (push.state) {
          PushState.unsupported => (
            'This build of the app wasn’t given a Firebase project. See the app’s README.',
            false,
          ),
          PushState.serverOff => (
            'Your server isn’t set up to notify phones yet (RUNTIME_FCM_CREDENTIALS).',
            false,
          ),
          PushState.denied => ('Notifications are off for Orgbots in the phone’s settings.', false),
          _ => (push.error, true),
        };
        // A row of the group it sits in: its switch, and why it can't be on when not.
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NavRow(
              icon: Ic.notificationsOutlined,
              label: 'Notifications',
              detail: why ?? 'When an agent replies or needs you',
              trailing: Switch.adaptive(
                value: push.state == PushState.on,
                onChanged: can ? (on) => on ? push.enable() : push.disable() : null,
              ),
            ),
            if (push.state == PushState.on) ...[
              Divider(height: 0.5, thickness: 0.5, indent: 56, color: p.lineStrong),
              NavRow(
                icon: Ic.sendOutlined,
                label: 'Send a test notification',
                onTap: () async {
                  // The server only queues it, so say so; a tap with no answer reads as frozen.
                  String text;
                  try {
                    await push.test();
                    text = 'Test sent. It should arrive in a few seconds.';
                  } on ApiError catch (e) {
                    text = e.message;
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text(text)));
                  }
                },
              ),
            ],
          ],
        );
      },
    );
  }
}
