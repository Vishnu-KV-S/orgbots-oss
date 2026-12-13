import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/snapshots.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/page.dart';
import 'chat.dart';
import 'group_chat.dart';
import 'new_bot.dart';
import 'new_group.dart';
import 'settings.dart';

/// Agents: the main agents — the ones above every project, that understand the whole of
/// the work — most recent first, the ones waiting on you on top, and under them any
/// agent not in a project yet. A project's own agents live in that project
/// (`ProjectScreen`). A tab over, the group chats. Refreshed
/// while it is on screen and the app is in front, so "working", unread and "waiting
/// for you" stay live. A search also looks through every conversation on the server.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onMenu, this.bottomInset = 0});

  /// In the app's frame: the leading button opens the drawer. Without it the page
  /// stands alone and leads with Settings.
  final VoidCallback? onMenu;

  /// Room left at the foot for the tab bar.
  final double bottomInset;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  List<Bot>? _bots;
  List<Group>? _groups;
  String? _error;
  String _query = '';
  Timer? _timer;
  int _tab = 0;

  /// What the server found in the conversations for [_query], after a pause in typing.
  SearchResult? _found;
  Timer? _searchTimer;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // After the first frame: `_load` asks whether this route is in front.
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
      _start();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _searchTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    // Only the screen in front polls.
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    try {
      // Every level: a group or a search may take in a project's agents too.
      final bots = await _api.listBots(level: 'all');
      if (mounted) {
        setState(() {
          _bots = bots;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    try {
      final groups = await _api.listGroups();
      if (mounted) setState(() => _groups = groups);
    } on ApiError {
      // The bots' error already says the server is unreachable.
    }
  }

  void _search(String query) {
    setState(() {
      _query = query;
      if (query.trim().length < 2) _found = null;
    });
    _searchTimer?.cancel();
    if (query.trim().length < 2) return;
    _searchTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final found = await _api.search(query.trim());
        if (mounted && _query == query) setState(() => _found = found);
      } on ApiError {
        // The local matches still show.
      }
    });
  }

  List<Group> get _visibleGroups {
    final q = _query.trim().toLowerCase();
    final list = (_groups ?? []).where((g) {
      if (q.isEmpty) return true;
      return g.name.toLowerCase().contains(q) ||
          g.members.any((m) => m.name.toLowerCase().contains(q));
    }).toList();
    list.sort((a, b) => b.lastActive.compareTo(a.lastActive));
    return list;
  }

  Future<void> _openGroup(Group group) => _open(GroupChatScreen(group: group, bots: _bots ?? []));

  Future<void> _newGroup() async {
    final group = await Navigator.of(context)
        .push<Group>(MaterialPageRoute(builder: (_) => NewGroupScreen(bots: _bots ?? [])));
    await _load();
    if (group != null && mounted) await _openGroup(group);
  }

  Future<void> _groupOptions(Group group) async {
    final choice = await showActions<String>(
      context,
      title: group.name,
      actions: const [
        SheetAction('rename', 'Rename', Ic.editOutlined),
        SheetAction('members', 'Edit members', Ic.groupAddOutlined),
        SheetAction('delete', 'Delete', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted) return;
    try {
      if (choice == 'rename') {
        final name = await showGlassDialog<String>(
          context: context,
          builder: (context) => _RenameDialog(name: group.name),
        );
        if (name == null || name.trim().isEmpty) return;
        await _api.updateGroup(group.id, {'name': name.trim()});
      } else if (choice == 'members') {
        await Navigator.of(context).push<Group>(
          MaterialPageRoute(
            builder: (_) => NewGroupScreen(bots: _bots ?? [], group: group),
          ),
        );
      } else if (choice == 'delete') {
        final sure = await confirm(
          context,
          title: 'Delete ${group.name}?',
          message: 'The group’s conversation goes with it. The agents stay.',
          action: 'Delete',
        );
        if (!sure) return;
        await _api.deleteGroup(group.id);
      } else {
        return;
      }
      await _load();
    } on ApiError catch (e) {
      _toast('Couldn’t change: ${e.message}');
    }
  }

  List<Bot> get _visible {
    final q = _query.trim().toLowerCase();
    final list = (_bots ?? []).where((b) {
      if (b.hidden || b.level == 'project') return false;
      if (q.isEmpty) return true;
      return b.name.toLowerCase().contains(q) ||
          b.label.toLowerCase().contains(q) ||
          (b.lastMessage?.content ?? '').toLowerCase().contains(q);
    }).toList();
    list.sort((a, b) {
      if (a.needsAttention != b.needsAttention) {
        return a.needsAttention ? -1 : 1;
      }
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.lastActive.compareTo(a.lastActive);
    });
    return list;
  }

  /// A new bot rises as a sheet; once made, its chat opens.
  Future<void> _newBot() async {
    tap();
    final bot = await NewBotScreen.show(context);
    await _load();
    if (bot != null && mounted) await _open(ChatScreen(bot: bot));
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    await _load();
  }

  Future<void> _options(Bot bot) async {
    final choice = await showActions<String>(
      context,
      title: bot.name,
      actions: [
        SheetAction(
          'pin',
          bot.pinned ? 'Unpin' : 'Pin to top',
          bot.pinned ? Ic.pushPinOutlined : Ic.pushPin,
        ),
        const SheetAction('delete', 'Delete', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted) return;
    if (choice == 'pin') {
      setState(
        () => _bots = [for (final b in _bots!) b.id == bot.id ? b.copyWith(pinned: !b.pinned) : b],
      );
      try {
        await _api.updateBot(bot.id, {'pinned': !bot.pinned});
      } on ApiError catch (e) {
        _toast('Couldn’t change: ${e.message}');
      }
    } else if (choice == 'delete') {
      final sure = await confirm(
        context,
        title: 'Delete ${bot.name}?',
        message: 'Its conversation, memory and routines go with it. Helpers move up a level.',
        action: 'Delete',
      );
      if (!sure) return;
      try {
        await _api.deleteBot(bot.id);
        await _load();
      } on ApiError catch (e) {
        _toast('Couldn’t delete: ${e.message}');
      }
    }
  }

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final session = SessionScope.of(context);
    final bots = _bots;
    final names = {for (final b in bots ?? <Bot>[]) b.id: b.name};
    final visible = _visible;

    final List<Widget> content;
    if (bots == null) {
      content = [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: _error == null
                ? const CircularProgressIndicator.adaptive()
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 10,
                      children: [
                        Notice(_error!),
                        PillButton(
                          label: 'Try again',
                          kind: ButtonKind.secondary,
                          onPressed: _load,
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ];
    } else if (_tab == 1) {
      content = _groupList(p, 0);
    } else if (visible.isEmpty && (_found?.messages.isEmpty ?? true)) {
      content = [
        SliverToBoxAdapter(
          child: _query.isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 48),
                  child: Text(
                    'Nothing matches “$_query”.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.textFaint, fontSize: 16),
                  ),
                )
              : _EmptyState(onCreate: _newBot),
        ),
      ];
    } else {
      // Main agents first, then any not in a project; each under its own heading.
      final sections = [
        ('Main agents', visible.where((b) => b.isMain).toList()),
        ('Not in a project', visible.where((b) => !b.isMain).toList()),
      ];
      var n = 0;
      content = [
        SliverList.list(
          children: [
            for (final (title, list) in sections)
              if (list.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SectionLabel(title),
                ),
                for (final (i, bot) in list.indexed)
                  RiseIn(
                    key: ValueKey(bot.id),
                    delay: Duration(milliseconds: 18 * (n < 12 ? n++ : 12)),
                    child: _BotRow(
                      bot: bot,
                      parent: bot.parentBotId == null ? null : names[bot.parentBotId],
                      divider: i > 0,
                      onTap: () {
                        tap();
                        _open(ChatScreen(bot: bot));
                      },
                      onLongPress: () => _options(bot),
                    ),
                  ),
              ],
            ..._foundRows,
          ],
        ),
      ];
    }

    final page = ShellPage(
      title: 'Agents',
      onMenu: widget.onMenu,
      bottomInset: widget.bottomInset,
      onRefresh: _load,
      actions: [
        if (widget.onMenu == null)
          GlassButton(
            icon: Ic.settingsOutlined,
            tooltip: 'Settings',
            onPressed: () => SettingsScreen.show(context),
            child: session.me == null
                ? null
                : Text(
                    session.me!.initial,
                    style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 16),
                  ),
          ),
        GlassButton(
          icon: Ic.editSquare,
          tooltip: _tab == 1 ? 'New group' : 'New main agent',
          onPressed: _tab == 1 ? _newGroup : _newBot,
        ),
      ],
      header: Column(
        spacing: 12,
        children: [
          GlassField(
            child: TextField(
              onChanged: _search,
              textInputAction: TextInputAction.search,
              style: TextStyle(color: p.text, fontSize: 16),
              decoration:
                  fieldDecoration(
                    context,
                    hint: _tab == 0 ? 'Search agents and messages' : 'Search groups',
                    pill: true,
                  ).copyWith(
                    prefixIcon: Icon(Ic.search, color: p.textFaint, size: 19),
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  ),
            ),
          ),
          Segments(
            labels: const ['Agents', 'Groups'],
            dots: [false, (_groups ?? []).any((g) => g.unread)],
            selected: _tab,
            onChanged: (i) => setState(() => _tab = i),
          ),
          if (session.status == Status.offline)
            Column(
              spacing: 8,
              children: [
                const Notice('Can’t reach your server right now.'),
                PillButton(
                  label: 'Try again',
                  kind: ButtonKind.secondary,
                  onPressed: () async {
                    await session.refresh();
                    await _load();
                  },
                ),
              ],
            )
          else if (_error != null && bots != null)
            Notice(_error!),
        ],
      ),
      slivers: content,
    );
    return widget.onMenu == null ? Scaffold(body: page) : page;
  }

  /// "In messages": what the server found in every conversation, under the bots
  /// that matched by name.
  List<Widget> get _foundRows {
    final found = _found?.messages ?? const [];
    if (found.isEmpty) return const [];
    final p = Palette.of(context);
    final byId = {for (final b in _bots ?? <Bot>[]) b.id: b};
    return [
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: SectionLabel('In messages'),
      ),
      for (final hit in found.take(20))
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          leading: Icon(Ic.chatBubbleOutlineRounded, color: p.textFaint),
          title: Text(
            hit.botName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            '${hit.message.role == 'user' ? 'You: ' : ''}${preview(hit.message.content)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textDim),
          ),
          trailing: Text(
            timeAgo(hit.message.createdAt),
            style: TextStyle(color: p.textFaint, fontSize: 13),
          ),
          onTap: () {
            final bot = byId[hit.botId];
            if (bot == null) return;
            tap();
            _open(ChatScreen(bot: bot));
          },
        ),
    ];
  }

  List<Widget> _groupList(Palette p, double side) {
    final groups = _visibleGroups;
    final byId = {for (final b in _bots ?? <Bot>[]) b.id: b};
    if (groups.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side + 32, 48, side + 32, 32),
          sliver: SliverToBoxAdapter(
            child: RiseIn(
              child: Column(
                spacing: 14,
                children: [
                  Text(
                    _query.isNotEmpty ? 'Nothing matches “$_query”.' : 'No group chats yet',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  if (_query.isEmpty) ...[
                    Text(
                      'Put two to six agents in one conversation and hand each its part with @.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textDim, fontSize: 16, height: 1.45),
                    ),
                    if ((_bots ?? []).length >= 2)
                      PillButton(label: 'Start a group', icon: Ic.add, onPressed: _newGroup),
                  ],
                ],
              ),
            ),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: side),
        sliver: SliverList.builder(
          itemCount: groups.length,
          itemBuilder: (context, i) => RiseIn(
            key: ValueKey(groups[i].id),
            delay: Duration(milliseconds: 18 * (i < 12 ? i : 12)),
            child: _GroupRow(
              group: groups[i],
              looks: {for (final m in groups[i].members) m.id: byId[m.id]?.appearance ?? const {}},
              divider: i > 0,
              onTap: () {
                tap();
                _openGroup(groups[i]);
              },
              onLongPress: () => _groupOptions(groups[i]),
            ),
          ),
        ),
      ),
    ];
  }
}

