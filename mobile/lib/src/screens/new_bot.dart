import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/snapshots.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/rows.dart';
import '../widgets/icons.dart';
import '../widgets/kit_review.dart';
import '../widgets/look_designer.dart';
import '../widgets/motion.dart';
import 'billing.dart' show showPlanLimit;

/// A starting point: one of the server's gallery templates (`key` set), or — against a
/// server too old to have a gallery — one of the app's own few.
typedef _Start = ({
  String? key,
  String name,
  String label,
  String blurb,
  String description,
  String avatar,
  Json appearance,
  String? mood,
  String kit,
  Json? brief,
  // Where a gallery template stands: published, pending (waiting for an admin) or hidden.
  String status,
  bool builtIn,
  String publishedBy,
  // The gallery shelf it is on; '' for the custom start and the app's own few.
  String category,
});

/// "2 skills · 1 routine": what a gallery template's kit brings, as its card says it.
String _kitLine(Json card) {
  final kit = (card['kit'] as Json?) ?? const {};
  final team = (card['team'] as List?)?.length ?? 0;
  String count(int n, String one, String many) => n == 1 ? '1 $one' : '$n $many';
  return [
    if (team > 0) count(team, 'helper', 'helpers'),
    if ((kit['skills'] as int? ?? 0) > 0) count(kit['skills'] as int, 'skill', 'skills'),
    if ((kit['routines'] as int? ?? 0) > 0) count(kit['routines'] as int, 'routine', 'routines'),
  ].join(' · ');
}

_Start _fromCard(Json card) => (
  key: card['key'] as String,
  name: card['name'] as String,
  label: (card['label'] as String?) ?? '',
  blurb: (card['blurb'] as String?) ?? '',
  description: (card['description'] as String?) ?? '',
  avatar: (card['avatar'] as String?) ?? '',
  appearance: (card['appearance'] as Json?) ?? presets['Telly']!,
  mood: card['mood'] as String?,
  kit: _kitLine(card),
  brief: null,
  status: (card['status'] as String?) ?? 'published',
  builtIn: card['built_in'] != false,
  publishedBy: (card['published_by_name'] as String?) ?? '',
  category: (card['category'] as String?) ?? '',
);

/// A blank start: the person writes who the agent is and what it is for.
_Start _custom(String level) => (
  key: null,
  name: 'Custom agent',
  label: '',
  blurb: level == 'main'
      ? 'Start from scratch: an agent above all of your projects'
      : 'Start from scratch: an agent for this project',
  description: '',
  avatar: '',
  appearance: randomAppearance('custom-$level'),
  mood: 'thinking',
  kit: '',
  brief: const {'mission': ''},
  status: 'published',
  builtIn: true,
  publishedBy: '',
  category: '',
);

final List<_Start> _builtIn = [
  for (final t in botTemplates)
    (
      key: null,
      name: t.name,
      label: t.label,
      blurb: t.blurb,
      description: t.description,
      avatar: t.avatar,
      // A blank bot's row shows a head of its own; the others, their template's.
      appearance: t.name == 'Assistant' ? randomAppearance('assistant') : presets[t.preset]!,
      mood: null,
      kit: '',
      brief: t.brief,
      status: 'published',
      builtIn: true,
      publishedBy: '',
      category: '',
    ),
];

/// Hire a bot, as the web's "Create a new bot" does, in two steps on one sheet: pick a
/// starting point from cards whose heads are alive, each in its own mood, then design
/// its head with the live designer and say who it is and what it's for.
///
/// The starting points are the server's gallery (`/v1/templates/catalogue`), the same
/// one the web app shows, and a gallery bot is made through the template import, so it
/// comes with its kit — skills, paused routines, approval rules — exactly as on the web.
/// Against a server too old to have a gallery, the app's own few are made the old way.
///
/// An agent is made at one of two levels. With no [projectId] it is a **main** agent,
/// above every project, picked from the gallery's main-level shelves; with one it is a
/// **project** agent made in that project, from the project-level shelves. Either may
/// start from scratch instead.
class NewBotScreen extends StatefulWidget {
  const NewBotScreen({super.key, this.projectId, this.projectName});

  /// The project to make the agent in; null for a main agent.
  final String? projectId;
  final String? projectName;

  String get level => projectId == null ? 'main' : 'project';

