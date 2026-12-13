import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';

/// The kinds of memory, as the web's Memory pane names them.
const _kinds = <String, ({String label, String one, String hint})>{
  'preference': (label: 'Preferences', one: 'Preference', hint: 'How you like things done'),
  'person': (label: 'People', one: 'Person', hint: 'Contacts and how to reach them'),
  'fact': (label: 'Facts', one: 'Fact', hint: 'About you and your work'),
  'skill': (label: 'Skills', one: 'Skill', hint: 'Steps that worked before'),
  'episode': (label: 'Diary', one: 'Diary', hint: 'A line for every finished task'),
};

String _source(Memory m, Bot bot) {
  if (m.sourceKind == 'person') return 'Added by you';
  if (m.sourceKind == 'parent') {
    return 'Taught by ${m.sourceName.isEmpty ? 'its parent' : m.sourceName}';
  }
  if (m.kind == 'episode') return 'Diary';
  return 'Learned by ${bot.name}';
}

/// What a bot remembers about you and its work — editable, because a wrong memory is
/// worse than none. Pinned memories come first and are always in front of the bot.
class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key, required this.bot});
  final Bot bot;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  List<Memory>? _memories;
  String? _error;
  String _query = '';
  String? _kind;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final list = await _api.listMemories(widget.bot.id);
      if (mounted) {
        setState(() {
          _memories = list;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
    await _load();
  }

  List<Memory> get _visible {
    final q = _query.trim().toLowerCase();
    final list = (_memories ?? []).where((m) {
      if (_kind != null && m.kind != _kind) return false;
      return q.isEmpty || m.content.toLowerCase().contains(q);
    }).toList();
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (a.importance != b.importance) return b.importance - a.importance;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  Future<void> _edit([Memory? memory]) async {
    final fields = await showGlassSheet<Json>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _MemorySheet(memory: memory, kind: _kind),
    );
    if (fields == null) return;
    await _run(
      () => memory == null
          ? _api.addMemory(widget.bot.id, fields)
          : _api.editMemory(widget.bot.id, memory.id, fields),
    );
  }

  Future<void> _forgetAll() async {
    final p = Palette.of(context);
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget everything?'),
        content: Text(
          '${widget.bot.name} loses every memory, pinned ones too. This can’t be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Forget everything', style: TextStyle(color: p.danger)),
          ),
        ],
      ),
    );
    if (sure == true) await _run(() => _api.clearMemories(widget.bot.id));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final memories = _memories;
    final visible = _visible;
    final counts = <String, int>{};
    for (final m in memories ?? <Memory>[]) {
      counts[m.kind] = (counts[m.kind] ?? 0) + 1;
    }

    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Memory'),
          actions: [
            if (memories?.isNotEmpty ?? false)
              PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: (_) => _forgetAll(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'clear',
                    child: Text('Forget everything', style: TextStyle(color: p.danger)),
                  ),
                ],
              ),
          ],
        ),
        floatingActionButton: memories == null
            ? null
            : FloatingActionButton(
                tooltip: 'Add a memory',
                backgroundColor: p.accent,
                foregroundColor: p.onAccent,
                onPressed: () {
                  tap();
                  _edit();
                },
                child: const Icon(Ic.add),
              ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: memories == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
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
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    color: p.text,
                    backgroundColor: p.raised,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        4,
                        16,
                        MediaQuery.paddingOf(context).bottom + 96,
                      ),
                      children: [
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Notice(_error!),
                          ),
                        GlassField(
                          child: TextField(
                            onChanged: (v) => setState(() => _query = v),
                            textInputAction: TextInputAction.search,
                            style: TextStyle(color: p.text, fontSize: 16),
                            decoration:
                                fieldDecoration(
                                  context,
                                  hint: 'Search memories',
                                  pill: true,
                                ).copyWith(
                                  prefixIcon: Icon(Ic.search, color: p.textFaint, size: 20),
                                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                                ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _KindChip(
                              label: 'All · ${memories.length}',
                              selected: _kind == null,
                              onTap: () => setState(() => _kind = null),
                            ),
                            for (final MapEntry(:key, :value) in _kinds.entries)
                              if ((counts[key] ?? 0) > 0)
                                _KindChip(
                                  label: '${value.label} · ${counts[key]}',
                                  selected: _kind == key,
                                  onTap: () => setState(() => _kind = _kind == key ? null : key),
                                ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        if (memories.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: Column(
                              spacing: 10,
                              children: [
                                Icon(Ic.psychologyOutlined, size: 44, color: p.textFaint),
                                Text(
                                  'Nothing remembered yet',
                                  style: TextStyle(
                                    color: p.text,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${widget.bot.name} keeps what it learns about you and your work here. Add something it should always know.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: p.textDim, fontSize: 15, height: 1.45),
                                ),
                              ],
                            ),
                          )
                        else if (visible.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: Text(
                              'Nothing matches.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.textFaint, fontSize: 16),
                            ),
                          )
                        else
                          for (final m in visible)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: RiseIn(
                                key: ValueKey(m.id),
                                child: _MemoryCard(
                                  memory: m,
                                  source: _source(m, widget.bot),
                                  onEdit: () => _edit(m),
                                  onPin: () => _run(
                                    () =>
                                        _api.editMemory(widget.bot.id, m.id, {'pinned': !m.pinned}),
                                  ),
                                  onDelete: () =>
                                      _run(() => _api.deleteMemory(widget.bot.id, m.id)),
                                ),
                              ),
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

class _KindChip extends StatelessWidget {
  const _KindChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.accent : p.raised,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            tap();
            onTap();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    color: selected ? p.onAccent : p.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MemoryCard extends StatelessWidget {
  const _MemoryCard({
    required this.memory,
    required this.source,
    required this.onEdit,
    required this.onPin,
    required this.onDelete,
  });
  final Memory memory;
  final String source;
  final VoidCallback onEdit;
  final VoidCallback onPin;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = memory;
    final recalled = m.recallCount == 0
        ? 'Never recalled'
        : 'Recalled ${m.recallCount} time${m.recallCount == 1 ? '' : 's'}';
    return GlassCard(
      strong: m.pinned,
      child: InkWell(
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_kinds[m.kind]?.one ?? m.kind} · ${'●' * m.importance}${'○' * (5 - m.importance).clamp(0, 5)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textFaint,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: m.pinned ? 'Unpin' : 'Pin',
                    icon: Icon(
                      m.pinned ? Ic.pushPin : Ic.pushPinOutlined,
                      size: 20,
                      color: m.pinned ? p.text : p.textFaint,
                    ),
                    onPressed: () {
                      tap();
                      onPin();
                    },
                  ),
                  IconButton(
                    tooltip: 'Forget this',
                    icon: Icon(Ic.deleteOutline, size: 20, color: p.textFaint),
                    onPressed: () {
                      tap();
                      onDelete();
                    },
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text(
                  m.content,
                  style: TextStyle(color: p.text, fontSize: 15.5, height: 1.4),
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(right: 12, bottom: 4),
                child: Text(
                  '$source · $recalled · ${timeAgo(m.updatedAt)}',
                  style: TextStyle(color: p.textFaint, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Add or change one memory: what it says, its kind, how much it matters, and pinned.
class _MemorySheet extends StatefulWidget {
  const _MemorySheet({this.memory, this.kind});
  final Memory? memory;
  final String? kind;

  @override
  State<_MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends State<_MemorySheet> {
  late final _text = TextEditingController(text: widget.memory?.content ?? '');
  late String _kind = widget.memory?.kind ?? widget.kind ?? 'preference';
  late int _importance = widget.memory?.importance ?? 3;
  late bool _pinned = widget.memory?.pinned ?? false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.memory == null ? 'Add a memory' : 'Edit memory',
                style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _text,
                autofocus: widget.memory == null,
                minLines: 2,
                maxLines: 6,
                onChanged: (_) => setState(() {}),
                style: TextStyle(color: p.text, fontSize: 16),
                decoration: fieldDecoration(context, hint: 'What should it remember?'),
              ),
              const SectionLabel('Kind'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(:key, :value) in _kinds.entries)
                    _KindChip(
                      label: value.one,
                      selected: _kind == key,
                      onTap: () => setState(() => _kind = key),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(
                  _kinds[_kind]?.hint ?? '',
                  style: TextStyle(color: p.textFaint, fontSize: 13),
                ),
              ),
              const SectionLabel('Importance'),
              Semantics(
                label: 'Importance $_importance of 5',
                child: Row(
                  children: [
                    for (var i = 1; i <= 5; i++)
                      IconButton(
                        tooltip: 'Importance $i',
                        icon: Icon(
                          i <= _importance ? Icons.circle : Ic.circleOutlined,
                          size: 18,
                          color: i <= _importance ? p.text : p.textFaint,
                        ),
                        onPressed: () {
                          tap();
                          setState(() => _importance = i);
                        },
                      ),
                  ],
                ),
              ),
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                value: _pinned,
                onChanged: (v) => setState(() => _pinned = v),
                title: Text('Pinned', style: TextStyle(color: p.text)),
                subtitle: Text(
                  'Always in front of the agent, not only when it seems relevant',
                  style: TextStyle(color: p.textFaint, fontSize: 13),
                ),
              ),
              const SizedBox(height: 12),
              PillButton(
                label: widget.memory == null ? 'Add memory' : 'Save',
                onPressed: _text.text.trim().isEmpty
                    ? null
                    : () => Navigator.pop<Json>(context, {
                        'content': _text.text.trim(),
                        'kind': _kind,
                        'importance': _importance,
                        'pinned': _pinned,
                      }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