/// A row of two or more choices, one selected: a capsule with a thumb that slides,
/// on a spring, to the choice. On [glass] (the tab bar) the thumb is a brighter drop
/// of glass, with an icon over each label.
class Segments extends StatelessWidget {
  const Segments({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
    this.dots,
    this.icons,
    this.glass = false,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;

  /// A small dot after a label: something unread there.
  final List<bool>? dots;
  final List<IconData>? icons;
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = p.brightness == Brightness.dark;
    final reduced = Motion.reduced(context);
    final thumb = glass
        ? (dark ? Colors.white.withValues(alpha: 0.14) : Colors.black.withValues(alpha: 0.07))
        : p.bg;
    final segments = Row(
      children: [
        for (final (i, label) in labels.indexed)
          Expanded(
            child: Semantics(
              selected: i == selected,
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (i == selected) return;
                  tap();
                  onChanged(i);
                },
                child: Pressable(
                  scale: 0.94,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: icons == null ? 48 : 52),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: _segment(context, i, label),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return Container(
      padding: glass ? EdgeInsets.zero : const EdgeInsets.all(3),
      decoration: glass
          ? null
          : BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.pill)),
      child: Stack(
        children: [
          // The thumb, under the labels, sized to one segment.
          Positioned.fill(
            child: AnimatedAlign(
              alignment: Alignment(
                labels.length == 1 ? 0 : -1 + 2 * selected / (labels.length - 1),
                0,
              ),
              duration: reduced ? Duration.zero : const Duration(milliseconds: 520),
              curve: Motion.spring,
              child: FractionallySizedBox(
                widthFactor: 1 / labels.length,
                heightFactor: 1,
                // A drop of liquid glass that slides between the segments.
                child: Glass(tint: thumb, refract: false, child: const SizedBox.expand()),
              ),
            ),
          ),
          segments,
        ],
      ),
    );
  }

  Widget _segment(BuildContext context, int i, String label) {
    final p = Palette.of(context);
    final on = i == selected;
    final color = on ? p.text : p.textDim;
    final dot = dots != null && i < dots!.length && dots![i];
    final text = AnimatedDefaultTextStyle(
      duration: Motion.fast,
      style: Theme.of(context).textTheme.labelMedium!.copyWith(
        color: color,
        fontSize: icons == null ? 14.5 : 11.5,
        fontWeight: on ? FontWeight.w600 : FontWeight.w500,
        letterSpacing: -0.1,
      ),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    if (icons == null) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 6,
        children: [
          Flexible(child: text),
          if (dot)
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
            ),
        ],
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      spacing: 1,
      children: [
        Badge(
          isLabelVisible: dot,
          smallSize: 7,
          backgroundColor: p.text,
          child: Icon(icons![i], size: 22, color: color),
        ),
        text,
      ],
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({
    required this.group,
    required this.looks,
    required this.onTap,
    required this.onLongPress,
    this.divider = false,
  });
  final Group group;
  final Map<String, Json> looks;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// A hairline above, inset past the faces, between this row and the one before.
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final last = group.lastMessage;
    final working = [
      for (final m in group.members)
        if (m.working) m.name,
    ];
    final subtitle = working.isNotEmpty
        ? '${working.first}${working.length > 1 ? ' and ${working.length - 1} more' : ''} working…'
        : last != null
        ? '${last.authorKind == 'person' ? 'You' : last.authorName}: ${preview(last.content)}'
        : group.members.map((m) => m.name).join(', ');
    final faces = group.members.take(3).toList();
    return InkWell(
      onTap: onTap,
      onLongPress: () {
        HapticFeedback.mediumImpact();
        onLongPress();
      },
      child: _RowFrame(
        divider: divider,
        child: Row(
          children: [
            // The members' heads, overlapping, in a 56-point square like a bot's.
            SizedBox.square(
              dimension: 56,
              child: Stack(
                children: [
                  for (final (i, m) in faces.indexed)
                    Positioned(
                      left: faces.length == 1 ? 8 : i * (56 - 34) / (faces.length - 1),
                      top: i.isEven ? 4 : 18,
                      child: BotAvatar(
                        botId: m.id,
                        appearance: looks[m.id] ?? const {},
                        mood: m.working ? 'thinking' : 'idle',
                        working: m.working,
                        size: 34,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Row(
                    spacing: 6,
                    children: [
                      Expanded(
                        child: Text(
                          group.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 16,
                            fontWeight: group.unread ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        timeAgo(group.lastActive),
                        style: TextStyle(color: p.textFaint, fontSize: 13),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: group.unread ? p.text : p.textDim, fontSize: 14),
                        ),
                      ),
                      if (group.unread)
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A row's padding, and the hairline between it and the row above, inset past the
/// heads as in Messages.
class _RowFrame extends StatelessWidget {
  const _RowFrame({required this.divider, required this.child});
  final bool divider;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10), child: child),
      if (divider)
        Positioned(
          top: 0,
          left: 84,
          right: 0,
          child: Container(height: 0.5, color: Palette.of(context).lineStrong),
        ),
    ],
  );
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.name});
  final String name;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Rename group'),
    content: TextField(
      controller: _name,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      decoration: fieldDecoration(context),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: () => Navigator.pop(context, _name.text), child: const Text('Rename')),
    ],
  );
}

class _BotRow extends StatelessWidget {
  const _BotRow({
    required this.bot,
    required this.parent,
    required this.onTap,
    required this.onLongPress,
    this.divider = false,
  });
  final Bot bot;
  final String? parent;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// A hairline above, inset past the head, between this row and the one before.
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final last = bot.lastMessage;
    // One status: needs you › working for whom › working › queued › checks back.
    final subtitle = bot.statusLine != null
        ? bot.statusLine!
        : last != null
        ? '${last.role == 'user' ? 'You: ' : ''}${preview(last.content)}'
        : (bot.label.isNotEmpty
              ? bot.label
              : (bot.description.isNotEmpty ? bot.description : 'Say hello'));
    final emphasis = bot.needsAttention || bot.unread;
    return InkWell(
      onTap: onTap,
      onLongPress: () {
        HapticFeedback.mediumImpact();
        onLongPress();
      },
      child: _RowFrame(
        divider: divider,
        child: Row(
          children: [
            BotAvatar(
              botId: bot.id,
              appearance: bot.appearance,
              mood: moodOfBot(bot),
              size: 56,
              working: bot.working,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Row(
                    spacing: 6,
                    children: [
                      // The name gets all the room the time does not need; its icons
                      // follow it rather than drifting to the right edge.
                      Expanded(
                        child: Row(
                          spacing: 6,
                          children: [
                            Flexible(
                              child: Text(
                                bot.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 16,
                                  fontWeight: bot.unread ? FontWeight.w700 : FontWeight.w600,
                                ),
                              ),
                            ),
                            if (bot.pinned) Icon(Ic.pushPin, size: 13, color: p.textFaint),
                            if (bot.visibility == 'team')
                              Icon(Ic.group, size: 14, color: p.textFaint),
                          ],
                        ),
                      ),
                      if (last != null)
                        Text(
                          timeAgo(last.createdAt),
                          style: TextStyle(color: p.textFaint, fontSize: 13),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${parent != null ? '$parent’s helper · ' : ''}$subtitle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: emphasis ? p.text : p.textDim,
                            fontSize: 14,
                            fontWeight: bot.needsAttention ? FontWeight.w700 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (bot.needsAttention)
                        Container(
                          width: 20,
                          height: 20,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                          child: Text(
                            '!',
                            style: TextStyle(
                              color: p.onAccent,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        )
                      else if (bot.unread)
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onCreate});
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 64, 32, 32),
      child: Column(
        spacing: 14,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              BotAvatar(botId: 'sprout', appearance: presets['Sprout']!, size: 64),
              BotAvatar(botId: 'telly', appearance: presets['Telly']!, size: 96, mood: 'happy'),
              BotAvatar(botId: 'beacon', appearance: presets['Beacon']!, size: 64),
            ],
          ),
          Text(
            'Hire your first agent',
            style: TextStyle(color: p.text, fontSize: 24, fontWeight: FontWeight.w700),
          ),
          Text(
            'Each agent has its own browser on your server. Give it a job and it works on it, asking you before anything that matters.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textDim, fontSize: 16, height: 1.45),
          ),
          const SizedBox(height: 4),
          PillButton(label: 'Create an agent', icon: Ic.add, onPressed: onCreate),
        ],
      ),
    );
  }
}