  /// Rises from the bottom as a sheet; the bot made, if one was.
  static Future<Bot?> show(BuildContext context, {String? projectId, String? projectName}) =>
      showPageSheet<Bot>(
        context,
        (_, _) => NewBotScreen(projectId: projectId, projectName: projectName),
      );

  @override
  State<NewBotScreen> createState() => _NewBotScreenState();
}

/// What each template's head is doing on its card, so the row is alive and shows off
/// what the heads can do.
const _cardMoods = ['browsing', 'thinking', 'typing', 'speaking', 'happy'];

class _NewBotScreenState extends State<NewBotScreen> {
  /// The starting points; null while the gallery loads.
  List<_Start>? _starts;

  /// The gallery's shelves at this level, in order: id to label.
  Map<String, String> _shelves = const {};

  /// The template picked; null while choosing.
  int? _chosen;
  Json _look = const {};
  final _name = TextEditingController();
  final _label = TextEditingController();
  final _description = TextEditingController();
  final _mission = TextEditingController();

  /// Owners and admins approve, hide and remove gallery templates.
  bool _canReview = false;

  /// The chosen template's brief: a gallery one's once its kit has loaded.
  Json? _brief;

  /// The chosen gallery template's kit, and what the person switched off in it.
  Json? _kit;
  KitChoices _choices = const KitChoices();
  bool _loadingKit = false;
  bool _reviewing = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    List<_Start> starts;
    var canReview = false;
    var shelves = <String, String>{};
    try {
      // The server sends what this person may see at this level: everything to an
      // admin, else what is published and their own that waits for approval.
      final gallery = await SessionScope.read(context).api.catalogue(level: widget.level);
      starts = gallery.templates.map(_fromCard).toList();
      canReview = gallery.canReview;
      shelves = {
        for (final c in gallery.categories) c['id'] as String: (c['label'] as String?) ?? '',
      };
      // Shelf by shelf, in the server's order; a template keeps its place on its shelf.
      final order = shelves.keys.toList();
      int rank(_Start t) {
        final at = order.indexOf(t.category);
        return at < 0 ? order.length : at;
      }

      final ranked = [for (final (i, t) in starts.indexed) (i, t)]
        ..sort((a, b) {
          final byShelf = rank(a.$2).compareTo(rank(b.$2));
          return byShelf != 0 ? byShelf : a.$1.compareTo(b.$1);
        });
      starts = [for (final (_, t) in ranked) t];
      if (starts.isEmpty) starts = _builtIn;
    } on ApiError {
      // An older server has no gallery: the app's own few, made the old way.
      starts = _builtIn;
    }
    if (!mounted) return;
    setState(() {
      _starts = [_custom(widget.level), ...starts];
      _shelves = shelves;
      _canReview = canReview;
    });
  }

  @override
  void dispose() {
    for (final c in [_name, _label, _description, _mission]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _choose(int i) async {
    final starts = _starts;
    if (starts == null) return;
    tap();
    final t = starts[i];
    setState(() {
      _chosen = i;
      // The custom start and the app's blank one get a head of their own.
      final blank = t.key == null && (t.name == 'Assistant' || t.label.isEmpty);
      _look = blank
          ? randomAppearance(DateTime.now().microsecondsSinceEpoch.toString())
          : {...t.appearance};
      _name.text = t.key == null && t.label.isEmpty ? '' : t.name;
      _label.text = t.label;
      _description.text = t.description;
      _brief = t.brief;
      _mission.text = (t.brief?['mission'] as String?) ?? '';
      _kit = null;
      _choices = const KitChoices();
      _error = null;
      _loadingKit = t.key != null;
    });
    final key = t.key;
    if (key == null) return;
    try {
      final kit = await SessionScope.read(context).api.catalogueTemplate(key);
      if (!mounted || _chosen != i) return;
      final brief = ((kit['template'] as Json?)?['brief'] as Json?) ?? <String, dynamic>{};
      setState(() {
        _brief = brief;
        // The person may have started typing while the kit loaded; keep what they wrote.
        if (_mission.text.trim().isEmpty) _mission.text = (brief['mission'] as String?) ?? '';
        _kit = kit;
        _loadingKit = false;
      });
    } on ApiError catch (e) {
      if (mounted && _chosen == i) {
        setState(() {
          _error = e.message;
          _loadingKit = false;
        });
      }
    }
  }

  /// An admin's say over the chosen gallery template: approve or show it (`published`),
  /// or take it out (`hidden`); or, with [remove], drop one published here for good.
  Future<void> _review(String status, {bool remove = false}) async {
    final t = _starts![_chosen!];
    final key = t.key!;
    if (remove) {
      final p = Palette.of(context);
      final sure = await showGlassDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Remove ${t.name} from the gallery?'),
          content: const Text('Agents already made from it stay as they are.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Remove', style: TextStyle(color: p.danger)),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    setState(() {
      _reviewing = true;
      _error = null;
    });
    try {
      final api = SessionScope.read(context).api;
      if (remove) {
        await api.removeTemplate(key);
      } else {
        await api.reviewTemplate(key, status);
      }
      await _load();
      if (!mounted) return;
      // Back to the gallery when it is gone; else stay on it, as it now stands.
      final at = _starts!.indexWhere((s) => s.key == key);
      setState(() {
        _reviewing = false;
        if (at < 0) {
          _chosen = null;
        } else {
          _chosen = at;
        }
      });
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _reviewing = false;
        });
      }
    }
  }

  void _back() {
    if (_chosen == null) {
      Navigator.of(context).maybePop();
    } else {
      setState(() => _chosen = null);
    }
  }

  Future<void> _create() async {
    final t = _starts![_chosen!];
    setState(() {
      _busy = true;
      _error = null;
    });
    final brief = {...?_brief, 'mission': _mission.text.trim()};
    try {
      final api = SessionScope.read(context).api;
      // A gallery bot goes through the import, with the person's edits over the
      // template's, so it arrives with its kit; an app template is made directly.
      final bot = t.key != null
          ? await api.importTemplate({
              'catalog': t.key,
              'name': _name.text.trim(),
              'label': _label.text.trim(),
              'description': _description.text.trim(),
              'appearance': _look,
              'brief': brief,
              ..._choices.toImport(),
              if (widget.projectId != null) 'project_id': widget.projectId,
            })
          : await api.createBot({
              'name': _name.text.trim(),
              'label': _label.text.trim(),
              'description': _description.text.trim(),
              'avatar': t.avatar,
              'appearance': _look,
              'brief': brief,
              if (widget.projectId == null) 'kind': 'main',
              if (widget.projectId != null) 'project_id': widget.projectId,
            });
      if (mounted) closeSheet(context, bot);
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

  @override
  Widget build(BuildContext context) {
    final picking = _chosen == null;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: SheetHeader(
        title: picking
            ? (widget.projectId == null ? 'New main agent' : 'New project agent')
            : 'Design ${_name.text.trim().isEmpty ? 'your agent' : _name.text.trim()}',
        // In the designer, the round button goes back to the templates.
        onClose: picking ? null : _back,
        action: picking
            ? null
            : GlassButton(
                outlined: true,
                icon: Ic.check,
                tooltip: 'Create agent',
                onPressed: _ready ? _create : null,
              ),
      ),
      body: SoftEdges(
        overSheet: true,
        topFade: 76,
        bottom: false,
        child: PopScope(
          // Back from the designer goes to the templates, not out of the sheet.
          canPop: picking,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _back();
          },
          child: Readable(
            child: AnimatedSwitcher(
              duration: Motion.base,
              switchInCurve: Motion.ease,
              switchOutCurve: Motion.ease,
              transitionBuilder: (child, a) => FadeTransition(
                opacity: a,
                child: SlideTransition(
                  position: Tween(
                    begin: Offset(child.key == const ValueKey('templates') ? -0.06 : 0.06, 0),
                    end: Offset.zero,
                  ).animate(a),
                  child: child,
                ),
              ),
              child: picking ? _templates(context) : _designer(context),
            ),
          ),
        ),
      ),
    );
  }

  /// Whether Create can be pressed: a name, the kit loaded, a template that is in the
  /// gallery (one waiting for approval, or hidden, cannot be used), nothing in flight.
  bool get _ready =>
      _name.text.trim().isNotEmpty &&
      !_loadingKit &&
      !_busy &&
      _chosen != null &&
      _starts![_chosen!].status == 'published';

  Widget _templates(BuildContext context) {
    final p = Palette.of(context);
    final starts = _starts;
    return ListView(
      key: const ValueKey('templates'),
      padding: EdgeInsets.fromLTRB(16, 72, 16, MediaQuery.paddingOf(context).bottom + 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
          child: Text(
            widget.projectId == null
                ? 'A main agent works above all of your projects: it understands the whole '
                      'of your work, reads every project agent and hands them work. Project '
                      'agents cannot reach it. Start from one of these; everything is '
                      'editable later.'
                : 'A project agent works inside ${widget.projectName ?? 'this project'}: it '
                      'sees this project and its teams, and nothing above it. Start from one '
                      'of these; everything is editable later.',
            style: TextStyle(color: p.textDim, fontSize: 15, height: 1.45),
          ),
        ),
        if (starts == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          // A list per shelf, as iOS's settings are: each starting point a row, its head
          // alive, under its shelf's name.
          for (final shelf in _sections(starts)) ...[
            if (shelf.title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
                child: Text(
                  shelf.title,
                  style: TextStyle(color: p.textDim, fontSize: 14, fontWeight: FontWeight.w500),
                ),
              ),
            RowGroup(
              children: [
                for (final i in shelf.indices)
                  RiseIn(
                    delay: Duration(milliseconds: 40 * i),
                    child: _TemplateRow(start: starts[i], index: i, onTap: () => _choose(i)),
                  ),
              ],
            ),
          ],
      ],
    );
  }

  /// The starts in runs by shelf — they are already in shelf order — each run with its
  /// shelf's name ('' for the custom start and the app's own few).
  List<({String title, List<int> indices})> _sections(List<_Start> starts) {
    final out = <({String title, List<int> indices})>[];
    for (var i = 0; i < starts.length; i++) {
      final title = _shelves[starts[i].category] ?? '';
      if (out.isEmpty || out.last.title != title) out.add((title: title, indices: <int>[]));
      out.last.indices.add(i);
    }
    return out;
  }

  Widget _designer(BuildContext context) {
    final p = Palette.of(context);
    final start = _starts![_chosen!];
    final hairline = Divider(height: 0.5, thickness: 0.5, indent: 16, color: p.lineStrong);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
      child: Text(text, style: TextStyle(color: p.textDim, fontSize: 14)),
    );
    // A field as a row of a grouped form: its name on the left, what you type beside it.
    Widget field(String name, TextEditingController c, {String? hint}) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Text(name, style: TextStyle(color: p.text, fontSize: 16)),
            ),
          ),
          Expanded(
            child: TextField(
              controller: c,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(color: p.text, fontSize: 16),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: hint,
                hintStyle: TextStyle(color: p.textFaint),
                contentPadding: const EdgeInsets.fromLTRB(0, 15, 16, 15),
              ),
            ),
          ),
        ],
      ),
    );
    return ListView(
      key: const ValueKey('designer'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(16, 72, 16, MediaQuery.paddingOf(context).bottom + 24),
      children: [
        LookDesigner(
          botId: 'new-bot',
          value: _look,
          previewSize: 170,
          onChanged: (look) => setState(() => _look = look),
        ),
        label('About it'),
        GlassCard(
          child: Column(
            children: [
              field('Name', _name),
              hairline,
              field('Label', _label, hint: 'e.g. Research'),
              hairline,
              field('Description', _description, hint: 'One line, shown in lists'),
            ],
          ),
        ),
        label('What is it for?'),
        GlassCard(
          child: TextField(
            controller: _mission,
            minLines: 3,
            maxLines: 8,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: p.text, fontSize: 16, height: 1.4),
            decoration: InputDecoration(
              isCollapsed: true,
              border: InputBorder.none,
              hintText: 'e.g. Keep an eye on competitor pricing and tell me when it changes.',
              hintStyle: TextStyle(color: p.textFaint),
              contentPadding: const EdgeInsets.all(16),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
          child: Text(
            'Its main instruction. Responsibilities, working style and when to ask can be '
            'added in its details later — and it keeps its brief up to date itself.',
            style: TextStyle(color: p.textDim, fontSize: 13, height: 1.4),
          ),
        ),
        if (start.key != null && (start.status != 'published' || _canReview))
          _GalleryReview(start: start, canReview: _canReview, busy: _reviewing, onReview: _review),
        if (_kit case final kit?)
          KitReview(kit: kit, choices: _choices, onChanged: (c) => setState(() => _choices = c))
        else if (_loadingKit)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          ),
        const SizedBox(height: 20),
        if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
        PillButton(
          label: 'Create ${_name.text.trim().isEmpty ? 'bot' : _name.text.trim()}',
          busy: _busy || _loadingKit,
          onPressed: _ready ? _create : null,
        ),
      ],
    );
  }
}

