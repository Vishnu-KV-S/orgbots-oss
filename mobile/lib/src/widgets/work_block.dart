import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../conversation.dart';
import '../text.dart';
import '../theme.dart';
import 'cards.dart';
import 'common.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';

/// Consecutive steps folded into one quiet line that says what was done and how long
/// it took — "Read 3 files, ran 2 commands · 1m 6s ›" — not a boxed panel. While the
/// bot is on it the line shows its latest step, shimmering, and the time running.
/// Tapped, the steps open in a sheet; each step opens to what it did and what came of it.
class WorkBlock extends StatelessWidget {
  const WorkBlock({super.key, required this.item, required this.live, required this.conversation});
  final WorkItem item;
  final bool live;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final steps = item.steps;
    final failures = steps.where((s) => s.ok == false).length;
    final latest = describeAction(steps.last.action);
    final took = _took(item);
    final summary = live
        ? (latest.isEmpty ? 'Working' : latest)
        : [
            summarizeSteps(steps),
            if (took != null) formatSpan(took),
            if (failures > 0) '$failures failed',
          ].join(' · ');

    return Semantics(
      button: true,
      label: live ? 'Working: $summary' : summary,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.sm),
        onTap: () {
          tap();
          showWorkSheet(context, conversation, item);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // What it is doing, or did most, at a glance; the same width as a bot's
              // face on a turn with another bot, so the lines start together.
              SizedBox(
                width: 22,
                child: Shimmer(
                  active: live,
                  child: AnimatedSwitcher(
                    duration: Motion.fast,
                    child: Icon(
                      _leadIcon(steps, live),
                      key: ValueKey(live ? steps.last.id : 'done'),
                      size: 16,
                      color: p.textFaint,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Flexible(
                child: Shimmer(
                  active: live,
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textFaint, fontSize: 14.5),
                  ),
                ),
              ),
              if (live && item.startedAt != null) ...[
                const SizedBox(width: 8),
                Elapsed(
                  since: item.startedAt!,
                  style: TextStyle(color: p.textFaint, fontSize: 13),
                ),
              ],
              const SizedBox(width: 2),
              Icon(Ic.chevronRightRounded, size: 18, color: p.textFaint),
            ],
          ),
        ),
      ),
    );
  }
}

/// The step being worked on while it works; afterwards, the kind of work it did most.
IconData _leadIcon(List<BotMessage> steps, bool live) {
  if (live) return actionIcons[steps.last.actionType] ?? stepIcon;
  final counts = <String, int>{};
  for (final s in steps) {
    final kind = _kindOf(s.actionType);
    if (kind != null) counts[kind] = (counts[kind] ?? 0) + 1;
  }
  if (counts.isEmpty) return actionIcons['plan']!;
  final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  final first = steps.firstWhere((s) => _kindOf(s.actionType) == top);
  return actionIcons[first.actionType] ?? stepIcon;
}

/// How long the block's work took, from what came before it to what came after.
/// Unknown when it began long before its first step — a turn a routine started.
Duration? _took(WorkItem item) {
  final start = item.startedAt ?? item.steps.first.createdAt;
  final end = item.endedAt ?? item.steps.last.createdAt;
  final d = end.difference(start);
  if (d.isNegative || d > const Duration(hours: 6)) return null;
  return d;
}

/// How long a step took: from the step before it, as each is logged when it ends.
Duration? _stepTook(WorkItem item, int i) {
  final from = i == 0 ? item.startedAt : item.steps[i - 1].createdAt;
  if (from == null) return null;
  final d = item.steps[i].createdAt.difference(from);
  if (d.isNegative || d > const Duration(minutes: 30)) return null;
  return d;
}

String formatSpan(Duration d) {
  final s = d.inSeconds;
  if (s < 1) return 'under 1s';
  if (s < 60) return '${s}s';
  if (s < 3600) return '${s ~/ 60}m ${s % 60}s';
  return '${s ~/ 3600}h ${(s % 3600) ~/ 60}m';
}

