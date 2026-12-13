import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/bot_view.dart';
import '../bot3d/snapshots.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/rows.dart';
import 'billing.dart' show showPlanLimit;
import 'bot_brief.dart';
import 'bot_look.dart';
import 'chat.dart';
import 'files.dart';
import 'live_screen.dart';
import 'memory.dart';
import 'routines.dart';
import 'rules.dart';
import 'skills.dart';

/// Who a bot is and what it may do: the phone's version of the web's details pane.
/// Its robot head stands at the top, live — tap it and it reacts — and everything the
/// web lets you set up is one tap away: the brief, routines, memory, the team's files,
/// approvals, its look, who can use it.
class BotDetailsScreen extends StatefulWidget {
  const BotDetailsScreen({super.key, required this.bot, this.mood = 'idle'});
  final Bot bot;

  /// What the head is doing as the screen opens: the conversation's mood.
  final String mood;

  @override
  State<BotDetailsScreen> createState() => _BotDetailsScreenState();
}

class _BotDetailsScreenState extends State<BotDetailsScreen> {
  late Bot _bot = widget.bot;
  List<Bot> _team = const [];
  bool _busy = false;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final all = await _api.listBots();
      if (!mounted) return;
      setState(() {
        _bot = all.where((b) => b.id == _bot.id).firstOrNull ?? _bot;
        _team = all;
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    await _load();
  }

  Future<void> _patch(Json fields) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _api.updateBot(_bot.id, fields);
      await _load();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _editProfile() async {
    final saved = await showGlassSheet<Json>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ProfileSheet(bot: _bot),
    );
    if (saved != null) await _patch(saved);
  }