/// A starting point as a row: its head, alive and in a mood, its name and what it does.
class _TemplateRow extends StatelessWidget {
  const _TemplateRow({required this.start, required this.index, required this.onTap});
  final _Start start;
  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final t = start;
    final blurb = Text(t.blurb, style: TextStyle(color: p.textDim, fontSize: 14, height: 1.3));
    final line = [
      if (t.status == 'pending') 'Waiting for approval',
      if (t.status == 'hidden') 'Hidden',
      if (t.kit.isNotEmpty) t.kit,
    ].join(' · ');
    return ListTile(
      onTap: onTap,
      minTileHeight: 72,
      contentPadding: const EdgeInsets.fromLTRB(12, 6, 16, 6),
      horizontalTitleGap: 12,
      leading: BotAvatar(
        botId: 'tpl-${t.key ?? t.name}',
        appearance: t.appearance,
        // A gallery template acts out its own mood; the app's own take turns.
        mood: t.mood ?? _cardMoods[index % _cardMoods.length],
        size: 52,
      ),
      title: Text(
        t.name,
        style: TextStyle(color: p.text, fontSize: 16.5, fontWeight: FontWeight.w500),
      ),
      subtitle: line.isEmpty
          ? blurb
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                blurb,
                const SizedBox(height: 3),
                Text(
                  line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textFaint, fontSize: 12.5),
                ),
              ],
            ),
      trailing: Icon(Ic.arrowForwardIosRounded, size: 14, color: p.textFaint),
    );
  }
}