/// The steps as a person would say them: "Read 3 files, ran 2 commands". The two or
/// three kinds of work that happened most, in the order they first came.
String summarizeSteps(List<BotMessage> steps) {
  String plural(int n, String one, [String? many]) => n == 1 ? one : (many ?? '${one}s');
  final counts = <String, int>{};
  for (final s in steps) {
    final kind = _kindOf(s.actionType);
    if (kind != null) counts[kind] = (counts[kind] ?? 0) + 1;
  }
  final pages = steps.where((s) => s.actionType == 'navigate').length;
  final phrases = <String>[
    for (final MapEntry(key: kind, value: n) in counts.entries)
      switch (kind) {
        'command' => 'ran $n ${plural(n, 'command')}',
        'read' => 'read $n ${plural(n, 'file')}',
        'change' => 'changed $n ${plural(n, 'file')}',
        'browse' => pages > 0 ? 'browsed $pages ${plural(pages, 'page')}' : 'used the browser',
        'memory' => 'updated memory',
        'skill' => 'used $n ${plural(n, 'skill')}',
        'app' => 'used $n connected ${plural(n, 'app')}',
        'routine' => 'set up a routine',
        'calendar' => 'updated the calendar',
        'sheet' => 'worked in a sheet',
        'calc' => 'calculated',
        'board' => 'updated the task board',
        _ => '$n ${plural(n, 'step')}',
      },
  ];
  if (phrases.isEmpty) return steps.any((s) => s.actionType == 'plan') ? 'Planned' : 'Worked';
  final shown = phrases.take(3).join(', ');
  final more = phrases.length > 3 ? ' and more' : '';
  return shown[0].toUpperCase() + shown.substring(1) + more;
}

String? _kindOf(String type) => switch (type) {
  'run_command' => 'command',
  'read_file' || 'list_files' => 'read',
  'write_file' ||
  'append_file' ||
  'edit_file' ||
  'move_file' ||
  'copy_file' ||
  'delete_file' => 'change',
  'navigate' ||
  'click' ||
  'type' ||
  'press' ||
  'select' ||
  'scroll' ||
  'hover' ||
  'back' ||
  'forward' ||
  'reload' ||
  'observe' ||
  'look' ||
  'point' ||
  'desktop_click' ||
  'download' ||
  'upload' ||
  'copy' ||
  'paste' ||
  'wait' ||
  'sign_in' ||
  'attach' => 'browse',
  'remember' || 'forget' || 'recall' || 'update_brief' => 'memory',
  'use_skill' || 'save_skill' => 'skill',
  'use_connector' => 'app',
  'save_routine' || 'delete_routine' || 'check_back' || 'cancel_check' => 'routine',
  'list_events' || 'create_event' || 'update_event' || 'cancel_event' => 'calendar',
  'list_sheets' || 'read_sheet' || 'write_sheet' => 'sheet',
  'calculate' => 'calc',
  'assign_role' || 'create_task' || 'update_task' => 'board',
  // The bot's own thinking, not work done.
  'plan' || 'request' || 'review' => null,
  _ => 'other',
};

/// A running clock since [since]: "1m 6s", ticking each second.
class Elapsed extends StatefulWidget {
  const Elapsed({super.key, required this.since, this.style});
  final DateTime since;
  final TextStyle? style;

  @override
  State<Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<Elapsed> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.since);
    return Text(
      formatSpan(d.isNegative ? Duration.zero : d),
      style: widget.style?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }
}

/// The block's steps in a sheet, kept current while the bot works.
Future<void> showWorkSheet(BuildContext context, Conversation conversation, WorkItem item) {
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _WorkSheet(conversation: conversation, initial: item),
  );
}

class _WorkSheet extends StatefulWidget {
  const _WorkSheet({required this.conversation, required this.initial});
  final Conversation conversation;
  final WorkItem initial;

  @override
  State<_WorkSheet> createState() => _WorkSheetState();
}

class _WorkSheetState extends State<_WorkSheet> {
  /// The step opened, by id; the list when null.
  String? _open;

