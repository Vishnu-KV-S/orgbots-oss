import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import 'home.dart' show Segments;

/// Who a skill is for, in a few words: "Every agent", "Scout", "Scout and 2 more".
String scopeLabel(Skill skill, List<Bot> bots) {
  if (skill.botIds.isEmpty) return 'Every agent';
  final names = [for (final id in skill.botIds) ?bots.where((b) => b.id == id).firstOrNull?.name];
  if (names.isEmpty) return 'An agent that was deleted';
  return names.length <= 2 ? names.join(' and ') : '${names.first} and ${names.length - 1} more';
}

/// The team's skills: written-down ways of doing a job that its agents follow, called
/// as `/name` in a message. Each is for every agent or for the agents it names; an
/// agent's prompt lists its own first. A skill written up from a demonstration starts as
/// a draft: read it, fix what was an accident of how you clicked, and mark it ready —
/// until then no agent is offered it. "Browse" installs ready-made ones.
class SkillsScreen extends StatefulWidget {
  const SkillsScreen({super.key, this.current});

  /// The agent it was opened from, if any: the list can show only what it can use.
  final Bot? current;

  @override
  State<SkillsScreen> createState() => _SkillsScreenState();
}

class _SkillsScreenState extends State<SkillsScreen> {
  List<Skill>? _skills;
  List<MarketSkill>? _market;

  /// Every agent, to name who a skill is for and to pick them in the editor.
  List<Bot> _bots = const [];

