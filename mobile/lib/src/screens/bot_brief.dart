import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/rows.dart';

const _fields = ['mission', 'duties', 'boundaries', 'style', 'escalation', 'notes'];
const _lists = {'duties', 'boundaries'};

const fieldNames = {
  'mission': 'Mission',
  'duties': 'Responsibilities',
  'boundaries': 'Boundaries',
  'style': 'Working style',
  'escalation': 'When to ask',
  'notes': 'Standing notes',
};

/// The bot's primary instruction. It reads this before every step and it outranks
/// everything else you tell it. The bot itself, and the bot that created it, may revise
/// it as the job changes; every revision — theirs or yours — is listed with who made it
/// and why, and can be restored.
class BotBriefScreen extends StatefulWidget {
  const BotBriefScreen({super.key, required this.bot});
  final Bot bot;

  @override
  State<BotBriefScreen> createState() => _BotBriefScreenState();
}

class _BotBriefScreenState extends State<BotBriefScreen> {
  late Bot _bot = widget.bot;
  late final _text = {
    for (final f in _fields) f: TextEditingController(text: _valueOf(widget.bot.brief, f)),
  };
  List<BriefRevision>? _revisions;
  bool _busy = false;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  /// Lines are edited as text so a new, still-empty line survives typing; blank lines
  /// are dropped when it saves.
  static String _valueOf(Json brief, String field) {
    final v = brief[field];
    if (v is List) return v.whereType<String>().join('\n');
    return v is String ? v : '';
  }

  Json get _form => {
    for (final f in _fields)
      f: _lists.contains(f)
          ? [
              for (final l in _text[f]!.text.split('\n'))
                if (l.trim().isNotEmpty) l.trim(),
            ]
          : _text[f]!.text.trim(),
  };

  bool get _dirty =>
      [for (final f in _fields) _valueOf(_form, f) != _valueOf(_bot.brief, f).trim()].any((d) => d);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRevisions());
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadRevisions() async {
    try {
      final list = await _api.listRevisions(_bot.id);
      if (mounted) setState(() => _revisions = list);
    } on ApiError {
      if (mounted) setState(() => _revisions = const []);
    }
  }

  void _fill(Bot bot) {
    _bot = bot;
    for (final f in _fields) {
      _text[f]!.text = _valueOf(bot.brief, f);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _save() => _run(() async {
    await _api.updateBot(_bot.id, {'brief': _form});
    final bot = await _api.getBot(_bot.id);
    if (!mounted) return;
    setState(() => _fill(bot));
    await _loadRevisions();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Brief saved')));
    }
  });

  Future<void> _lock(bool locked) => _run(() async {
    await _api.updateBot(_bot.id, {'brief_locked': locked});
    final bot = await _api.getBot(_bot.id);
    if (mounted) setState(() => _bot = bot);
  });

  Future<void> _restore(BriefRevision r) async {
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Restore revision ${r.rev}?'),
        content: const Text('It becomes the brief again, as a new revision. Nothing is lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restore')),
        ],
      ),
    );
    if (sure != true) return;
    await _run(() async {
      final bot = await _api.restoreRevision(_bot.id, r.rev);
      if (!mounted) return;
      setState(() => _fill(bot));
      await _loadRevisions();
    });
  }

  String _editor(BriefRevision r) => switch (r.editorKind) {
    'person' => r.editorName.isEmpty ? 'You' : r.editorName,
    'self' => '${r.editorName.isEmpty ? 'The agent' : r.editorName} (itself)',
    _ => '${r.editorName.isEmpty ? 'Its parent agent' : r.editorName} (parent)',
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget field(String f, String hint, {int lines = 2}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel('${fieldNames[f]}${_lists.contains(f) ? ' · one per line' : ''}'),
        TextField(
          controller: _text[f],
          minLines: lines,
          maxLines: 10,
          onChanged: (_) => setState(() {}),
          style: TextStyle(color: p.text, fontSize: 16, height: 1.4),
          decoration: fieldDecoration(context, hint: hint),
        ),
      ],
    );
    final revisions = _revisions;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(leadingWidth: 64, leading: const GlassBack(), title: const Text('Brief')),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.paddingOf(context).bottom + 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Text(
                  '${_bot.name} reads this before every step, and it outranks everything else you tell it.'
                  '${_bot.briefLocked ? '' : ' It can revise it as the job changes; every change is kept below.'}',
                  style: TextStyle(color: p.textDim, fontSize: 14.5, height: 1.45),
                ),
                field('mission', 'e.g. Keep my travel organised: find, compare and hold bookings.'),
                field('duties', 'e.g. Find flights and hotels', lines: 3),
                field('boundaries', 'e.g. Never pay for anything without asking me', lines: 3),
                field('style', 'e.g. Short answers, lead with the result'),
                field('escalation', 'e.g. Before spending over \$100'),
                field('notes', '', lines: 3),
                const SizedBox(height: 14),
                RowGroup(
                  children: [
                    SwitchListTile.adaptive(
                      value: _bot.briefLocked,
                      onChanged: _busy ? null : _lock,
                      title: const Text('Only I can change this brief'),
                      subtitle: Text(
                        'The agent is refused if it tries to revise it.',
                        style: TextStyle(color: p.textFaint, fontSize: 13),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
                PillButton(label: 'Save brief', busy: _busy, onPressed: _dirty ? _save : null),
                const SectionLabel('History'),
                if (revisions == null)
                  const Center(
                    child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()),
                  )
                else if (revisions.isEmpty)
                  Text('No changes yet.', style: TextStyle(color: p.textFaint, fontSize: 14.5))
                else
                  RowGroup(
                    children: [
                      for (final (i, r) in revisions.indexed)
                        ListTile(
                          title: Text(
                            '${_editor(r)} · ${timeAgo(r.createdAt)}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.text, fontSize: 15),
                          ),
                          subtitle: Text(
                            [
                              if (r.changed.isNotEmpty)
                                'Changed ${r.changed.map((c) => (fieldNames[c] ?? c).toLowerCase()).join(', ')}',
                              if (r.reason.isNotEmpty) '“${r.reason}”',
                            ].join(' · '),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.textFaint, fontSize: 13),
                          ),
                          // The newest is what the brief is now.
                          trailing: i == 0
                              ? Text('Current', style: TextStyle(color: p.textFaint, fontSize: 13))
                              : TextButton(
                                  onPressed: _busy ? null : () => _restore(r),
                                  child: Text('Restore', style: TextStyle(color: p.text)),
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