  WorkItem _current() {
    final convo = widget.conversation;
    for (final i in group(convo.messages)) {
      if (i is WorkItem && i.id == widget.initial.id) return i;
    }
    return widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height * 0.82),
      child: ListenableBuilder(
        listenable: widget.conversation,
        builder: (context, _) {
          final item = _current();
          final live = item.endedAt == null && widget.conversation.working;
          final index = _open == null ? -1 : item.steps.indexWhere((s) => s.id == _open);
          return AnimatedSwitcher(
            duration: Motion.base,
            switchInCurve: Motion.ease,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(
                  begin: Offset(child.key == const ValueKey('list') ? -0.06 : 0.06, 0),
                  end: Offset.zero,
                ).animate(a),
                child: child,
              ),
            ),
            layoutBuilder: (current, previous) =>
                Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
            child: index < 0
                ? _StepList(
                    key: const ValueKey('list'),
                    item: item,
                    live: live,
                    onOpen: (s) => setState(() => _open = s.id),
                  )
                : _StepDetail(
                    key: ValueKey(item.steps[index].id),
                    botId: widget.conversation.botId,
                    step: item.steps[index],
                    took: _stepTook(item, index),
                    onBack: () => setState(() => _open = null),
                  ),
          );
        },
      ),
    );
  }
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title, this.subtitle, this.onBack});
  final String title;
  final Widget? subtitle;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(onBack == null ? 22 : 8, 2, 12, 10),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: 'Back',
              onPressed: () {
                tap();
                onBack!();
              },
              icon: Icon(Ic.arrowBack, size: 21, color: p.text),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                  ),
                ),
                ?subtitle,
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.pop(context),
            icon: Icon(Ic.close, size: 20, color: p.textDim),
          ),
        ],
      ),
    );
  }
}

