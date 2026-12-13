import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/bot_view.dart';
import '../theme.dart';
import 'common.dart';
import 'glass.dart';
import 'rows.dart';
import 'icons.dart';

/// Every animation the head has, as the web's designer names them (`mood.ts`).
const moods = [
  ('idle', 'Idle'),
  ('thinking', 'Thinking'),
  ('browsing', 'Browsing'),
  ('clicking', 'Clicking'),
  ('typing', 'Typing'),
  ('speaking', 'Replying'),
  ('listening', 'Listening'),
  ('waiting', 'Needs you'),
  ('error', 'Error'),
  ('happy', 'Done'),
  ('creating', 'New helper'),
  ('delegating', 'Asking helper'),
  ('remembering', 'Remembering'),
  ('sleeping', 'Sleeping'),
  ('stopped', 'Stopped'),
];

/// Feelings the head acts out on demand, over whatever it is doing.
const feelings = [
  ('curious', 'Curious'),
  ('surprised', 'Surprised'),
  ('sceptical', 'Sceptical'),
  ('smile', 'Smile'),
  ('joy', 'Joy'),
  ('sad', 'Sad'),
  ('shy', 'Shy'),
  ('sleepy', 'Sleepy'),
  ('angry', 'Angry'),
];

const _shapeNames = {
  'rectangle': 'Classic',
  'square': 'Square',
  'circle': 'Round',
  'hexagon': 'Hexagon',
  'pill': 'Pill',
  'tablet': 'Tablet',
  'octagon': 'Octagon',
  'pentagon': 'Pentagon',
  'shield': 'Shield',
  'diamond': 'Diamond',
};

/// The web's designer: a live head big enough to read, playing any animation or
/// feeling on demand — "what does it look like when it's typing?" is answered by
/// pressing Typing — then presets, the outline and every colour. Used to make a new
/// bot and to change one's look.
class LookDesigner extends StatefulWidget {
  const LookDesigner({
    super.key,
    required this.botId,
    required this.value,
    required this.onChanged,
    this.previewSize = 230,
  });

  final String botId;
  final Json value;
  final ValueChanged<Json> onChanged;
  final double previewSize;

  @override
  State<LookDesigner> createState() => _LookDesignerState();
}

class _LookDesignerState extends State<LookDesigner> {
  String _mood = 'happy';

  Json get _look => widget.value;

  void _set(String key, String value) => widget.onChanged({..._look, key: value});

