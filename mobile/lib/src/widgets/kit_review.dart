import 'package:flutter/material.dart';

import '../api.dart';
import '../screens/rules.dart' show ruleActions, ruleDecisions;
import '../theme.dart';
import 'common.dart';

/// What the person switched off in a kit, and whether they let its "allow" rules in.
/// Sent with the import as `leave_out` and `keep_allows`.
@immutable
class KitChoices {
  const KitChoices({this.skills = const {}, this.routines = const {}, this.keepAllows = false});

  /// The skills and routines left out, by name.
  final Set<String> skills;
  final Set<String> routines;
  final bool keepAllows;

  KitChoices copyWith({Set<String>? skills, Set<String>? routines, bool? keepAllows}) => KitChoices(
    skills: skills ?? this.skills,
    routines: routines ?? this.routines,
    keepAllows: keepAllows ?? this.keepAllows,
  );

  Json toImport() => {
    'keep_allows': keepAllows,
    'leave_out': {'skills': skills.toList(), 'routines': routines.toList()},
  };
}

Set<String> _toggle(Set<String> left, String name, bool on) =>
    on ? ({...left}..remove(name)) : {...left, name};

String _rule(Json r) {
  final action = ruleActions[r['action_type']] ?? '${r['action_type']}';
  final host = (r['host'] as String?) ?? '';
  return host.isEmpty ? action : '$action on $host';
}

/// What a template adds to the agent it makes, before the agent exists — the web's
/// `KitReview`: its skills, routines, approval rules and suggested apps, and for a team,
/// each helper. Every skill and routine has a switch; the server leaves out what is off.
///
/// The rules are the server's (`domain/templates.py`) and this only shows them: gallery
/// skills arrive ready, routines arrive paused, "allow" rules are kept only if the person
/// ticks the box, and apps are suggestions, never installed here.
class KitReview extends StatelessWidget {
  const KitReview({super.key, required this.kit, required this.choices, required this.onChanged});

  /// The gallery template as `catalogueTemplate` returns it.
  final Json kit;
  final KitChoices choices;
  final ValueChanged<KitChoices> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final template = (kit['template'] as Json?) ?? const {};
    final name = (template['name'] as String?) ?? 'It';
    final plan = (kit['plan'] as Json?) ?? const {};
    List<Json> list(Object? v) => ((v as List?) ?? const []).cast<Json>();
    final skills = list(plan['skills']);
    final routines = list(plan['routines']);
    final rules = list(plan['rules']);
    final allows = list(plan['allows']);
    final apps = list(plan['apps']);
    final helpers = list(kit['helpers']);
    final autoReview = template['auto_review'] == true;

    final meta = TextStyle(color: p.textFaint, fontSize: 13, height: 1.35);
    final body = TextStyle(color: p.textDim, fontSize: 14, height: 1.4);
    Widget intro(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      child: Text(text, style: meta),
    );
    Widget card(List<Widget> rows) => GlassCard(
      child: Column(
        children: [
          for (final (i, row) in rows.indexed) ...[
            if (i > 0) Divider(height: 0.5, thickness: 0.5, indent: 16, color: p.lineStrong),
            row,
          ],
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (skills.isNotEmpty) ...[
          SectionLabel('Skills · ${skills.length - choices.skills.length}'),
          intro(
            'Procedures $name follows for its main jobs. Read one before you keep it — a '
            'skill is instructions.',
          ),
          card([
            for (final s in skills)
              _SkillRow(
                skill: s,
                on: !choices.skills.contains(s['name']),
                onChanged: (on) => onChanged(
                  choices.copyWith(skills: _toggle(choices.skills, s['name'] as String, on)),
                ),
              ),
          ]),
        ],
        if (routines.isNotEmpty) ...[
          SectionLabel('Routines · ${routines.length - choices.routines.length}'),
          intro(
            'Work it can do on a schedule or when something happens. They arrive paused: '
            'turn each one on in Routines once you’ve read it.',
          ),
          card([
            for (final r in routines)
              _Switchable(
                on: !choices.routines.contains(r['name']),
                semantics: 'Add the ${r['name']} routine',
                onChanged: (on) => onChanged(
                  choices.copyWith(routines: _toggle(choices.routines, r['name'] as String, on)),
                ),
                title: '${r['name']}',
                meta: [if ('${r['when'] ?? ''}'.isNotEmpty) '${r['when']}', 'Paused'].join(' · '),
                detail: '${r['instruction'] ?? ''}',
              ),
          ]),
        ],
        if (rules.isNotEmpty || allows.isNotEmpty || autoReview) ...[
          const SectionLabel('Approvals'),
          intro('Added to the defaults: it already asks before anything consequential.'),
          card([
            for (final r in rules)
              ListTile(
                dense: true,
                title: Text(_rule(r), style: TextStyle(color: p.text, fontSize: 15)),
                trailing: Text(
                  ruleDecisions[r['decision']] ?? '${r['decision']}',
                  style: TextStyle(
                    color: r['decision'] == 'deny' ? p.danger : p.textDim,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (autoReview)
              ListTile(
                dense: true,
                title: Text('Auto Review', style: TextStyle(color: p.text, fontSize: 15)),
                subtitle: Text(
                  'A second model checks each risky step against what you asked',
                  style: meta,
                ),
              ),
            if (allows.isNotEmpty)
              CheckboxListTile.adaptive(
                value: choices.keepAllows,
                onChanged: (v) => onChanged(choices.copyWith(keepAllows: v ?? false)),
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                  'Also let it go ahead without asking for ${allows.map(_rule).join('; ')}. '
                  'Leave this off unless you trust whoever made the template.',
                  style: body,
                ),
              ),
          ]),
        ],
        if (apps.isNotEmpty) ...[
          const SectionLabel('Works best with'),
          intro(
            'Apps from the marketplace it can use directly. Nothing is installed now — '
            'add them in the web app’s Apps when you want them.',
          ),
          card([
            for (final a in apps)
              ListTile(
                title: Text('${a['title']}', style: TextStyle(color: p.text, fontSize: 15)),
                subtitle: Text(
                  '${a['blurb'] ?? ''}${a['needs_token'] == true ? ' Needs a token from you.' : ''}',
                  style: meta,
                ),
              ),
          ]),
        ],
        if (helpers.isNotEmpty) ...[
          SectionLabel('Its team · ${helpers.length}'),
          intro(
            'Helpers made with it, under it. $name hands them work; they share its files, '
            'and each brings its own skills.',
          ),
          card([for (final h in helpers) _helper(h, p, meta, body)]),
        ],
      ],
    );
  }

  Widget _helper(Json h, Palette p, TextStyle meta, TextStyle body) {
    final t = (h['template'] as Json?) ?? const {};
    final skills = (((h['plan'] as Json?)?['skills'] as List?) ?? const []).cast<Json>();
    final mission = ((t['brief'] as Json?)?['mission'] as String?) ?? '';
    return ListTile(
      title: Text('${t['name']}', style: TextStyle(color: p.text, fontSize: 15)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if ('${t['label'] ?? ''}'.isNotEmpty) '${t['label']}',
              if (skills.isNotEmpty) skills.map((s) => '/${s['name']}').join(', '),
            ].join(' · '),
            style: meta,
          ),
          if (mission.isNotEmpty) ...[const SizedBox(height: 4), Text(mission, style: body)],
        ],
      ),
    );
  }
}