class _StepList extends StatelessWidget {
  const _StepList({super.key, required this.item, required this.live, required this.onOpen});
  final WorkItem item;
  final bool live;
  final ValueChanged<BotMessage> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final steps = item.steps;
    final failures = steps.where((s) => s.ok == false).length;
    final took = _took(item);
    final faint = TextStyle(color: p.textFaint, fontSize: 13.5);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetHeader(
          title: live ? 'Working…' : summarizeSteps(steps),
          subtitle: Row(
            children: [
              Flexible(
                child: Text(
                  [
                    '${steps.length} step${steps.length == 1 ? '' : 's'}',
                    if (failures > 0) '$failures failed',
                    if (!live && took != null) 'took ${formatSpan(took)}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: faint,
                ),
              ),
              if (live && item.startedAt != null) ...[
                Text(' · ', style: faint),
                Elapsed(since: item.startedAt!, style: faint),
              ],
            ],
          ),
        ),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            itemCount: steps.length + (live ? 1 : 0),
            itemBuilder: (context, i) {
              if (i == steps.length) return const _NextStep();
              return _StepRow(
                step: steps[i],
                took: _stepTook(item, i),
                first: i == 0,
                last: i == steps.length - 1 && !live,
                onTap: () {
                  tap();
                  onOpen(steps[i]);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A step on the sheet's timeline: its icon on the rail, what it did, and how it went.
class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.took,
    required this.first,
    required this.last,
    required this.onTap,
  });
  final BotMessage step;
  final Duration? took;
  final bool first;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final failed = step.ok == false;
    final what = describeAction(step.action);
    final note = failed && step.error.isNotEmpty
        ? step.error
        : step.actionType == 'plan'
        ? ''
        : step.content;
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: onTap,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 44,
              child: Column(
                children: [
                  Container(width: 1, height: 10, color: first ? null : p.line),
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: failed ? p.raised : p.surface,
                      border: Border.all(color: failed ? p.textFaint : p.line),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      failed ? Ic.close : (actionIcons[step.actionType] ?? Ic.chevronRight),
                      size: 15,
                      color: failed ? p.text : p.textDim,
                    ),
                  ),
                  Expanded(child: Container(width: 1, color: last ? null : p.line)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 13, bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      what.isEmpty ? step.content : what,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.text, fontSize: 14.5, height: 1.3),
                    ),
                    if (note.isNotEmpty)
                      Text(
                        note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textFaint, fontSize: 12.5, height: 1.35),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 14, left: 8, right: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  if (took != null)
                    Text(
                      formatSpan(took!),
                      style: TextStyle(
                        color: p.textFaint,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  Icon(Ic.chevronRightRounded, size: 18, color: p.textFaint),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The step being worked on now, at the foot of a live timeline.
class _NextStep extends StatelessWidget {
  const _NextStep();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(
      children: [
        SizedBox(
          width: 44,
          child: Column(
            children: [
              Container(width: 1, height: 10, color: p.line),
              SizedBox.square(
                dimension: 28,
                child: Center(
                  child: SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: p.textFaint),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Shimmer(
            child: Text(
              'Working on the next step',
              style: TextStyle(color: p.textFaint, fontSize: 14),
            ),
          ),
        ),
      ],
    );
  }
}

/// One step, opened: what it did, why, what came of it.
class _StepDetail extends StatelessWidget {
  const _StepDetail({
    super.key,
    required this.botId,
    required this.step,
    required this.took,
    required this.onBack,
  });
  final String botId;
  final BotMessage step;
  final Duration? took;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final a = step.action;
    String s(String k) => a[k] is String ? a[k] as String : '';
    final failed = step.ok == false;
    final what = describeAction(a);
    final when = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(step.createdAt.toLocal()));
    final output = step.payload['output'] is String ? step.payload['output'] as String : '';
    final exit = step.payload['exit_code'];

    final blocks = <(String, String, bool)>[
      // (label, text, monospace)
      if (step.content.isNotEmpty)
        (step.actionType == 'plan' ? 'Plan' : 'Why', step.content, false),
      ...switch (step.actionType) {
        'run_command' => [
          ('Command', s('text').isNotEmpty ? s('text') : s('command'), true),
          if (output.isNotEmpty) ('Output', output, true),
        ],
        'navigate' || 'download' when s('url').isNotEmpty => [('Address', s('url'), true)],
        'type' when a['secret'] != true && s('text').isNotEmpty => [('Typed', s('text'), false)],
        'read_file' ||
        'write_file' ||
        'append_file' ||
        'edit_file' ||
        'delete_file' => [('File', s('path'), true)],
        'move_file' || 'copy_file' => [('From', s('path'), true), ('To', s('to'), true)],
        'use_connector' => [if (output.isNotEmpty) ('Result', output, false)],
        _ => const <(String, String, bool)>[],
      },
      if (failed && step.error.isNotEmpty) ('Error', step.error, false),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetHeader(
          title: what.isEmpty ? 'Step' : what,
          onBack: onBack,
          subtitle: Row(
            spacing: 6,
            children: [
              Icon(
                failed ? Ic.errorOutline : Ic.checkCircleOutline,
                size: 14,
                color: failed ? p.text : p.textFaint,
              ),
              Flexible(
                child: Text(
                  [
                    failed ? 'Failed' : 'Done',
                    when,
                    if (took != null) 'took ${formatSpan(took!)}',
                    if (exit != null) 'exit $exit',
                  ].join(' · '),
                  style: TextStyle(color: p.textFaint, fontSize: 13.5),
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            children: [
              for (final (label, text, mono) in blocks)
                if (text.isNotEmpty) DetailBox(label: label, text: text, mono: mono),
              if (step.screenshotId.isNotEmpty)
                ScreenshotThumb(botId: botId, screenshotId: step.screenshotId),
            ],
          ),
        ),
      ],
    );
  }
}

/// A labelled box of text with a copy button, as a step's command and its output.
class DetailBox extends StatelessWidget {
  const DetailBox({super.key, required this.label, required this.text, this.mono = false});
  final String label;
  final String text;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(color: p.textDim, fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ),
              _CopyButton(text: text),
            ],
          ),
          Container(
            constraints: const BoxConstraints(maxHeight: 320),
            decoration: BoxDecoration(
              color: p.surface,
              border: Border.all(color: p.line),
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                text,
                style: TextStyle(
                  color: p.text,
                  fontSize: mono ? 12.5 : 14,
                  height: 1.45,
                  fontFamily: mono ? 'Menlo' : null,
                  fontFamilyFallback: mono ? const ['Courier', 'monospace'] : null,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.text});
  final String text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return IconButton(
      tooltip: 'Copy',
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 28),
      padding: EdgeInsets.zero,
      iconSize: 16,
      color: p.textFaint,
      onPressed: () {
        HapticFeedback.selectionClick();
        Clipboard.setData(ClipboardData(text: widget.text));
        setState(() => _done = true);
        Future<void>.delayed(const Duration(milliseconds: 1500), () {
          if (mounted) setState(() => _done = false);
        });
      },
      icon: Icon(_done ? Ic.checkRounded : Ic.copyRounded),
    );
  }
}