/// Where a gallery template stands, and an admin's say over it — the web's
/// `GalleryReview`: approve one that waits, hide one (a built-in one included) or show it
/// again, remove one somebody published. Anyone else sees only that theirs is waiting.
/// What an admin approves is what the kit below shows: they read it here first.
class _GalleryReview extends StatelessWidget {
  const _GalleryReview({
    required this.start,
    required this.canReview,
    required this.busy,
    required this.onReview,
  });
  final _Start start;
  final bool canReview;
  final bool busy;
  final Future<void> Function(String status, {bool remove}) onReview;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final who = start.builtIn
        ? 'Ships with Orgbots'
        : start.publishedBy.isNotEmpty
        ? 'Published by ${start.publishedBy}'
        : 'Published here';
    final state = switch (start.status) {
      'pending' when canReview =>
        'Waiting for your approval. Read its kit below: once approved, everyone can start '
            'an agent from it, and its skills arrive ready.',
      'pending' =>
        'Waiting for an admin’s approval. Nobody else sees it until then, and it can’t be '
            'used yet.',
      'hidden' => 'Hidden from the gallery. Only admins see it.',
      _ => 'In the gallery for everyone.',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(switch (start.status) {
          'pending' => 'Gallery · waiting',
          'hidden' => 'Gallery · hidden',
          _ => 'Gallery',
        }),
        GlassCard(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Text('$who. $state', style: TextStyle(color: p.textDim, fontSize: 14, height: 1.4)),
                if (canReview) ...[
                  if (start.status == 'pending')
                    PillButton(
                      label: 'Approve and publish',
                      busy: busy,
                      onPressed: busy ? null : () => onReview('published'),
                    ),
                  if (start.status == 'hidden')
                    PillButton(
                      label: 'Show in the gallery',
                      kind: ButtonKind.secondary,
                      busy: busy,
                      onPressed: busy ? null : () => onReview('published'),
                    ),
                  if (start.status == 'published')
                    PillButton(
                      label: 'Hide from the gallery',
                      kind: ButtonKind.secondary,
                      busy: busy,
                      onPressed: busy ? null : () => onReview('hidden'),
                    ),
                  if (!start.builtIn)
                    PillButton(
                      label: 'Remove',
                      kind: ButtonKind.danger,
                      onPressed: busy ? null : () => onReview('', remove: true),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
