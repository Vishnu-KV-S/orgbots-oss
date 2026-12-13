import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

import 'api.dart';
import 'screens/all_files.dart';
import 'screens/apps.dart';
import 'screens/calendar.dart';
import 'bot3d/snapshots.dart';
import 'screens/chat.dart';
import 'screens/collab.dart';
import 'screens/home.dart';
import 'screens/new_bot.dart';
import 'screens/new_group.dart';
import 'screens/projects.dart';
import 'screens/settings.dart';
import 'session.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/glass.dart';
import 'widgets/icons.dart';
import 'widgets/motion.dart';

/// The app's frame, as Claude's is: four pages — the main chat, projects, files and
/// bots — over a glass tab bar at the foot, and a drawer of everything recent that slides
/// in from the left, pushing the page aside.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, KeyboardWatch {
  int _tab = 0;
  late final AnimationController _drawer =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 420))
        ..addListener(_drawerMoved)
        // Settled open or shut: the page's blur and glass come back.
        ..addStatusListener((_) => setState(() {}));

  /// The bots' heads hold still while the drawer is out at all — sliding, or holding
  /// the page aside ([ClipClock.hold]).
  bool _holding = false;

  void _drawerMoved() {
    final out = _drawer.value > 0;
    if (out && !_holding) {
      _holding = true;
      ClipClock.hold();
    } else if (!out && _holding) {
      _holding = false;
      ClipClock.release();
    }
  }

  final _recents = GlobalKey<_DrawerPanelState>();

  /// The main agent the Chat tab talks to — remembered on the phone (`Session`); null
  /// for the person's first.
  late String? _mainId = SessionScope.read(context).mainAgent;

  /// Bumped when the Chat tab's agent changes chat, so its conversation starts over.
  int _chat = 0;

  /// From the drawer: talk to this main agent on the Chat tab.
  void _selectMain(Bot bot) {
    setState(() {
      _mainId = bot.id;
      _tab = 0;
    });
    unawaited(SessionScope.read(context).setMainAgent(bot.id));
    _close();
    unawaited(_recents.currentState?.load());
  }

  /// From the drawer: one of the main agent's chats (null for a new one) on the Chat tab.
  Future<void> _openChat(String botId, String? conversation) async {
    final api = SessionScope.read(context).api;
    try {
      if (conversation == null) {
        await api.newConversation(botId);
      } else {
        await api.openConversation(botId, conversation);
      }
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _chat++;
      _tab = 0;
    });
    _close();
    unawaited(_recents.currentState?.load());
  }

  /// The tab bar's height; it sits low, partly in the home bar's area, as Claude's does.
  static const bar = 50.0;

  /// What the tab bar keeps clear under itself: the home bar's area, less what it
  /// borrows of it.
  static double footOf(BuildContext context) =>
      math.max(MediaQuery.paddingOf(context).bottom - 12, 6);

  @override
  void dispose() {
    if (_holding) ClipClock.release();
    _drawer.dispose();
    super.dispose();
  }

  void _open() {
    HapticFeedback.lightImpact();
    FocusManager.instance.primaryFocus?.unfocus();
    _recents.currentState?.load();
    _settle(1);
  }

  void _close() => _settle(0);

  void _settle(double to) {
    if (Motion.reduced(context)) {
      _drawer.value = to;
      return;
    }
    _drawer.animateTo(
      to,
      curve: to == 1 ? Motion.sheet : Curves.easeOutCubic,
      duration: Duration(milliseconds: to == 1 ? 460 : 300),
    );
  }

  /// A finger is moving the drawer: the page is in motion, as when it animates.
  bool _dragging = false;

  void _drag(DragUpdateDetails d, double width) {
    _dragging = true;
    _drawer.value = (_drawer.value + d.primaryDelta! / width).clamp(0.0, 1.0);
  }

  void _release(DragEndDetails d, double width) {
    _dragging = false;
    final v = d.primaryVelocity ?? 0;
    if (v.abs() > 400) {
      v > 0 ? _open() : _close();
    } else {
      _drawer.value > 0.5 ? _open() : _close();
    }
  }

  void _select(int i) {
    if (i == _tab) return;
    tap();
    setState(() => _tab = i);
  }

  /// From the drawer: a conversation opens over whatever page is showing.
  Future<void> _push(Widget screen) async {
    _close();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final size = MediaQuery.sizeOf(context);
    final width = math.min(size.width * 0.84, 380.0);
    final keyboard = keyboardUp;
    // What the tab bar covers at the foot: itself, its margin and the home bar's area —
    // less whatever of it the keyboard covers, frame by frame as it slides, so a page's
    // composer rests where it is until the keyboard reaches it and then rides on top of
    // it, rather than everything jumping the bar's height the moment typing starts.
    final inset = math.max(0.0, bar + footOf(context) - MediaQuery.viewInsetsOf(context).bottom);
    final pages = [
      _MainChat(
        selected: _mainId,
        chat: _chat,
        onMenu: _open,
        bottomInset: inset,
        onShown: (bot) => _recents.currentState?.shown(bot.id),
      ),
      ProjectsPage(onMenu: _open, bottomInset: inset, active: _tab == 1),
      FilesPage(onMenu: _open, bottomInset: inset, active: _tab == 2),
      HomeScreen(onMenu: _open, bottomInset: inset),
    ];

    return PopScope(
      canPop: _drawer.value == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _close();
      },
      child: Scaffold(
        backgroundColor: p.drawer,
        resizeToAvoidBottomInset: false,
        body: AnimatedBuilder(
          animation: _drawer,
          builder: (context, _) {
            final t = _drawer.value;
            return Stack(
              children: [
                // The drawer sits under the page and is uncovered as the page slides.
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: width,
                  // Closed, it is not there at all: nothing under the page takes a tap.
                  child: Visibility(
                    visible: t > 0,
                    maintainState: true,
                    child: Opacity(
                      opacity: Curves.easeOut.transform(t),
                      child: Transform.translate(
                        offset: Offset(-24 * (1 - t), 0),
                        child: FrostedGlass(
                          child: BackdropGroup(
                            child: _DrawerPanel(
                              key: _recents,
                              onOpen: _push,
                              onMain: _selectMain,
                              onChat: _openChat,
                              onTab: (i) {
                                _select(i);
                                _close();
                              },
                              onClose: _close,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Transform.translate(
                  offset: Offset(width * t, 0),
                  child: Transform.scale(
                    scale: 1 - 0.04 * t,
                    alignment: Alignment.centerLeft,
                    // The page's corners, outside its rounded shape, painted over in the
                    // drawer's grey: iOS does not clip everything a page draws (a blur, a
                    // web view's surroundings) to a rounded shape, and what escapes would
                    // show past the corner as a pale square.
                    child: CustomPaint(
                      foregroundPainter: t > 0
                          ? _Corners(radius: Radii.screen * t, color: p.drawer)
                          : null,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Radii.screen * t),
                        child: DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(Radii.screen * t),
                            border: t == 0
                                ? null
                                : Border.all(color: p.lineStrong.withValues(alpha: t)),
                          ),
                          // Aside for the drawer, the page's edges keep their tint only.
                          // The page and the drawer each share their own copy of what
                          // is behind their glass, so neither reads the other's.
                          child: BackdropGroup(
                            child: EdgeBlurPause(
                              // Only while it moves; held aside it keeps its blur.
                              paused: _dragging || _drawer.isAnimating,
                              corner: Radii.screen * t,
                              child: Stack(
                                children: [
                                  // A swipe right anywhere opens the drawer, as a swipe
                                  // back would go back a page.
                                  RawGestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    gestures: {
                                      RightwardDragRecognizer:
                                          GestureRecognizerFactoryWithHandlers<
                                            RightwardDragRecognizer
                                          >(
                                            () => RightwardDragRecognizer(debugOwner: this),
                                            (r) => r
                                              ..onUpdate = ((d) => _drag(d, width))
                                              ..onEnd = ((d) => _release(d, width)),
                                          ),
                                    },
                                    child: ColoredBox(
                                      color: p.bg,
                                      child: IndexedStack(
                                        index: _tab,
                                        sizing: StackFit.expand,
                                        children: [
                                          for (final (i, page) in pages.indexed)
                                            TickerMode(enabled: i == _tab, child: page),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: AnimatedSlide(
                                      offset: keyboard ? const Offset(0, 1.4) : Offset.zero,
                                      duration: Motion.base,
                                      curve: Motion.ease,
                                      child: _TabBar(selected: _tab, onSelect: _select),
                                    ),
                                  ),
                                  // While the drawer is open the page is a target to close it.
                                  if (t > 0)
                                    Positioned.fill(
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: _close,
                                        onHorizontalDragUpdate: (d) => _drag(d, width),
                                        onHorizontalDragEnd: (d) => _release(d, width),
                                        // No dimming: the page stays as it is, only aside.
                                        child: const SizedBox.expand(),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The selected main agent's conversation, the first page: the person's first main
/// agent until they pick another in the drawer, found (or made) on the server first.
class _MainChat extends StatefulWidget {
  const _MainChat({
    required this.selected,
    required this.chat,
    required this.onMenu,
    required this.bottomInset,
    required this.onShown,
  });
  final String? selected;

  /// Which chat of the agent's: a new number opens its current one afresh.
  final int chat;
  final VoidCallback onMenu;
  final double bottomInset;

  /// Which main agent is on screen, so the drawer can mark it.
  final ValueChanged<Bot> onShown;

  @override
  State<_MainChat> createState() => _MainChatState();
}

class _MainChatState extends State<_MainChat> {
  Bot? _bot;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(_MainChat old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) _load();
  }

  Future<void> _load() async {
    final api = SessionScope.read(context).api;
    try {
      final want = widget.selected;
      Bot bot;
      try {
        bot = want == null ? await api.mainBot() : await api.getBot(want);
      } on ApiError catch (e) {
        // The remembered agent is gone: back to the person's first.
        if (e.status != 404 || want == null) rethrow;
        bot = await api.mainBot();
        if (mounted) unawaited(SessionScope.read(context).setMainAgent(null));
      }
      if (!mounted) return;
      setState(() => _bot = bot);
      widget.onShown(bot);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bot = _bot;
    if (bot != null) {
      return ChatScreen(
        key: ValueKey('${bot.id}/${widget.chat}'),
        bot: bot,
        onMenu: widget.onMenu,
        bottomInset: widget.bottomInset,
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: GlassButton(icon: Ic.menu, tooltip: 'Menu', onPressed: widget.onMenu),
            ),
            Center(
              child: _error == null
                  ? const CircularProgressIndicator.adaptive()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 12,
                        children: [
                          Notice(_error!),
                          PillButton(
                            label: 'Try again',
                            kind: ButtonKind.secondary,
                            expand: false,
                            onPressed: () {
                              setState(() => _error = null);
                              _load();
                            },
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The tab bar: the tabs' icons across the foot of the screen, on the page itself, and
/// the selected one under a drop of liquid glass, as iOS 26 draws it. The
/// drop is a thing you can hold: pressed, it swells into a clear lens; slid, it follows
/// the finger from tab to tab, stretching with its speed and ticking as it crosses
/// each one; let go, it springs onto the nearest tab and picks it.
class _TabBar extends StatefulWidget {
  const _TabBar({required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;

  static const tabs = [
    (Ic.chat, 'Chat'),
    (Ic.projects, 'Projects'),
    (Ic.files, 'Files'),
    (Ic.bots, 'Agents'),
  ];

  @override
  State<_TabBar> createState() => _TabBarState();
}

class _TabBarState extends State<_TabBar> with SingleTickerProviderStateMixin {
  /// Where the drop's centre is, in tabs: 0 on the first, 1.5 between the second and
  /// third. Driven by springs, so its velocity is the drop's speed — what stretches it.
  late final _x = AnimationController.unbounded(vsync: this, value: widget.selected.toDouble());

  /// The finger is on the bar: the drop is a lens.
  bool _held = false;

  /// The finger's speed, for a flick.
  VelocityTracker? _tracker;

  /// Where the finger is, in tabs, while it slides: what the drop chases, and where it
  /// lands — the drop itself lags a little behind.
  double _finger = 0;

  /// The tab under the drop, for the tick as it crosses into another.
  late int _under = widget.selected;

  /// A drop that settles onto a tab: weighty, a little overshoot, as iOS's.
  static const _settle = SpringDescription(mass: 1, stiffness: 420, damping: 30);

  /// A drop going to where the finger came down: a quick glide, not a jump.
  static const _reach = SpringDescription(mass: 1, stiffness: 700, damping: 46);

  /// A drop that chases the finger: quick, barely lagging.
  static const _chase = SpringDescription(mass: 1, stiffness: 1400, damping: 70);

  int get _last => _TabBar.tabs.length - 1;

  @override
  void initState() {
    super.initState();
    _x.addListener(_crossed);
  }

  @override
  void didUpdateWidget(_TabBar old) {
    super.didUpdateWidget(old);
    // Picked elsewhere — the drawer — the drop goes there by itself.
    if (old.selected != widget.selected && !_held) _springTo(widget.selected.toDouble());
  }

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  void _crossed() {
    final under = _x.value.round().clamp(0, _last);
    if (under == _under) return;
    _under = under;
    if (_held) HapticFeedback.selectionClick();
  }

  void _springTo(double target, {SpringDescription spring = _settle, double? velocity}) {
    if (Motion.reduced(context)) {
      _x.value = target;
      return;
    }
    _x.animateWith(SpringSimulation(spring, _x.value, target, velocity ?? _x.velocity));
  }

  /// The tab at a point across the bar, in tabs, unrounded.
  double _at(double dx, double slot) => (dx / slot - 0.5).clamp(0, _last.toDouble());

  void _release(int tab, {double velocity = 0}) {
    setState(() => _held = false);
    _springTo(tab.toDouble(), velocity: velocity);
    widget.onSelect(tab);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = p.brightness == Brightness.dark;
    final reduced = Motion.reduced(context);
    const drop = Size(64, 40);
    const inset = 5.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(28, 0, 28, _AppShellState.footOf(context)),
      child: SizedBox(
        height: _AppShellState.bar + 4,
        child: LayoutBuilder(
          builder: (context, box) {
            final slot = (box.maxWidth - inset * 2) / _TabBar.tabs.length;
            // Raw touches, not a drag gesture: a drag is only recognised once the
            // finger has moved a way, and the drop would sit still until then and
            // jump. From the first touch the drop glides to the finger and follows it.
            double finger(PointerEvent e) => _at(e.localPosition.dx - inset, slot);
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                _tracker = VelocityTracker.withKind(e.kind)
                  ..addPosition(e.timeStamp, e.localPosition);
                setState(() => _held = true);
                _finger = finger(e);
                _springTo(_finger, spring: _reach);
              },
              onPointerMove: (e) {
                _tracker?.addPosition(e.timeStamp, e.localPosition);
                _finger = finger(e);
                _springTo(_finger, spring: _chase);
              },
              onPointerUp: (e) {
                // A flick carries on a little past where the finger left it.
                final v = (_tracker?.getVelocity().pixelsPerSecond.dx ?? 0) / slot;
                _tracker = null;
                _release((_finger + v * 0.08).round().clamp(0, _last), velocity: v);
              },
              onPointerCancel: (_) {
                _tracker = null;
                _release(widget.selected);
              },
              child: AnimatedBuilder(
                animation: _x,
                builder: (context, _) {
                  final x = _x.value;
                  // Stretched along its path by its speed, squashed across it; a
                  // little, so it reads as liquid rather than rubber.
                  final stretch = reduced ? 0.0 : (_x.velocity * slot * 0.018).clamp(-16.0, 16.0);
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: inset + x * slot + (slot - drop.width) / 2,
                        top: (_AppShellState.bar + 4 - drop.height) / 2,
                        width: drop.width,
                        height: drop.height,
                        child: AnimatedScale(
                          scale: _held ? 1.22 : 1,
                          duration: reduced ? Duration.zero : Motion.base,
                          curve: Motion.spring,
                          child: RawLiquidStretch(
                            stretchPixels: Offset(stretch, 0),
                            // Held, the drop clears into a lens over the icons.
                            child: Glass(
                              tint: _held
                                  ? Colors.white.withValues(alpha: dark ? 0.04 : 0.10)
                                  : dark
                                  ? Colors.white.withValues(alpha: 0.12)
                                  : Colors.black.withValues(alpha: 0.06),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: inset),
                        child: Row(
                          children: [
                            for (final (i, (icon, label)) in _TabBar.tabs.indexed)
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  selected: i == widget.selected,
                                  label: label,
                                  excludeSemantics: true,
                                  onTap: () => _release(i),
                                  child: Tooltip(
                                    message: label,
                                    child: _TabIcon(
                                      icon: icon,
                                      // Lit by how near the drop is: an icon brightens
                                      // as the drop slides onto it.
                                      lit: (1 - (x - i).abs()).clamp(0.0, 1.0),
                                      held: _held && (x - i).abs() < 0.5,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _TabIcon extends StatelessWidget {
  const _TabIcon({required this.icon, required this.lit, required this.held});
  final IconData icon;

  /// 0 for a tab the drop is away from, 1 for the one it is on.
  final double lit;

  /// Under a held drop: magnified, as through a lens.
  final bool held;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      height: _AppShellState.bar + 4,
      child: Center(
        child: AnimatedScale(
          scale: held ? 1.16 : 1,
          duration: Motion.base,
          curve: Motion.spring,
          child: Icon(icon, size: 24, color: Color.lerp(p.textFaint, p.text, lit)),
        ),
      ),
    );
  }
}

/// A main agent's conversation in the drawer's lists.
typedef _Recent = ({
  String id,
  String title,
  bool working,
  bool unread,
  bool pinned,
  DateTime at,
  Bot main,
});

/// As Claude's sidebar: pinned projects, and the main agents' conversations — only
/// theirs; a project agent's conversation is in its project — with the one on the Chat
/// tab marked. At the foot your account, a search and a new conversation.
class _DrawerPanel extends StatefulWidget {
  const _DrawerPanel({
    super.key,
    required this.onOpen,
    required this.onMain,
    required this.onChat,
    required this.onTab,
    required this.onClose,
  });
  final Future<void> Function(Widget screen) onOpen;

  /// A main agent was picked: the Chat tab talks to it.
  final ValueChanged<Bot> onMain;

  /// One of the main agent's chats was picked (null: a new chat).
  final Future<void> Function(String botId, String? conversation) onChat;
  final ValueChanged<int> onTab;
  final VoidCallback onClose;

  @override
  State<_DrawerPanel> createState() => _DrawerPanelState();
}

class _DrawerPanelState extends State<_DrawerPanel> {
  List<_Recent> _recents = const [];
  List<Project> _pinnedProjects = const [];
  List<Bot> _bots = const [];

  /// The main agent on the Chat tab, and its chats with the person — the only
  /// history the sidebar shows.
  String? _shown;
  List<ChatSummary> _chats = const [];

  void shown(String id) {
    if (_shown == id || !mounted) return;
    setState(() {
      _shown = id;
      _chats = const [];
    });
    unawaited(load());
  }

  bool _pinnedOpen = true;
  bool _more = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  Future<void> load() async {
    final api = SessionScope.read(context).api;
    try {
      final (bots, mains, projects) = await (
        api.listBots(),
        api.listBots(level: 'main'),
        api.listProjects(),
      ).wait;
      final shown = _shown;
      final history = shown == null ? null : await api.conversations(shown);
      if (!mounted) return;
      setState(() {
        if (history != null && shown == _shown) _chats = history.chats;
        _bots = bots;
        _pinnedProjects = projects.where((p) => p.pinned).toList();
        // Only the main agents' history: a helper of one is reached through its lead.
        _recents = [
          for (final b in mains.where((b) => !b.hidden && b.parentBotId == null))
            (
              id: b.id,
              title: b.name,
              working: b.working,
              unread: b.unread || b.needsAttention,
              pinned: b.pinned,
              at: b.lastMessage?.createdAt ?? b.updatedAt,
              main: b,
            ),
        ]..sort((a, b) => b.at.compareTo(a.at));
      });
    } on ParallelWaitError<dynamic, dynamic> {
      // The drawer keeps what it last showed; the pages say the server is away.
    } on ApiError {
      // As above.
    }
  }

  Future<void> _compose() async {
    final choice = await showActions<String>(
      context,
      title: 'New',
      actions: [
        if (_shown != null) const SheetAction('chat', 'New chat', Ic.newChat),
        const SheetAction('bot', 'New main agent', Ic.bots),
        const SheetAction('project', 'New project', Ic.projects),
        const SheetAction('group', 'New group chat', Ic.forumOutlined),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'chat') return widget.onChat(_shown!, null);
    if (choice == 'bot') {
      // A new bot rises as a sheet; once made, its chat opens.
      widget.onClose();
      final bot = await NewBotScreen.show(context);
      if (bot != null && mounted) widget.onMain(bot);
      unawaited(load());
      return;
    }
    if (choice == 'project') {
      // A new project rises as a sheet; once made, it opens.
      widget.onClose();
      final made = await EditProjectScreen.show(context);
      if (made != null && mounted) await widget.onOpen(ProjectScreen(project: made));
      unawaited(load());
      return;
    }
    await widget.onOpen(switch (choice) {
      _ => NewGroupScreen(bots: _bots),
    });
    unawaited(load());
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final session = SessionScope.of(context);
    final q = _query.trim().toLowerCase();
    final recents = [
      for (final r in _recents)
        if (q.isEmpty || r.title.toLowerCase().contains(q)) r,
    ];
    final pinnedBots = _recents.where((r) => r.pinned).toList();
    final chats = [
      for (final c in _chats)
        if (q.isEmpty || c.title.toLowerCase().contains(q)) c,
    ];
    final shown = _more || q.isNotEmpty ? recents : recents.take(9).toList();

    return ColoredBox(
      color: p.drawer,
      child: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            // One blur, under the name and the close button, which stay put while the list
            // scrolls up beneath them.
            SoftEdges(
              topClear: 60,
              topFade: 20,
              bottom: false,
              color: p.drawer,
              child: ListView(
                padding: EdgeInsets.only(
                  top: 64,
                  bottom: MediaQuery.paddingOf(context).bottom + 96,
                ),
                children: [
                  for (final (i, (icon, label)) in const [
                    (Ic.chat, 'Chat'),
                    (Ic.projects, 'Projects'),
                    (Ic.files, 'Files'),
                    (Ic.bots, 'Agents'),
                  ].indexed)
                    _DrawerRow(icon: icon, title: label, onTap: () => widget.onTab(i)),
                  _DrawerRow(
                    icon: Ic.notificationsOutlined,
                    title: 'Inbox',
                    onTap: () => widget.onOpen(const InboxScreen()),
                  ),
                  _DrawerRow(
                    icon: Ic.swapHoriz,
                    title: 'Agents at work',
                    onTap: () => widget.onOpen(const AgentsAtWorkScreen()),
                  ),
                  _DrawerRow(
                    icon: Ic.calendar,
                    title: 'Calendar',
                    onTap: () => widget.onOpen(const CalendarScreen()),
                  ),
                  _DrawerRow(
                    icon: Ic.apps,
                    title: 'Apps',
                    onTap: () => widget.onOpen(const AppsScreen()),
                  ),
                  if (q.isEmpty && (_pinnedProjects.isNotEmpty || pinnedBots.isNotEmpty)) ...[
                    _DrawerHeading(
                      'Pinned',
                      open: _pinnedOpen,
                      onTap: () => setState(() => _pinnedOpen = !_pinnedOpen),
                    ),
                    AnimatedSize(
                      duration: Motion.base,
                      curve: Motion.ease,
                      alignment: Alignment.topCenter,
                      child: _pinnedOpen
                          ? Column(
                              children: [
                                for (final project in _pinnedProjects)
                                  _DrawerRow(
                                    icon: Ic.projects,
                                    title: project.name,
                                    onTap: () => widget.onOpen(ProjectScreen(project: project)),
                                  ),
                                for (final r in pinnedBots)
                                  _DrawerRow(
                                    icon: Ic.chatBubbleOutline,
                                    title: r.title,
                                    working: r.working,
                                    unread: r.unread,
                                    selected: r.id == _shown,
                                    onTap: () => widget.onMain(r.main),
                                  ),
                              ],
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                  ],
                  _DrawerHeading(q.isEmpty ? 'Main agents' : 'Matching'),
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
                      child: Text(
                        q.isEmpty ? 'Nothing yet.' : 'Nothing matches “$_query”.',
                        style: TextStyle(color: p.textFaint, fontSize: 15),
                      ),
                    ),
                  for (final r in shown)
                    _DrawerRow(
                      title: r.title,
                      working: r.working,
                      unread: r.unread,
                      selected: r.id == _shown,
                      onTap: () => widget.onMain(r.main),
                    ),
                  if (!_more && q.isEmpty && recents.length > shown.length)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => setState(() => _more = true),
                          style: TextButton.styleFrom(foregroundColor: p.textFaint),
                          child: const Text('Show more'),
                        ),
                      ),
                    ),
                  if (_shown != null && (q.isEmpty || chats.isNotEmpty)) ...[
                    _DrawerHeading(q.isEmpty ? 'Chats' : 'Matching chats'),
                    if (q.isEmpty)
                      _DrawerRow(
                        icon: Ic.newChat,
                        title: 'New chat',
                        onTap: () => widget.onChat(_shown!, null),
                      ),
                    for (final c in chats)
                      _DrawerRow(
                        title: c.title,
                        selected: c.current,
                        onTap: () => widget.onChat(_shown!, c.id),
                      ),
                  ],
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 14, 14, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Orgbots',
                        style: TextStyle(
                          color: p.text,
                          fontSize: 28,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.6,
                        ),
                      ),
                    ),
                    GlassButton(
                      icon: Ic.close,
                      tooltip: 'Close',
                      size: 40,
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
            // The foot: the account, a search over the drawer, and a new conversation.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Row(
                    spacing: 10,
                    children: [
                      GlassButton(
                        icon: Ic.settingsOutlined,
                        tooltip: 'Settings',
                        size: 46,
                        onPressed: () {
                          widget.onClose();
                          SettingsScreen.show(context);
                        },
                        child: session.me == null
                            ? null
                            : Text(
                                session.me!.initial,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                      Expanded(
                        child: Glass(
                          refract: false,
                          child: TextField(
                            onChanged: (v) => setState(() => _query = v),
                            textInputAction: TextInputAction.search,
                            style: TextStyle(color: p.text, fontSize: 16),
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              hintText: 'Search',
                              hintStyle: TextStyle(color: p.textFaint, fontSize: 16),
                              contentPadding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                            ),
                          ),
                        ),
                      ),
                      Tooltip(
                        message: 'New',
                        child: Pressable(
                          scale: 0.88,
                          child: Material(
                            color: p.accent,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () {
                                tap();
                                _compose();
                              },
                              child: SizedBox.square(
                                dimension: 48,
                                child: Icon(Ic.newChat, size: 21, color: p.onAccent),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerHeading extends StatelessWidget {
  const _DrawerHeading(this.text, {this.open, this.onTap});
  final String text;
  final bool? open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 22, 18, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: p.textFaint, fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
            if (open != null)
              AnimatedRotation(
                turns: open! ? 0 : 0.5,
                duration: Motion.base,
                curve: Motion.ease,
                child: Icon(Ic.expandLess, size: 18, color: p.textFaint),
              ),
          ],
        ),
      ),
    );
  }
}

class _DrawerRow extends StatelessWidget {
  const _DrawerRow({
    required this.title,
    required this.onTap,
    this.icon,
    this.working = false,
    this.unread = false,
    this.selected = false,
  });
  final String title;
  final VoidCallback onTap;
  final IconData? icon;
  final bool working;
  final bool unread;

  /// The conversation on the Chat tab: tinted, as Claude's sidebar marks the open one.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: () {
        tap();
        onTap();
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        color: selected ? p.text.withValues(alpha: 0.07) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 10, 18, 10),
          child: Row(
            spacing: 14,
            children: [
              if (icon != null) Icon(icon, size: 21, color: p.text),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 17,
                    fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              if (working)
                SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: p.textDim),
                )
              else if (unread)
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The corners outside a rounded rectangle, filled: what lies past the page's shape.
class _Corners extends CustomPainter {
  const _Corners({required this.radius, required this.color});
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(rect.inflate(1)),
      Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius))),
    );
    canvas.drawPath(outside, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Corners old) => old.radius != radius || old.color != color;
}