  /// Only the skills [SkillsScreen.current] can use.
  late bool _only = widget.current != null;
  String? _error;
  int _tab = 0;
  String? _installing;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final (skills, bots) = await (_api.listSkills(), _api.listBots()).wait;
      if (mounted) {
        setState(() {
          _skills = skills;
          _bots = bots;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _loadMarket() async {
    try {
      final market = await _api.listMarketplace();
      if (mounted) setState(() => _market = market);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _install(MarketSkill m) async {
    setState(() => _installing = m.key);
    try {
      await _api.installSkill(m.key);
      _toast('Installed /${m.name}');
      await Future.wait([_load(), _loadMarket()]);
    } on ApiError catch (e) {
      _toast('Couldn’t install: ${e.message}');
    } finally {
      if (mounted) setState(() => _installing = null);
    }
  }

  Future<void> _edit([Skill? skill]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SkillEditor(skill: skill, bots: _bots, current: widget.current),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _open(Skill skill) async {
    final action = await showGlassSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _SkillSheet(skill: skill),
    );
    if (!mounted || action == null) return;
    try {
      switch (action) {
        case 'ready':
          await _api.updateSkill(skill.id, {'status': 'ready'});
          _toast('Agents can use /${skill.name} now');
        case 'edit':
          await _edit(skill);
          return;
        case 'delete':
          final p = Palette.of(context);
          final sure = await showGlassDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text('Delete /${skill.name}?'),
              content: const Text('No agent will be able to use it.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text('Delete', style: TextStyle(color: p.danger)),
                ),
              ],
            ),
          );
          if (sure != true) return;
          await _api.deleteSkill(skill.id);
      }
    } on ApiError catch (e) {
      _toast('Couldn’t change: ${e.message}');
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Skills'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: GlassButton(icon: Ic.add, tooltip: 'New skill', onPressed: () => _edit()),
            ),
          ],
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Segments(
                    labels: const ['Yours', 'Browse'],
                    selected: _tab,
                    onChanged: (i) {
                      setState(() => _tab = i);
                      if (i == 1 && _market == null) _loadMarket();
                    },
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _tab == 0 ? _load : _loadMarket,
                    color: p.text,
                    backgroundColor: p.raised,
                    child: _tab == 0 ? _yours(p) : _browse(p),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _loading() => ListView(
    children: [
      Padding(
        padding: const EdgeInsets.all(32),
        child: Center(child: _error == null ? const CircularProgressIndicator() : Notice(_error!)),
      ),
    ],
  );

  Widget _yours(Palette p) {
    final all = _skills;
    if (all == null) return _loading();
    final current = widget.current;
    final skills = _only && current != null ? all.where((s) => s.isFor(current.id)).toList() : all;
    final drafts = all.where((s) => s.status == 'draft').length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        if (_error != null) Notice(_error!),
        if (drafts > 0)
          Notice(
            '$drafts draft${drafts == 1 ? '' : 's'} to review — agents don’t use a draft until you mark it ready.',
            error: false,
          ),
        if (current != null)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: !_only,
                  onSelected: (_) => setState(() => _only = false),
                ),
                ChoiceChip(
                  label: Text('${current.name} can use'),
                  selected: _only,
                  onSelected: (_) => setState(() => _only = true),
                ),
              ],
            ),
          ),
        if (all.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Text(
              'No skills yet. Write one, browse ready-made ones, or show an agent how on its screen.',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textFaint, fontSize: 15, height: 1.45),
            ),
          )
        else if (skills.isEmpty && current != null)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Text(
              'No skills are for ${current.name} yet.',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textFaint, fontSize: 15, height: 1.45),
            ),
          ),
        for (final s in skills)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            onTap: () {
              tap();
              _open(s);
            },
            leading: Icon(
              s.status == 'draft' ? Ic.editNote : Ic.skills,
              color: p.textDim,
            ),
            title: Text(
              s.title.isEmpty ? '/${s.name}' : s.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              [
                '/${s.name}',
                if (s.status == 'draft') 'Draft',
                scopeLabel(s, _bots),
                _sourceLabel(s.source),
                if (s.useCount > 0) 'used ${s.useCount}×',
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textFaint, fontSize: 13),
            ),
            trailing: Icon(Ic.chevronRight, color: p.textFaint),
          ),
      ],
    );
  }

  Widget _browse(Palette p) {
    final market = _market;
    if (market == null) return _loading();
    final categories = <String, List<MarketSkill>>{};
    for (final m in market) {
      categories.putIfAbsent(m.category.isEmpty ? 'Other' : m.category, () => []).add(m);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        for (final MapEntry(key: category, value: list) in categories.entries) ...[
          SectionLabel(category),
          for (final m in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: glassCard(p),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Text(
                      m.title,
                      style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    if (m.blurb.isNotEmpty)
                      Text(m.blurb, style: TextStyle(color: p.textDim, fontSize: 14, height: 1.4)),
                    const SizedBox(height: 4),
                    m.installed
                        ? Row(
                            spacing: 6,
                            children: [
                              Icon(Ic.check, size: 18, color: p.textDim),
                              Text('Installed', style: TextStyle(color: p.textDim)),
                            ],
                          )
                        : PillButton(
                            label: 'Install',
                            kind: ButtonKind.secondary,
                            busy: _installing == m.key,
                            onPressed: _installing == null ? () => _install(m) : null,
                          ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}

String _sourceLabel(String source) => switch (source) {
  'bot' => 'by an agent',
  'template' => 'came with a template',
  'demonstration' => 'from a demonstration',
  'marketplace' => 'installed',
  _ => 'by you',
};

/// A skill, read in full, with what can be done to it.
class _SkillSheet extends StatelessWidget {
  const _SkillSheet({required this.skill});
  final Skill skill;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = skill;
    Widget part(String label, String text) => text.trim().isEmpty
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionLabel(label),
              Text(text, style: TextStyle(color: p.text, fontSize: 15, height: 1.45)),
            ],
          );
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => SafeArea(
        child: ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            Text(
              s.title.isEmpty ? '/${s.name}' : s.title,
              style: TextStyle(color: p.text, fontSize: 21, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              [
                '/${s.name}',
                if (s.status == 'draft') 'Draft',
                if (s.updatedByName.isNotEmpty) 'edited by ${s.updatedByName}',
                timeAgo(s.updatedAt),
              ].join(' · '),
              style: TextStyle(color: p.textFaint, fontSize: 13),
            ),
            if (s.status == 'draft' && s.source == 'demonstration') ...[
              const SizedBox(height: 12),
              const Notice(
                'Written from a demonstration. Make the steps general (what to look for, not where you happened to click), then mark it ready.',
                error: false,
              ),
            ],
            part('When to use it', s.when),
            part('Inputs', s.inputs),
            if (s.steps.isNotEmpty) ...[
              const SectionLabel('Steps'),
              for (final (i, step) in s.steps.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 26,
                        child: Text('${i + 1}.', style: TextStyle(color: p.textFaint)),
                      ),
                      Expanded(
                        child: Text(
                          step,
                          style: TextStyle(color: p.text, fontSize: 15, height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            part('Checks', s.checks),
            part('Output', s.output),
            part('Approvals', s.approvals),
            const SizedBox(height: 20),
            Column(
              spacing: 10,
              children: [
                if (s.status == 'draft')
                  PillButton(
                    label: 'Mark ready',
                    icon: Ic.check,
                    onPressed: () => Navigator.pop(context, 'ready'),
                  ),
                PillButton(
                  label: 'Edit',
                  kind: ButtonKind.secondary,
                  icon: Ic.editOutlined,
                  onPressed: () => Navigator.pop(context, 'edit'),
                ),
                PillButton(
                  label: 'Delete',
                  kind: ButtonKind.danger,
                  icon: Ic.deleteOutline,
                  onPressed: () => Navigator.pop(context, 'delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Write a skill, or change one: its title, when to use it, and its steps, one a line.
/// The rest of a skill (inputs, checks, output) is kept as it was.
class SkillEditor extends StatefulWidget {
  const SkillEditor({super.key, this.skill, this.bots = const [], this.current});
  final Skill? skill;

  /// Every agent, to choose who it is for; [current] is the one it was opened from.
  final List<Bot> bots;
  final Bot? current;

  @override
  State<SkillEditor> createState() => _SkillEditorState();
}

class _SkillEditorState extends State<SkillEditor> {
  late final _title = TextEditingController(text: widget.skill?.title ?? '');
  late final _when = TextEditingController(text: widget.skill?.when ?? '');
  late final _steps = TextEditingController(text: widget.skill?.steps.join('\n') ?? '');
  late bool _ready = (widget.skill?.status ?? 'ready') == 'ready';

  /// The agents it is for; empty is every agent.
  late List<String> _scope = [...?widget.skill?.botIds];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _when.dispose();
    _steps.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) {
      setState(() => _error = 'Give it a title');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final fields = {
      'title': _title.text.trim(),
      'when': _when.text.trim(),
      'steps': [
        for (final line in _steps.text.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ],
      'status': _ready ? 'ready' : 'draft',
      'bot_ids': _scope,
    };
    try {
      final api = SessionScope.read(context).api;
      final skill = widget.skill;
      if (skill == null) {
        await api.createSkill({
          'inputs': '',
          'checks': '',
          'output': '',
          'approvals': '',
          ...fields,
        });
      } else {
        await api.updateSkill(skill.id, fields);
      }
      if (mounted) Navigator.pop(context, true);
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
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: Text(widget.skill == null ? 'New skill' : 'Edit skill'),
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const SectionLabel('Title'),
                TextField(
                  controller: _title,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(color: p.text),
                  decoration: fieldDecoration(context, hint: 'Write the weekly report'),
                ),
                const SectionLabel('When to use it'),
                TextField(
                  controller: _when,
                  maxLines: null,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(color: p.text),
                  decoration: fieldDecoration(context, hint: 'Every Friday, or when asked'),
                ),
                const SectionLabel('Steps, one a line'),
                TextField(
                  controller: _steps,
                  minLines: 4,
                  maxLines: null,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(color: p.text, height: 1.4),
                  decoration: fieldDecoration(context, hint: 'Collect the week’s changes'),
                ),
                const SizedBox(height: 8),
                MergeSemantics(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Ready: agents may use it',
                          style: TextStyle(color: p.text, fontSize: 15),
                        ),
                      ),
                      Switch.adaptive(value: _ready, onChanged: (v) => setState(() => _ready = v)),
                    ],
                  ),
                ),
                const SectionLabel('Who can use it'),
                _ScopePicker(
                  value: _scope,
                  bots: widget.bots,
                  current: widget.current,
                  onChanged: (ids) => setState(() => _scope = ids),
                ),
                if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
                const SizedBox(height: 20),
                PillButton(label: 'Save', busy: _busy, onPressed: _save),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Every agent, or the ones ticked. Narrowing keeps a skill out of the other agents'
/// prompts entirely; widening it back is one tap.
class _ScopePicker extends StatelessWidget {
  const _ScopePicker({
    required this.value,
    required this.bots,
    required this.current,
    required this.onChanged,
  });
  final List<String> value;
  final List<Bot> bots;
  final Bot? current;
  final ValueChanged<List<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final some = value.isNotEmpty;
    final choosable = bots.where((b) => !b.hidden || value.contains(b.id)).toList();
    final style = TextStyle(color: p.text, fontSize: 15);
    return GlassCard(
      child: RadioGroup<bool>(
        groupValue: some,
        onChanged: (v) {
          if (v == true && !some && choosable.isNotEmpty) {
            onChanged([current?.id ?? choosable.first.id]);
          } else if (v == false) {
            onChanged(const []);
          }
        },
        child: Column(
          children: [
            RadioListTile<bool>.adaptive(value: false, title: Text('Every agent', style: style)),
            RadioListTile<bool>.adaptive(
              value: true,
              enabled: choosable.isNotEmpty,
              title: Text('Only the agents I choose — the others never see it', style: style),
            ),
            if (some)
              for (final b in choosable)
                CheckboxListTile.adaptive(
                  contentPadding: const EdgeInsets.only(left: 40, right: 16),
                  value: value.contains(b.id),
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(b.parentBotId == null ? b.name : '${b.name} · helper', style: style),
                  onChanged: (on) => onChanged(
                    on == true ? [...value, b.id] : value.where((id) => id != b.id).toList(),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