  /// Every animation on a page of its own, with the head playing the one picked; the
  /// one picked last stays playing here.
  Future<void> _openAnimations() async {
    final picked = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => _AnimationsPage(botId: widget.botId, look: _look, mood: _mood),
      ),
    );
    if (picked != null && mounted) setState(() => _mood = picked);
  }

  Future<void> _openFeelings() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _FeelingsPage(botId: widget.botId, look: _look, mood: _mood),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget row(String label, Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 0, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(label, style: TextStyle(color: p.textDim, fontSize: 13.5)),
          child,
        ],
      ),
    );
    final hairline = Divider(height: 0.5, thickness: 0.5, indent: 16, color: p.lineStrong);
    // Grouped, as iOS's settings are: the head and what it can act out on one card,
    // its look on another, each choice a row of its own.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              Center(
                child: Bot3D(
                  botId: widget.botId,
                  appearance: _look,
                  mood: _mood,
                  size: widget.previewSize,
                  interactive: true,
                ),
              ),
              Text(
                'Tap the head to poke it',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textFaint, fontSize: 13),
              ),
              const SizedBox(height: 4),
              hairline,
              NavRow(
                icon: Ic.playCircleOutline,
                label: 'Animation',
                value: moods.firstWhere((m) => m.$1 == _mood, orElse: () => moods.first).$2,
                onTap: _openAnimations,
              ),
              hairline,
              NavRow(icon: Ic.mood, label: 'Act out a feeling', onTap: _openFeelings),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
          child: Text('Look', style: TextStyle(color: p.textDim, fontSize: 14)),
        ),
        GlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row(
                'Preset',
                _Chips(
                  label: 'Presets',
                  children: [
                    _Chip(
                      label: 'Random',
                      icon: Ic.casinoOutlined,
                      onTap: () => widget.onChanged(
                        randomAppearance(DateTime.now().microsecondsSinceEpoch.toString()),
                      ),
                    ),
                    for (final MapEntry(key: name, value: look) in presets.entries)
                      _Chip(
                        label: name,
                        selected: look.toString() == _look.toString(),
                        onTap: () => widget.onChanged({...look}),
                      ),
                  ],
                ),
              ),
              hairline,
              row(
                'Head',
                _Chips(
                  label: 'Head',
                  children: [
                    for (final s in shapes)
                      _Chip(
                        label: _shapeNames[s] ?? s,
                        selected: _look['shape'] == s,
                        onTap: () => _set('shape', s),
                      ),
                  ],
                ),
              ),
              for (final (key, name, colors) in [
                ('body', 'Shell', bodyColors),
                ('trim', 'Trim', trimColors),
                ('screen', 'Screen', screenColors),
              ]) ...[
                hairline,
                row(
                  name,
                  _Swatches(
                    label: name,
                    colors: colors,
                    value: _look[key] as String?,
                    onPick: (c) => _set(key, c),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({required this.label, required this.children});
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: label,
    child: Padding(
      padding: const EdgeInsets.only(right: 16),
      child: Wrap(spacing: 8, runSpacing: 8, children: children),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onTap, this.selected = false, this.icon});
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final fg = selected ? p.onAccent : p.text;
    return Semantics(
      selected: selected,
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
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  if (icon != null) Icon(icon, size: 18, color: fg),
                  Text(label, style: TextStyle(color: fg, fontSize: 14.5)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Swatches extends StatelessWidget {
  const _Swatches({
    required this.label,
    required this.colors,
    required this.value,
    required this.onPick,
  });
  final String label;
  final List<String> colors;
  final String? value;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final (i, c) in colors.indexed)
            Semantics(
              button: true,
              selected: c == value,
              label: '$label colour ${i + 1}',
              child: InkResponse(
                radius: 26,
                onTap: () {
                  tap();
                  onPick(c);
                },
                child: SizedBox.square(
                  dimension: 48,
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: Color(int.parse('ff${c.substring(1)}', radix: 16)),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: c == value ? p.text : p.lineStrong,
                          width: c == value ? 3 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A live head at the top of an animation page, on a card.
Widget _stage(
  BuildContext context,
  String botId,
  Json look,
  String mood, {
  String? act,
  int acts = 0,
}) => GlassCard(
  child: Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Center(
      child: Bot3D(
        botId: botId,
        appearance: look,
        mood: mood,
        size: 170,
        interactive: true,
        act: act,
        actCount: acts,
      ),
    ),
  ),
);

/// Every animation the head has, as a list: tap one to watch it, or play them all.
/// Back keeps the one picked.
class _AnimationsPage extends StatefulWidget {
  const _AnimationsPage({required this.botId, required this.look, required this.mood});
  final String botId;
  final Json look;
  final String mood;

  @override
  State<_AnimationsPage> createState() => _AnimationsPageState();
}

class _AnimationsPageState extends State<_AnimationsPage> {
  late String _mood = widget.mood;
  Timer? _demo;

  @override
  void dispose() {
    _demo?.cancel();
    super.dispose();
  }

  void _pick(String id) {
    tap();
    _demo?.cancel();
    setState(() {
      _demo = null;
      _mood = id;
    });
  }

  void _playAll() {
    tap();
    if (_demo != null) {
      setState(() {
        _demo!.cancel();
        _demo = null;
      });
      return;
    }
    var i = moods.indexWhere((m) => m.$1 == _mood);
    setState(() {
      _demo = Timer.periodic(const Duration(milliseconds: 2200), (_) {
        i = (i + 1) % moods.length;
        setState(() => _mood = moods[i].$1);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopScope<String>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) Navigator.of(context).pop(_mood);
      },
      child: Scaffold(
        backgroundColor: sheetColor(p),
        appBar: AppBar(
          backgroundColor: sheetColor(p),
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Animation'),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 24),
          children: [
            InSheet(child: _stage(context, widget.botId, widget.look, _mood)),
            const SizedBox(height: 18),
            InSheet(
              child: RowGroup(
                children: [
                  NavRow(
                    icon: _demo == null ? Ic.playCircleOutline : Ic.stopCircleOutlined,
                    label: _demo == null ? 'Play all' : 'Stop',
                    trailing: const SizedBox.shrink(),
                    onTap: _playAll,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            InSheet(
              child: RowGroup(
                children: [
                  for (final (id, name) in moods)
                    NavRow(
                      icon: Ic.animation,
                      label: name,
                      trailing: AnimatedOpacity(
                        opacity: _mood == id ? 1 : 0,
                        duration: const Duration(milliseconds: 150),
                        child: Icon(Ic.check, size: 20, color: p.text),
                      ),
                      onTap: () => _pick(id),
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

/// The feelings the head can act out, as a list: tap one to watch it.
class _FeelingsPage extends StatefulWidget {
  const _FeelingsPage({required this.botId, required this.look, required this.mood});
  final String botId;
  final Json look;
  final String mood;

  @override
  State<_FeelingsPage> createState() => _FeelingsPageState();
}

class _FeelingsPageState extends State<_FeelingsPage> {
  String? _feeling;
  int _acts = 0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: sheetColor(p),
      appBar: AppBar(
        backgroundColor: sheetColor(p),
        leadingWidth: 64,
        leading: const GlassBack(),
        title: const Text('Act out a feeling'),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 24),
        children: [
          InSheet(
            child: _stage(
              context,
              widget.botId,
              widget.look,
              widget.mood,
              act: _feeling,
              acts: _acts,
            ),
          ),
          const SizedBox(height: 18),
          InSheet(
            child: RowGroup(
              children: [
                for (final (id, name) in feelings)
                  NavRow(
                    icon: Ic.mood,
                    label: name,
                    trailing: Icon(Ic.playCircleOutline, size: 20, color: p.textFaint),
                    onTap: () {
                      tap();
                      setState(() {
                        _feeling = id;
                        _acts++;
                      });
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