  /// Put this agent in the organization's gallery, so anyone can start one like it.
  Future<void> _publish() async {
    final sent = await showGlassSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PublishSheet(bot: _bot),
    );
    if (sent == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent == 'published'
              ? '${_bot.name} is in the gallery'
              : 'Sent for approval: an admin publishes it to the gallery',
        ),
      ),
    );
  }

  Future<void> _duplicate() async {
    setState(() => _busy = true);
    try {
      final copy = await _api.duplicateBot(_bot.id);
      if (!mounted) return;
      await Navigator.of(context)
          .pushReplacement(MaterialPageRoute<void>(builder: (_) => ChatScreen(bot: copy)));
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
        // The plan's agent limit: say so, with a way to the plans.
        if (e.status == 402) await showPlanLimit(context, e.message);
      }
    }
  }

  Future<void> _delete() async {
    final p = Palette.of(context);
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${_bot.name}?'),
        content: const Text(
          'Its conversation, memory and routines go with it. Helpers move up a level.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete', style: TextStyle(color: p.danger)),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await _api.deleteBot(_bot.id);
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final session = SessionScope.of(context);
    final bot = _bot;
    final parent = _team.where((b) => b.id == bot.parentBotId).firstOrNull;
    final helpers = _team.where((b) => b.parentBotId == bot.id).toList();
    final mood = bot.working ? 'thinking' : widget.mood;
    final memories = bot.memoryCount;

    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(leadingWidth: 64, leading: const GlassBack()),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: RefreshIndicator(
              onRefresh: _load,
              color: p.text,
              backgroundColor: p.raised,
              child: ListView(
                padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.paddingOf(context).bottom + 24),
                children: [
                  RiseIn(
                    child: Column(
                      children: [
                        Bot3D(
                          botId: bot.id,
                          appearance: bot.appearance,
                          mood: mood,
                          size: 200,
                          interactive: true,
                        ),
                        Text(
                          bot.name,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                        if (bot.label.isNotEmpty || bot.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            [bot.label, bot.description].where((s) => s.isNotEmpty).join(' · '),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: p.textDim, fontSize: 15, height: 1.4),
                          ),
                        ],
                        const SizedBox(height: 18),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 380),
                          child: Row(
                            spacing: 8,
                            children: [
                              _Action(
                                icon: Ic.chatBubbleOutline,
                                label: 'Message',
                                onTap: () => Navigator.pop(context),
                              ),
                              _Action(
                                icon: Ic.desktopWindowsOutlined,
                                label: 'Screen',
                                onTap: () => _open(LiveScreen(botId: bot.id, botName: bot.name)),
                              ),
                              _Action(
                                icon: bot.pinned ? Ic.pushPin : Ic.pushPinOutlined,
                                label: bot.pinned ? 'Unpin' : 'Pin',
                                onTap: () => _patch({'pinned': !bot.pinned}),
                              ),
                              _Action(
                                icon: Ic.paletteOutlined,
                                label: 'Look',
                                onTap: () => _open(BotLookScreen(bot: bot)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null) ...[const SizedBox(height: 16), Notice(_error!)],
                  const SectionLabel('Job'),
                  RowGroup(
                    children: [
                      NavRow(
                        icon: Ic.descriptionOutlined,
                        label: 'Brief',
                        detail: bot.mission.isEmpty ? 'Give it a mission' : bot.mission,
                        onTap: () => _open(BotBriefScreen(bot: bot)),
                      ),
                      NavRow(
                        icon: Ic.schedule,
                        label: 'Routines',
                        detail: 'Work it does on a schedule or when something happens',
                        onTap: () => _open(RoutinesScreen(bot: bot)),
                      ),
                      NavRow(
                        icon: Ic.skills,
                        label: 'Skills',
                        detail: 'How-tos it follows: its own and everyone’s',
                        onTap: () => _open(SkillsScreen(current: bot)),
                      ),
                      NavRow(
                        icon: Ic.psychologyOutlined,
                        label: 'Memory',
                        detail: memories == null
                            ? 'What it has learned'
                            : memories == 1
                            ? '1 thing it remembers'
                            : '$memories things it remembers',
                        onTap: () => _open(MemoryScreen(bot: bot)),
                      ),
                      NavRow(
                        icon: Ic.folderOutlined,
                        label: 'Files',
                        detail: 'The drive its team shares',
                        onTap: () => _open(FilesScreen(bot: bot)),
                      ),
                    ],
                  ),
                  const SectionLabel('What it may do'),
                  RowGroup(
                    children: [
                      SwitchListTile.adaptive(
                        value: bot.autoReview,
                        onChanged: _busy ? null : (on) => _patch({'auto_review': on}),
                        secondary: Icon(Ic.verifiedUserOutlined, color: p.text),
                        title: const Text('Auto Review'),
                        subtitle: Text(
                          'A second model checks risky steps against what you asked.',
                          style: TextStyle(color: p.textFaint, fontSize: 13),
                        ),
                      ),
                      NavRow(
                        icon: Ic.rule,
                        label: 'Approval rules',
                        detail: 'Always allow, always ask or never',
                        onTap: () => _open(RulesScreen(bot: bot)),
                      ),
                      if (session.mode == 'members' && bot.parentBotId == null)
                        SwitchListTile.adaptive(
                          value: bot.visibility == 'team',
                          onChanged: _busy
                              ? null
                              : (on) => _patch({'visibility': on ? 'team' : 'private'}),
                          secondary: Icon(Ic.groupOutlined, color: p.text),
                          title: const Text('Share with the team'),
                          subtitle: Text(
                            'Every member can talk to it, approve a step and watch its screen.',
                            style: TextStyle(color: p.textFaint, fontSize: 13),
                          ),
                        ),
                    ],
                  ),
                  if (parent != null || helpers.isNotEmpty) ...[
                    const SectionLabel('Team'),
                    RowGroup(
                      children: [
                        for (final (role, b) in [
                          if (parent != null) ('Reports to', parent),
                          for (final h in helpers) ('Helper', h),
                        ])
                          ListTile(
                            onTap: () => _open(ChatScreen(bot: b)),
                            leading: BotAvatar(
                              botId: b.id,
                              appearance: b.appearance,
                              mood: moodOfBot(b),
                              size: 40,
                              working: b.working,
                            ),
                            title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              b.working ? '$role · working' : role,
                              style: TextStyle(color: p.textFaint, fontSize: 13),
                            ),
                            trailing: Icon(Ic.chevronRight, color: p.textFaint),
                          ),
                      ],
                    ),
                  ],
                  const SectionLabel('Profile'),
                  RowGroup(
                    children: [
                      NavRow(
                        icon: Ic.badgeOutlined,
                        label: 'Name, label and description',
                        onTap: _editProfile,
                      ),
                      NavRow(icon: Ic.copyAllOutlined, label: 'Duplicate', onTap: _duplicate),
                      // A helper comes with its lead; only a lead is published.
                      if (bot.parentBotId == null)
                        NavRow(
                          icon: Ic.public,
                          label: 'Publish to the gallery',
                          detail: 'Let anyone here start an agent like it',
                          onTap: _publish,
                        ),
                      NavRow(
                        icon: Ic.deleteOutline,
                        label: 'Delete ${bot.name}',
                        danger: true,
                        onTap: _delete,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Expanded(
      // A small white card on the page's grey, as the cards below it are.
      child: Material(
        color: InSheet.of(context) ? sheetCardColor(p) : p.raised,
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.lg)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            tap();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            child: Column(
              spacing: 6,
              children: [
                Icon(icon, color: p.text, size: 22),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.text, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileSheet extends StatefulWidget {
  const _ProfileSheet({required this.bot});
  final Bot bot;

  @override
  State<_ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<_ProfileSheet> {
  late final _name = TextEditingController(text: widget.bot.name);
  late final _label = TextEditingController(text: widget.bot.label);
  late final _description = TextEditingController(text: widget.bot.description);

  @override
  void dispose() {
    _name.dispose();
    _label.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final style = TextStyle(color: p.text, fontSize: 16);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SectionLabel('Name'),
              TextField(
                controller: _name,
                maxLength: 60,
                onChanged: (_) => setState(() {}),
                style: style,
                decoration: fieldDecoration(context).copyWith(counterText: ''),
              ),
              const SectionLabel('Label'),
              TextField(
                controller: _label,
                style: style,
                decoration: fieldDecoration(context, hint: 'e.g. Research'),
              ),
              const SectionLabel('Description'),
              TextField(
                controller: _description,
                minLines: 2,
                maxLines: 4,
                style: style,
                decoration: fieldDecoration(context, hint: 'One line, shown in lists and search'),
              ),
              const SizedBox(height: 16),
              PillButton(
                label: 'Save',
                onPressed: _name.text.trim().isEmpty
                    ? null
                    : () => Navigator.pop<Json>(context, {
                        'name': _name.text.trim(),
                        'label': _label.text.trim(),
                        'description': _description.text.trim(),
                      }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens [BotDetailsScreen] from the conversation, and returns once it closes.
Future<void> openDetails(BuildContext context, Bot bot, String mood) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => BotDetailsScreen(bot: bot, mood: mood),
  ),
);

/// The gallery's project-level shelves, as `org/catalogue.py` names them (Teams is for
/// templates that bring helpers, and the server files a lead there itself).
const _projectShelves = {
  'research': 'Research',
  'work': 'Work',
  'growth': 'Growth',
  'personal': 'Personal',
  'advanced': 'Advanced',
};

/// The main-level shelves: a main agent is published to one of these, and a project
/// agent never is — a template's level is its shelf's.
const _mainShelves = {
  'command': 'Command center',
  'oversight': 'Oversight',
  'knowledge': 'Knowledge',
};

/// Publish an agent to the gallery: a snapshot of its setup, like a template file —
/// its brief, look, approval rules, routines, its own skills and helpers; never its
/// memories, conversations, sign-ins or files. An admin's goes straight in; anyone
/// else's waits for an admin. Pops `published` or `pending`.
class _PublishSheet extends StatefulWidget {
  const _PublishSheet({required this.bot});
  final Bot bot;

  @override
  State<_PublishSheet> createState() => _PublishSheetState();
}

class _PublishSheetState extends State<_PublishSheet> {
  late final _shelves = widget.bot.isMain ? _mainShelves : _projectShelves;
  late String _shelf = widget.bot.isMain ? 'command' : 'work';
  final _blurb = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _blurb.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final card = await SessionScope.read(context).api
          .publishTemplate(widget.bot.id, category: _shelf, blurb: _blurb.text.trim());
      if (mounted) Navigator.pop(context, (card['status'] as String?) ?? 'pending');
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Publish to the gallery',
                style: TextStyle(color: p.text, fontSize: 21, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                'Let anyone in your organization start an agent like ${widget.bot.name} from '
                'New agent: its brief, look, approval rules, routines, its own skills and its '
                'helpers. Never its memories, conversations, sign-ins or files. An admin '
                'approves it before others see it.',
                style: TextStyle(color: p.textDim, fontSize: 14, height: 1.45),
              ),
              const SectionLabel('Shelf'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(:key, :value) in _shelves.entries)
                    ChoiceChip(
                      label: Text(value),
                      selected: _shelf == key,
                      onSelected: (_) => setState(() => _shelf = key),
                    ),
                ],
              ),
              const SectionLabel('One line on its card'),
              TextField(
                controller: _blurb,
                maxLength: 200,
                textCapitalization: TextCapitalization.sentences,
                style: TextStyle(color: p.text),
                decoration: fieldDecoration(
                  context,
                  hint: widget.bot.description.isEmpty
                      ? 'What it does, in a few words'
                      : widget.bot.description,
                ).copyWith(counterText: ''),
              ),
              if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
              const SizedBox(height: 16),
              PillButton(label: 'Publish', busy: _busy, onPressed: _busy ? null : _send),
            ],
          ),
        ),
      ),
    );
  }
}