/// A part of the kit that can be left out: its name, a line about it, a switch.
class _Switchable extends StatelessWidget {
  const _Switchable({
    required this.on,
    required this.semantics,
    required this.onChanged,
    required this.title,
    required this.meta,
    this.detail = '',
    this.more,
  });
  final bool on;
  final String semantics;
  final ValueChanged<bool> onChanged;
  final String title;
  final String meta;
  final String detail;
  final Widget? more;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Opacity(
      opacity: on ? 1 : 0.55,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(
                        title,
                        style: TextStyle(color: p.text, fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      Text(meta, style: TextStyle(color: p.textFaint, fontSize: 13)),
                    ],
                  ),
                ),
                Semantics(
                  label: semantics,
                  child: Switch.adaptive(value: on, onChanged: onChanged),
                ),
              ],
            ),
            if (detail.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(detail, style: TextStyle(color: p.textDim, fontSize: 14, height: 1.4)),
            ],
            ?more,
          ],
        ),
      ),
    );
  }
}

/// A skill in the kit: what it is, whether the library already has it, its steps.
class _SkillRow extends StatefulWidget {
  const _SkillRow({required this.skill, required this.on, required this.onChanged});
  final Json skill;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  State<_SkillRow> createState() => _SkillRowState();
}

class _SkillRowState extends State<_SkillRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = widget.skill;
    final name = '${s['name']}';
    final title = '${s['title'] ?? ''}';
    final existing = s['existing'] as Json?;
    final status = existing != null
        ? 'In your library · it uses that one${existing['status'] == 'draft' ? ', still a draft' : ''}'
        : s['status'] == 'draft'
        ? 'Draft · offered once you mark it ready'
        : 'Ready · for this agent only';
    final steps = ((s['steps'] as List?) ?? const []).map((e) => '$e').toList();
    final checks = '${s['checks'] ?? ''}';
    final approvals = '${s['approvals'] ?? ''}';
    final text = TextStyle(color: p.textDim, fontSize: 14, height: 1.4);
    return _Switchable(
      on: widget.on,
      semantics: 'Add the /$name skill',
      onChanged: widget.onChanged,
      title: title.isEmpty ? '/$name' : '/$name — $title',
      meta: status,
      detail: '${s['when'] ?? ''}',
      more: steps.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 36),
                    foregroundColor: p.textDim,
                  ),
                  onPressed: () => setState(() => _open = !_open),
                  child: Text(_open ? 'Hide the steps' : 'Read the steps'),
                ),
                if (_open) ...[
                  for (final (i, step) in steps.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('${i + 1}. $step', style: text),
                    ),
                  if (checks.isNotEmpty) Text('Checks: $checks', style: text),
                  if (approvals.isNotEmpty) Text('Needs approval: $approvals', style: text),
                ],
              ],
            ),
    );
  }
}
