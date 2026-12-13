import 'dart:async';

import 'package:flutter/material.dart';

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
import '../widgets/rows.dart';
import 'chat.dart';
import 'collab.dart';
import 'file_view.dart';
import 'project_tasks.dart';
import 'files.dart' show changedBy, fileIcon;
import 'group_chat.dart';
import 'home.dart' show Segments;
import 'new_bot.dart';
import 'new_group.dart';

/// Projects: a person's bot teams gathered around one piece of ongoing work, each with
/// its conversations, its teams' files and instructions every bot in it works under.
class ProjectsPage extends StatefulWidget {
  const ProjectsPage({super.key, this.onMenu, this.bottomInset = 0, this.active = true});
  final VoidCallback? onMenu;
  final double bottomInset;

  /// On screen: the list refreshes each time the page comes back into view.
  final bool active;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  List<Project>? _projects;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(ProjectsPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _load();
  }

  Future<void> _load() async {
    try {
      final projects = await _api.listProjects();
      if (mounted) {
        setState(() {
          _projects = projects;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _create() async {
    tap();
    final made = await EditProjectScreen.show(context);
    await _load();
    if (made != null && mounted) await _open(made);
  }

  Future<void> _open(Project project) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => ProjectScreen(project: project)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final projects = _projects;
    return ShellPage(
      title: 'Projects',
      onMenu: widget.onMenu,
      bottomInset: widget.bottomInset,
      onRefresh: _load,
      actions: [GlassButton(icon: Ic.add, tooltip: 'New project', onPressed: _create)],
      slivers: [
        if (projects == null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _error == null
                  ? const CircularProgressIndicator.adaptive()
                  : Padding(padding: const EdgeInsets.all(24), child: Notice(_error!)),
            ),
          )
        else if (projects.isEmpty)
          SliverFillRemaining(hasScrollBody: false, child: _FirstProject(onCreate: _create))
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.separated(
              itemCount: projects.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) => RiseIn(
                key: ValueKey(projects[i].id),
                delay: Duration(milliseconds: 30 * (i < 10 ? i : 10)),
                child: _ProjectCard(project: projects[i], onTap: () => _open(projects[i])),
              ),
            ),
          ),
      ],
    );
  }
}

/// No projects yet: a row of quiet tiles around one bright one, as Claude's is, and
/// what a project is for.
class _FirstProject extends StatelessWidget {
  const _FirstProject({required this.onCreate});
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    const icons = [Ic.schedule, Ic.menuBookOutlined, Ic.projects, Ic.editNote, Ic.public];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          RiseIn(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 10,
              children: [
                for (final (i, icon) in icons.indexed)
                  Opacity(
                    opacity: i == 2 ? 1 : (i == 1 || i == 3 ? 0.7 : 0.35),
                    child: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: i == 2 ? p.accent : p.surface,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(icon, size: 24, color: i == 2 ? p.onAccent : p.textFaint),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          Text(
            'Create your first project',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: p.text,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'A project gathers agent teams around one piece of ongoing work, with its own '
            'chats, files and instructions every agent in it follows.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 15.5, height: 1.45),
          ),
          const SizedBox(height: 22),
          PillButton(
            label: 'Create a project',
            kind: ButtonKind.secondary,
            expand: false,
            onPressed: onCreate,
          ),
        ],
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({required this.project, required this.onTap});
  final Project project;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final status = project.needsAttention
        ? 'Needs you'
        : project.working
        ? 'Working…'
        : timeAgo(project.lastActive);
    return Pressable(
      scale: 0.98,
      child: GlassCard(
        child: InkWell(
          onTap: () {
            tap();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: Text(
                        project.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    if (project.pinned) Icon(Ic.pushPin, size: 14, color: p.textFaint),
                  ],
                ),
                if (project.description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    project.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textFaint, fontSize: 14.5, height: 1.4),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    Heads(bots: project.bots, size: 28),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        project.bots.isEmpty
                            ? 'No agents yet'
                            : '${project.bots.length} ${project.bots.length == 1 ? 'bot' : 'bots'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textDim, fontSize: 13.5),
                      ),
                    ),
                    Shimmer(
                      active: project.working && !project.needsAttention,
                      child: Text(
                        status,
                        style: TextStyle(
                          color: project.needsAttention ? p.text : p.textFaint,
                          fontSize: 13,
                          fontWeight: project.needsAttention ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A project's bots as a little stack of live heads.
class Heads extends StatelessWidget {
  const Heads({super.key, required this.bots, this.size = 28, this.max = 4});
  final List<ProjectBot> bots;
  final double size;
  final int max;

  @override
  Widget build(BuildContext context) {
    final shown = bots.take(max).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    final step = size * 0.62;
    return SizedBox(
      width: size + step * (shown.length - 1),
      height: size,
      child: Stack(
        children: [
          for (final (i, b) in shown.indexed)
            Positioned(
              left: i * step,
              child: BotAvatar(
                botId: b.id,
                appearance: b.appearance,
                mood: b.working ? 'thinking' : 'idle',
                working: b.working,
                size: size,
              ),
            ),
        ],
      ),
    );
  }
}

/// One project: its conversations, its teams' files, who is in it, and what it is.
class ProjectScreen extends StatefulWidget {
  const ProjectScreen({super.key, required this.project});
  final Project project;

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> with WidgetsBindingObserver {
  late Project _project = widget.project;
  List<Bot> _bots = const [];
  List<Group> _groups = const [];
  List<ProjectDrive>? _drives;
  List<TeamFact> _knowledge = const [];
  int _tab = 0;
  String? _error;
  Timer? _timer;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!mounted || (quiet && !(ModalRoute.of(context)?.isCurrent ?? true))) return;
    try {
      final results = await Future.wait([
        _api.getProject(_project.id),
        _api.listBots(),
        _api.listGroups(),
        _api.projectFiles(_project.id),
      ]);
      if (!mounted) return;
      setState(() {
        _project = results[0] as Project;
        _bots = results[1] as List<Bot>;
        _groups = (results[2] as List<Group>).where((g) => _project.groups.contains(g.id)).toList();
        _drives = results[3] as List<ProjectDrive>;
        _error = null;
      });
      // Apart from the rest: an older server without it still shows the project.
      final known = await _api.listKnowledge(_project.id).catchError((_) => <TeamFact>[]);
      if (mounted) setState(() => _knowledge = known);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (e.status == 404) {
        Navigator.of(context).maybePop();
      } else if (!quiet) {
        setState(() => _error = e.message);
      }
    }
  }

  Bot? _bot(String id) => _bots.where((b) => b.id == id).firstOrNull;

  Future<void> _push(Widget screen) async {
    tap();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    await _load();
  }

  Future<void> _more() async {
    final choice = await showActions<String>(
      context,
      title: _project.name,
      actions: [
        SheetAction('pin', _project.pinned ? 'Unpin' : 'Pin', Ic.pushPin),
        const SheetAction('edit', 'Edit project', Ic.editOutlined),
        const SheetAction('delete', 'Delete project', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted || choice == null) return;
    try {
      if (choice == 'pin') {
        await _api.updateProject(_project.id, {'pinned': !_project.pinned});
      } else if (choice == 'edit') {
        await EditProjectScreen.show(context, project: _project);
        await _load();
      } else if (choice == 'delete') {
        final sure = await confirm(
          context,
          title: 'Delete ${_project.name}?',
          message: 'Its agents, chats and files stay; they are just no longer in a project.',
          action: 'Delete',
        );
        if (!sure) return;
        await _api.deleteProject(_project.id);
        if (mounted) Navigator.of(context).pop();
        return;
      }
      await _load();
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  /// Add to the project: a new project agent, from the project-level templates or from
  /// scratch, or agents that already exist (each with its whole team).
  Future<void> _add() async {
    final choice = await showActions<String>(
      context,
      title: 'Add to ${_project.name}',
      actions: const [
        SheetAction('new', 'New project agent', Ic.add),
        SheetAction('group', 'New group chat', Ic.forumOutlined),
        SheetAction('existing', 'Bring in existing agents', Ic.bots),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'existing') return _addBots();
    if (choice == 'group') return _newGroup();
    final bot = await NewBotScreen.show(
      context,
      projectId: _project.id,
      projectName: _project.name,
    );
    await _load();
    if (bot != null && mounted) await _push(ChatScreen(bot: bot));
  }

  /// A group chat of this project's agents, kept in the project.
  Future<void> _newGroup() async {
    final inside = {for (final b in _project.bots) b.id};
    final members = _bots.where((b) => inside.contains(b.id)).toList();
    if (members.length < 2) {
      _toast('A group needs two agents in this project. Add another first.');
      return;
    }
    final group = await Navigator.of(context)
        .push<Group>(MaterialPageRoute(builder: (_) => NewGroupScreen(bots: members)));
    if (group == null || !mounted) return;
    try {
      await _api.updateProject(_project.id, {
        'add_groups': [group.id],
      });
      await _load();
      if (mounted) await _push(GroupChatScreen(group: group, bots: members));
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _addBots() async {
    final inside = {for (final b in _project.bots) b.id};
    // Whole teams come and go together, so the choice is between leads.
    final choices = _bots.where((b) => b.parentBotId == null && !inside.contains(b.id)).toList();
    if (choices.isEmpty) {
      _toast('Every agent is already in this project.');
      return;
    }
    final picked = await showGlassSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PickBots(bots: choices),
    );
    if (picked == null || picked.isEmpty) return;
    try {
      await _api.updateProject(_project.id, {'add_bots': picked.toList()});
      await _load();
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _remove(ProjectBot bot) async {
    final sure = await confirm(
      context,
      title: 'Take ${bot.name} out?',
      message: 'Its whole team leaves the project with it. Nothing is deleted.',
      action: 'Take out',
    );
    if (!sure) return;
    try {
      await _api.updateProject(_project.id, {
        'remove_bots': [bot.id],
      });
      await _load();
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      body: ShellPage(
        title: _project.name,
        subtitle: _project.description,
        onRefresh: _load,
        actions: [
          GlassButton(icon: Ic.add, tooltip: 'Add agents', onPressed: _add),
          GlassButton(icon: Ic.more, tooltip: 'More', onPressed: _more),
        ],
        header: Segments(
          labels: const ['Chats', 'Tasks', 'Files', 'Team', 'About'],
          selected: _tab,
          onChanged: (i) => setState(() => _tab = i),
        ),
        slivers: [
          if (_error != null)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              sliver: SliverToBoxAdapter(child: Notice(_error!)),
            ),
          SliverAnimatedSwitch(
            key: ValueKey(_tab),
            child: switch (_tab) {
              0 => _chats(p),
              1 => ProjectTasks(project: _project),
              2 => _files(p),
              3 => _team(p),
              _ => _about(p),
            },
          ),
        ],
      ),
    );
  }

  Widget _empty(Palette p, String text, {String? action, VoidCallback? onAction}) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 40, 32, 24),
    child: Column(
      spacing: 16,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: p.textFaint, fontSize: 15.5, height: 1.45),
        ),
        if (action != null)
          PillButton(
            label: action,
            kind: ButtonKind.secondary,
            expand: false,
            icon: Ic.add,
            onPressed: onAction,
          ),
      ],
    ),
  );

  Widget _chats(Palette p) {
    if (_project.bots.isEmpty) {
      return _empty(
        p,
        'Make this project its own agents, from a template or from scratch, to talk to '
        'them here.',
        action: 'Add agents',
        onAction: _add,
      );
    }
    final rows = <Widget>[
      for (final pb in _project.bots)
        if (_bot(pb.id) case final bot?)
          _ChatRow(
            title: bot.name,
            subtitle: bot.statusLine != null
                ? bot.statusLine!
                : bot.lastMessage != null
                ? '${bot.lastMessage!.role == 'user' ? 'You: ' : ''}${preview(bot.lastMessage!.content)}'
                : (bot.label.isNotEmpty ? bot.label : 'Say hello'),
            time: bot.lastMessage == null ? null : timeAgo(bot.lastMessage!.createdAt),
            emphasis: bot.unread || bot.needsAttention,
            indent: bot.parentBotId != null,
            leading: BotAvatar(
              botId: bot.id,
              appearance: bot.appearance,
              mood: moodOfBot(bot),
              working: bot.working,
              size: 44,
            ),
            onTap: () => _push(ChatScreen(bot: bot)),
          ),
      // Right under the last bot: bring in more.
      _AddRow(label: 'Add agents', onTap: _add),
      for (final g in _groups)
        _ChatRow(
          title: g.name,
          subtitle: g.lastMessage == null
              ? g.members.map((m) => m.name).join(', ')
              : '${g.lastMessage!.authorKind == 'person' ? 'You' : g.lastMessage!.authorName}: '
                    '${preview(g.lastMessage!.content)}',
          time: timeAgo(g.lastActive),
          emphasis: g.unread,
          leading: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
            child: Icon(Ic.forumOutlined, size: 20, color: p.textDim),
          ),
          onTap: () => _push(GroupChatScreen(group: g, bots: _bots)),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: RowGroup(children: rows),
    );
  }

  Widget _files(Palette p) {
    final drives = _drives;
    if (drives == null) {
      return const Padding(
        padding: EdgeInsets.all(40),
        child: Center(child: CircularProgressIndicator.adaptive()),
      );
    }
    final withFiles = drives.where((d) => d.files.isNotEmpty).toList();
    if (withFiles.isEmpty) {
      return _empty(
        p,
        'Nothing saved yet. What the agents here write to their drives shows up here.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final d in withFiles) ...[
          if (withFiles.length > 1) GroupLabel('${d.leadName}’s team'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: RowGroup(
              children: [
                for (final f in d.files)
                  FileRow(
                    file: f,
                    onTap: () {
                      final lead = _bot(d.leadId);
                      if (lead != null) _push(FileScreen(bot: lead, file: f));
                    },
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _team(Palette p) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_project.bots.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: RowGroup(
            children: [
              for (final b in _project.bots)
                ListTile(
                  minTileHeight: 60,
                  contentPadding: EdgeInsets.only(left: b.parentBotId == null ? 16 : 40, right: 8),
                  leading: BotAvatar(
                    botId: b.id,
                    appearance: b.appearance,
                    working: b.working,
                    size: 38,
                  ),
                  onTap: () => _role(b),
                  title: Row(
                    spacing: 8,
                    children: [
                      Flexible(
                        child: Text(
                          b.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.text, fontWeight: FontWeight.w500),
                        ),
                      ),
                      RoleChip(b.role),
                    ],
                  ),
                  subtitle: Text(
                    [
                      if (b.label.isNotEmpty) b.label,
                      if (b.parentBotId != null) 'helper',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textFaint, fontSize: 13),
                  ),
                  trailing: b.parentBotId != null
                      ? null
                      : IconButton(
                          tooltip: 'Take ${b.name} out',
                          icon: Icon(Ic.close, size: 18, color: p.textFaint),
                          onPressed: () => _remove(b),
                        ),
                ),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: PillButton(
          label: 'Add agents',
          icon: Ic.add,
          kind: ButtonKind.secondary,
          onPressed: _add,
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: PillButton(
          label: 'Roles & permissions',
          icon: Ic.lockOutline,
          kind: ButtonKind.secondary,
          onPressed: () async {
            tap();
            await RolesScreen.show(context, _project);
            await _load();
          },
        ),
      ),
      // Who is working with whom, what happened, and how they work together.
      for (final (label, icon, open) in <(String, IconData, Future<void> Function())>[
        (
          'Agents at work',
          Ic.swapHoriz,
          () => AgentsAtWorkScreen.show(context, projectId: _project.id),
        ),
        ('Timeline', Ic.history, () => TimelineScreen.show(context, _project)),
        (
          'Collaboration settings',
          Ic.settingsOutlined,
          () => CollabSettingsScreen.show(context, project: _project),
        ),
        (
          'Needs you',
          Ic.notificationsOutlined,
          () => InboxScreen.show(context, projectId: _project.id),
        ),
      ])
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: PillButton(
            label: label,
            icon: icon,
            kind: ButtonKind.secondary,
            onPressed: () async {
              tap();
              await open();
            },
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(32, 14, 32, 0),
        child: Text(
          'Tap an agent to change its role. The lead runs the project, members do the '
          'work, reviewers sign it off. Project agents see this project and nothing above '
          'it; your main agents see and reach every project.',
          textAlign: TextAlign.center,
          style: TextStyle(color: p.textFaint, fontSize: 13.5),
        ),
      ),
    ],
  );

  /// An agent's role in the project: lead, member or reviewer.
  Future<void> _role(ProjectBot b) async {
    tap();
    final picked = await showActions<String>(
      context,
      title: '${b.name}’s role',
      actions: [
        for (final r in const ['lead', 'member', 'reviewer'])
          SheetAction(
            r,
            '${roleWords[r]}${b.role == r ? '  ✓' : ''}',
            r == 'lead' ? Ic.pushPin : (r == 'reviewer' ? Ic.verifiedUserOutlined : Ic.group),
          ),
      ],
    );
    if (picked == null || picked == b.role || !mounted) return;
    try {
      await _api.updateBot(b.id, {'role': picked});
      await _load();
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  Widget _about(Palette p) {
    Widget block(String label, String text, String empty) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GroupLabel(label),
        Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.all(16),
          decoration: glassCard(p),
          child: Text(
            text.isEmpty ? empty : text,
            style: TextStyle(
              color: text.isEmpty ? p.textFaint : p.text,
              fontSize: 15.5,
              height: 1.5,
            ),
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        block('What it is', _project.description, 'No description yet.'),
        block(
          'Instructions for every agent',
          _project.instructions,
          'None yet. Anything written here, every agent in the project works under.',
        ),
        const GroupLabel('What the team knows'),
        if (_knowledge.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'Nothing yet. When an agent records a decision, a date or an approval for '
              'the whole team, it shows here.',
              style: TextStyle(color: p.textFaint, fontSize: 14.5, height: 1.45),
            ),
          )
        else
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            decoration: glassCard(p),
            child: Column(
              children: [
                for (final (i, f) in _knowledge.indexed) ...[
                  if (i > 0) Divider(height: 1, indent: 16, color: p.line),
                  _FactRow(fact: f),
                ],
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
          child: PillButton(
            label: 'Edit project',
            icon: Ic.editOutlined,
            kind: ButtonKind.secondary,
            onPressed: () async {
              tap();
              await EditProjectScreen.show(context, project: _project);
              await _load();
            },
          ),
        ),
      ],
    );
  }
}

/// One thing the team knows: what it is about, the fact, and who recorded it when.
class _FactRow extends StatelessWidget {
  const _FactRow({required this.fact});
  final TeamFact fact;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final about = [fact.about, fact.aspect].where((s) => s.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 3,
        children: [
          if (about.isNotEmpty)
            Text(
              about,
              style: TextStyle(color: p.textDim, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          Text(fact.content, style: TextStyle(color: p.text, fontSize: 15, height: 1.4)),
          Text(
            [if (fact.author.isNotEmpty) fact.author, timeAgo(fact.createdAt)].join(' · '),
            style: TextStyle(color: p.textFaint, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}

/// A box child that fades in when it changes, as a sliver.
class SliverAnimatedSwitch extends StatelessWidget {
  const SliverAnimatedSwitch({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(child: RiseIn(child: child));
}

/// A row that adds to the list it ends: a round + where the others have a face.
class _AddRow extends StatelessWidget {
  const _AddRow({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: label,
      child: InkWell(
        onTap: () {
          tap();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          child: Row(
            spacing: 12,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
                child: Icon(Ic.add, size: 20, color: p.text),
              ),
              Text(label, style: TextStyle(color: p.text, fontSize: 16)),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.onTap,
    this.time,
    this.emphasis = false,
    this.indent = false,
  });
  final String title;
  final String subtitle;
  final Widget leading;
  final VoidCallback onTap;
  final String? time;
  final bool emphasis;
  final bool indent;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(indent ? 36 : 14, 11, 14, 11),
        child: Row(
          spacing: 12,
          children: [
            leading,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.text,
                            fontSize: 16,
                            fontWeight: emphasis ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                      if (time != null)
                        Text(time!, style: TextStyle(color: p.textFaint, fontSize: 12.5)),
                    ],
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: emphasis ? p.text : p.textFaint, fontSize: 14),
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

/// A file in a list: its kind, its name, who changed it last.
class FileRow extends StatelessWidget {
  const FileRow({super.key, required this.file, required this.onTap, this.place});
  final TeamFile file;
  final VoidCallback onTap;

  /// Where it lives, when the list mixes several drives.
  final String? place;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ListTile(
      onTap: onTap,
      minTileHeight: 56,
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(9)),
        child: Icon(fileIcon(file), size: 18, color: p.textDim),
      ),
      title: Text(
        file.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.text, fontSize: 15.5, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        [?place, changedBy(file)].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.textFaint, fontSize: 13),
      ),
    );
  }
}

class _PickBots extends StatefulWidget {
  const _PickBots({required this.bots});
  final List<Bot> bots;

  @override
  State<_PickBots> createState() => _PickBotsState();
}

class _PickBotsState extends State<_PickBots> {
  final _picked = <String>{};

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Add agents',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final b in widget.bots)
                  CheckboxListTile.adaptive(
                    value: _picked.contains(b.id),
                    onChanged: (on) =>
                        setState(() => on == true ? _picked.add(b.id) : _picked.remove(b.id)),
                    secondary: BotAvatar(botId: b.id, appearance: b.appearance, size: 36),
                    title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: b.label.isEmpty
                        ? null
                        : Text(b.label, style: TextStyle(color: p.textFaint, fontSize: 13)),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: PillButton(
              label: _picked.isEmpty ? 'Add' : 'Add ${_picked.length}',
              onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, _picked),
            ),
          ),
        ],
      ),
    );
  }
}

/// A new project, or changes to one: its name, what it is, the instructions every bot
/// in it works under — and, for a new one, which bots start in it.
class EditProjectScreen extends StatefulWidget {
  const EditProjectScreen({super.key, this.project, this.scroll});

  /// The editor rises from the bottom as a sheet; the project made or saved, if any.
  static Future<Project?> show(BuildContext context, {Project? project}) => showPageSheet<Project>(
    context,
    (_, scroll) => EditProjectScreen(project: project, scroll: scroll),
  );

  final ScrollController? scroll;
  final Project? project;

  @override
  State<EditProjectScreen> createState() => _EditProjectScreenState();
}

class _EditProjectScreenState extends State<EditProjectScreen> {
  late final _name = TextEditingController(text: widget.project?.name ?? '');
  late final _description = TextEditingController(text: widget.project?.description ?? '');
  late final _instructions = TextEditingController(text: widget.project?.instructions ?? '');
  final _picked = <String>{};
  List<Bot>? _bots;
  bool _busy = false;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    if (widget.project == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          final bots = await _api.listBots();
          if (mounted) {
            setState(
              () =>
                  _bots = bots.where((b) => b.parentBotId == null && b.projectId == null).toList(),
            );
          }
        } on ApiError {
          if (mounted) setState(() => _bots = const []);
        }
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Project saved;
      if (widget.project == null) {
        saved = await _api.createProject(
          name: _name.text.trim(),
          description: _description.text.trim(),
          instructions: _instructions.text.trim(),
          bots: _picked.toList(),
        );
      } else {
        saved = await _api.updateProject(widget.project!.id, {
          'name': _name.text.trim(),
          'description': _description.text.trim(),
          'instructions': _instructions.text.trim(),
        });
      }
      if (mounted) closeSheet(context, saved);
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
    final editing = widget.project != null;
    Widget field(String label, TextEditingController c, String hint, {int lines = 1}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
          child: Text(label, style: TextStyle(color: p.textDim, fontSize: 14)),
        ),
        TextField(
          controller: c,
          minLines: lines,
          maxLines: lines == 1 ? 1 : 12,
          textCapitalization: TextCapitalization.sentences,
          style: TextStyle(color: p.text, fontSize: 16, height: 1.4),
          decoration: fieldDecoration(context, hint: hint),
        ),
      ],
    );
    final ready = _name.text.trim().isNotEmpty && !_busy;
    // A pop-up page like Settings: the close and the title above, the form on white
    // cards over the sheet's grey, the bots it starts with as a list to tick.
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: SheetHeader(
        title: editing ? 'Edit project' : 'New project',
        action: GlassButton(
          outlined: true,
          icon: Ic.check,
          tooltip: editing ? 'Save' : 'Create project',
          onPressed: ready ? _save : null,
        ),
      ),
      body: SoftEdges(
        overSheet: true,
        topFade: 76,
        bottom: false,
        child: Readable(
          child: ListView(
            controller: widget.scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(16, 64, 16, MediaQuery.paddingOf(context).bottom + 24),
            children: [
              field('Name', _name, 'Website relaunch'),
              field(
                'What it is',
                _description,
                'What this work is, and what done looks like',
                lines: 2,
              ),
              field(
                'Instructions for every agent',
                _instructions,
                'How the agents here should work: tone, sources, deadlines, what to ask first',
                lines: 4,
              ),
              if (!editing) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
                  child: Text('Agents', style: TextStyle(color: p.textDim, fontSize: 14)),
                ),
                if (_bots == null)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator.adaptive()),
                  )
                else if (_bots!.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      'Every agent is already in a project. You can add some later.',
                      style: TextStyle(color: p.textDim, fontSize: 14.5),
                    ),
                  )
                else
                  RowGroup(
                    children: [
                      for (final b in _bots!)
                        ListTile(
                          minTileHeight: 56,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                          leading: BotAvatar(botId: b.id, appearance: b.appearance, size: 34),
                          title: Text(
                            b.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.text, fontSize: 16.5),
                          ),
                          trailing: AnimatedOpacity(
                            opacity: _picked.contains(b.id) ? 1 : 0,
                            duration: Motion.fast,
                            child: Icon(Ic.check, color: p.text, size: 20),
                          ),
                          selected: _picked.contains(b.id),
                          onTap: () {
                            tap();
                            setState(
                              () =>
                                  _picked.contains(b.id) ? _picked.remove(b.id) : _picked.add(b.id),
                            );
                          },
                        ),
                    ],
                  ),
              ],
              if (_error != null) ...[const SizedBox(height: 16), Notice(_error!)],
              const SizedBox(height: 24),
              PillButton(
                label: editing ? 'Save' : 'Create project',
                busy: _busy,
                onPressed: _name.text.trim().isEmpty ? null : _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
