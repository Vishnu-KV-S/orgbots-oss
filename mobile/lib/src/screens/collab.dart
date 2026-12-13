import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/page.dart';
import '../widgets/rows.dart';

/// Agents working together, on the phone as on the web: the Inbox (what needs you,
/// across every agent), Agents at work (every request between agents and where it
/// stands), a project's timeline, and its collaboration settings with presets.

const _actionWords = {
  'approve': 'Approve',
  'always': 'Always allow',
  'deny': 'Deny',
  'answer': 'Answer',
  'retry': 'Retry',
  'continue': 'Continue',
  'reassign': 'Ask someone else',
  'dismiss': 'Dismiss',
  'use_saved': 'Use the saved sign-in for all',
  'raise_limit': 'Raise the limit',
};

/// Everything across the person's agents that needs them, with actions inline.
class InboxScreen extends StatefulWidget {
  const InboxScreen({super.key, this.projectId, this.onOpenBot});
  final String? projectId;
  final void Function(String botId)? onOpenBot;

  static Future<void> show(BuildContext context, {String? projectId}) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => InboxScreen(projectId: projectId)));

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  List<InboxItem>? _items;
  String? _error;
  final _answers = <String, TextEditingController>{};
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final c in _answers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await SessionScope.read(context).api.inbox(projectId: widget.projectId);
      if (mounted) setState(() => _items = items);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _act(InboxItem item, String action) async {
    tap();
    final api = SessionScope.read(context).api;
    try {
      if (action == 'reassign') {
        final bots = await api.listBots(level: 'project');
        if (!mounted) return;
        final to = await showActions<String>(
          context,
          title: 'Ask someone else',
          actions: [
            for (final b in bots.where((b) => b.id != item.botId))
              SheetAction(b.id, b.name, Ic.bots),
          ],
        );
        if (to == null) return;
        await api.actOnInbox(item.id, action, toBotId: to);
      } else {
        await api.actOnInbox(
          item.id,
          action,
          text: action == 'answer' ? _answers[item.id]?.text.trim() : null,
        );
      }
      await _load();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final items = _items ?? const <InboxItem>[];
    final groups = <String, List<InboxItem>>{};
    for (final item in items) {
      (groups[item.projectName ?? 'Main agent and personal'] ??= []).add(item);
    }
    return Scaffold(
      body: ShellPage(
        title: 'Inbox',
        subtitle: 'What your agents need from you',
        onRefresh: _load,
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null)
                  Padding(padding: const EdgeInsets.all(16), child: Notice(_error!)),
                if (_items != null && items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      'Nothing needs you right now.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textFaint, fontSize: 15),
                    ),
                  ),
                for (final MapEntry(key: group, value: list) in groups.entries) ...[
                  if (groups.length > 1) GroupLabel(group),
                  for (final item in list)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: GlassCard(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      item.title,
                                      style: TextStyle(
                                        color: p.text,
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    timeAgo(item.since),
                                    style: TextStyle(color: p.textFaint, fontSize: 12.5),
                                  ),
                                ],
                              ),
                              if (item.detail.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    item.detail,
                                    style: TextStyle(color: p.textDim, fontSize: 14),
                                  ),
                                ),
                              if (item.kind == 'question')
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: TextField(
                                    controller: _answers[item.id] ??= TextEditingController(),
                                    decoration: const InputDecoration(hintText: 'Your answer'),
                                  ),
                                ),
                              Wrap(
                                spacing: 6,
                                children: [
                                  for (final a in item.actions)
                                    if (_actionWords.containsKey(a))
                                      TextButton(
                                        onPressed: () => _act(item, a),
                                        child: Text(_actionWords[a]!),
                                      ),
                                  if (item.botId != null && widget.onOpenBot != null)
                                    TextButton(
                                      onPressed: () => widget.onOpenBot!(item.botId!),
                                      child: const Text('Open chat'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

const _stateWords = {
  'queued': 'waiting',
  'working': 'working',
  'waiting_person': 'waiting for you',
  'answered': 'answered',
  'owned': 'owned',
  'done': 'done',
  'dropped': 'dropped',
  'failed': 'failed',
  'cancelled': 'cancelled',
};

/// Every request between agents — who asked whom, for what, and where it stands.
class AgentsAtWorkScreen extends StatefulWidget {
  const AgentsAtWorkScreen({super.key, this.projectId, this.title = 'Agents at work'});
  final String? projectId;
  final String title;

  static Future<void> show(BuildContext context, {String? projectId}) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => AgentsAtWorkScreen(projectId: projectId)));

  @override
  State<AgentsAtWorkScreen> createState() => _AgentsAtWorkScreenState();
}

class _AgentsAtWorkScreenState extends State<AgentsAtWorkScreen> {
  List<AgentRequest>? _rows;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await SessionScope.read(context).api.listRequests(projectId: widget.projectId);
      if (mounted) setState(() => _rows = rows);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _tap(AgentRequest r) async {
    tap();
    final api = SessionScope.read(context).api;
    final choice = await showActions<String>(
      context,
      title: '${r.fromName ?? 'You'} → ${r.toName}',
      actions: [
        if (const {'dropped', 'failed', 'cancelled'}.contains(r.state))
          const SheetAction('retry', 'Retry', Ic.refresh),
        if (r.open) const SheetAction('cancel', 'Stop it', Ic.stop),
      ],
    );
    try {
      if (choice == 'retry') await api.retryRequest(r.id);
      if (choice == 'cancel') await api.cancelRequest(r.id);
      await _load();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Widget _row(AgentRequest r) => NavRow(
    icon: r.open ? Ic.hourglassEmpty : Ic.checkCircleOutline,
    label: '${r.fromName ?? 'You'} → ${r.toName ?? 'an agent'}',
    detail:
        '“${r.summary}” · ${r.state == 'owned' ? 'owned by ${r.toName}' : _stateWords[r.state]}'
        '${r.open ? ' · ${timeAgo(r.createdAt)}' : ''}'
        '${const {'dropped', 'failed'}.contains(r.state) ? ' (${r.stateReason})' : ''}',
    onTap: () => _tap(r),
  );

  @override
  Widget build(BuildContext context) {
    final rows = _rows ?? const <AgentRequest>[];
    final live = rows.where((r) => r.open).toList();
    final done = rows.where((r) => !r.open).toList();
    return Scaffold(
      body: ShellPage(
        title: widget.title,
        subtitle: 'Who is working for whom',
        onRefresh: _load,
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null)
                  Padding(padding: const EdgeInsets.all(16), child: Notice(_error!)),
                const GroupLabel('Working now'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: RowGroup(
                    children: live.isEmpty
                        ? [const NavRow(icon: Ic.bots, label: 'No agent is working for another')]
                        : [for (final r in live) _row(r)],
                  ),
                ),
                const GroupLabel('Recently finished'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  child: RowGroup(
                    children: done.isEmpty
                        ? [const NavRow(icon: Ic.history, label: 'Nothing yet')]
                        : [for (final r in done) _row(r)],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A project's last events as one feed.
class TimelineScreen extends StatelessWidget {
  const TimelineScreen({super.key, required this.project});
  final Project project;

  static Future<void> show(BuildContext context, Project project) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => TimelineScreen(project: project)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder<List<Json>>(
        future: SessionScope.read(context).api.projectTimeline(project.id),
        builder: (context, snap) => ShellPage(
          title: 'Timeline',
          subtitle: project.name,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                child: RowGroup(
                  children: [
                    for (final e in snap.data ?? const <Json>[])
                      NavRow(
                        icon: switch (e['kind']) {
                          'task' => Ic.assignmentOutlined,
                          'request' => Ic.swapHoriz,
                          _ => Ic.verifiedUserOutlined,
                        },
                        label: '${e['text']}',
                        detail: timeAgo(
                          DateTime.tryParse('${e['at']}')?.toLocal() ?? DateTime.now(),
                        ),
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

const _presetWords = {
  'hands_off': ('Hands-off', 'Big projects you check daily'),
  'close_watch': ('Close watch', 'New or risky projects'),
  'fast_team': ('Fast team', 'Many agents, lots of back-and-forth'),
};

const _notifyWords = {
  'needs_you': 'Needs you',
  'blocked': 'Blocked tasks',
  'task_done': 'Tasks done',
  'review': 'Ready for review',
  'overdue': 'Overdue',
  'dropped': 'Dropped requests',
  'routine_failed': 'Failed routines',
  'agent_replies': "Agents' replies",
};

/// How a project's agents — or the main agent and its helpers — work together.
class CollabSettingsScreen extends StatefulWidget {
  const CollabSettingsScreen({super.key, this.project});
  final Project? project;

  static Future<void> show(BuildContext context, {Project? project}) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => CollabSettingsScreen(project: project)));

  @override
  State<CollabSettingsScreen> createState() => _CollabSettingsScreenState();
}

class _CollabSettingsScreenState extends State<CollabSettingsScreen> {
  CollabSettingsView? _view;
  String? _error;
  String? _saved;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final v = await SessionScope.read(context).api.collabSettings(projectId: widget.project?.id);
      if (mounted) setState(() => _view = v);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _save(Json settings, {String? preset}) async {
    tap();
    try {
      final v = await SessionScope.read(context).api
          .saveCollabSettings(settings, projectId: widget.project?.id, preset: preset);
      if (mounted) {
        setState(() {
          _view = v;
          _saved = preset == null ? 'Saved' : '${_presetWords[preset]!.$1} applied';
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = _view?.settings ?? const <String, dynamic>{};
    final notify = ((s['notify'] as List?) ?? const []).cast<String>().toSet();
    return Scaffold(
      body: ShellPage(
        title: 'Collaboration',
        subtitle: widget.project?.name ?? 'Your main agent',
        slivers: [
          SliverToBoxAdapter(
            child: _view == null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: _error == null
                        ? const Center(child: CircularProgressIndicator())
                        : Notice(_error!),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_error != null)
                        Padding(padding: const EdgeInsets.all(16), child: Notice(_error!)),
                      if (_saved != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(32, 0, 32, 8),
                          child: Text(_saved!, style: TextStyle(color: p.textDim)),
                        ),
                      const GroupLabel('Presets'),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: RowGroup(
                          children: [
                            for (final MapEntry(key: name, value: (title, about))
                                in _presetWords.entries)
                              NavRow(
                                icon: Ic.layers,
                                label: title,
                                detail: about,
                                onTap: () => _save({}, preset: name),
                              ),
                          ],
                        ),
                      ),
                      const GroupLabel('When you message a busy agent'),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: RowGroup(
                          children: [
                            SwitchListTile.adaptive(
                              value: s['interrupt_policy'] == 'queue',
                              onChanged: (on) =>
                                  _save({'interrupt_policy': on ? 'queue' : 'interrupt'}),
                              title: Text(
                                'Wait until it finishes the task for the other agent',
                                style: TextStyle(color: p.text, fontSize: 15),
                              ),
                            ),
                            SwitchListTile.adaptive(
                              value: s['inner_needs_person'] == 'ask_me',
                              onChanged: (on) =>
                                  _save({'inner_needs_person': on ? 'ask_me' : 'ask_asker'}),
                              title: Text(
                                'Questions from work for another agent come to me',
                                style: TextStyle(color: p.text, fontSize: 15),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const GroupLabel('Tell me about'),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: RowGroup(
                          children: [
                            for (final MapEntry(key: kind, value: words) in _notifyWords.entries)
                              SwitchListTile.adaptive(
                                value: notify.contains(kind),
                                onChanged: (on) => _save({
                                  'notify': on
                                      ? [...notify, kind]
                                      : notify.where((n) => n != kind).toList(),
                                }),
                                title: Text(words, style: TextStyle(color: p.text, fontSize: 15)),
                              ),
                          ],
                        ),
                      ),
                      const GroupLabel('Limits'),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        child: RowGroup(
                          children: [
                            for (final (key, words) in const [
                              ('max_hops', 'Replies between agents per chain'),
                              ('wait_for_busy_minutes', 'Minutes a request waits'),
                              ('stale_after_hours', 'Hours before a task is stale'),
                              ('max_review_rounds', 'Review rounds before blocking'),
                              ('daily_bot_messages', 'Messages per agent per day'),
                            ])
                              NavRow(
                                icon: Ic.rule,
                                label: words,
                                value:
                                    '${s[key]}'
                                    '${_view!.source[key] == 'org' ? ' · org' : ''}',
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
