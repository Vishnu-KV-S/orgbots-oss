import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/rows.dart';

const _days = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const _sources = {'github': 'GitHub', 'slack': 'Slack', 'webhook': 'Webhook'};

/// Where each sender's address goes, as the web says it.
const _pasteInto = {
  'github': 'the repository’s Webhooks settings',
  'slack': 'your Slack app’s Event Subscriptions',
  'webhook': 'the sending service',
};

String? _phoneZone;

/// The phone's time zone as the server names zones (`Asia/Kolkata`), read once; null
/// where the phone won't say.
Future<String?> phoneZone() async {
  if (_phoneZone != null) return _phoneZone;
  try {
    final id = (await FlutterTimezone.getLocalTimezone().timeout(const Duration(seconds: 2)))
        .identifier;
    if (id.isNotEmpty) _phoneZone = id;
  } catch (_) {
    // No plugin on this platform: routines go in UTC.
  }
  return _phoneZone;
}

@visibleForTesting
void forgetPhoneZone() => _phoneZone = null;

const _runStatus = {
  'queued': 'Queued',
  'started': 'Ran',
  'refused': 'Refused',
  'skipped': 'Skipped',
  'missed': 'Missed',
};

/// A moment in the phone's own time: "Today 08:00", "Tomorrow 08:00", "Mon 8 Dec 08:00".
String _at(DateTime when) {
  final t = when.toLocal();
  final now = DateTime.now();
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  final clock = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  final diff = day.difference(today).inDays;
  if (diff == 0) return 'Today $clock';
  if (diff == 1) return 'Tomorrow $clock';
  if (diff == -1) return 'Yesterday $clock';
  return '${_days[t.weekday % 7].substring(0, 3)} ${t.day} ${_months[t.month - 1]} $clock';
}

/// When it runs. A schedule says its zone unless that is the phone's own.
String _trigger(Routine r) => r.kind == 'event'
    ? 'On ${_sources[r.source] ?? 'an event'} events'
    : '${r.schedule.isNotEmpty ? r.schedule : (r.cron ?? '')}'
          '${r.timezone.isNotEmpty && r.timezone != _phoneZone ? ' ${r.timezone}' : ''}';

/// What a bot does by itself: on a schedule, or when an event arrives. "Run now" runs one
/// at once, drafts only, so it can be tried without anything being sent.
class RoutinesScreen extends StatefulWidget {
  const RoutinesScreen({super.key, required this.bot});
  final Bot bot;

  @override
  State<RoutinesScreen> createState() => _RoutinesScreenState();
}

class _RoutinesScreenState extends State<RoutinesScreen> {
  List<Routine>? _routines;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    // Schedules name their zone unless it is the phone's: redraw once that is known.
    phoneZone().then((_) => mounted ? setState(() {}) : null);
  }

  Future<void> _load() async {
    try {
      final list = await _api.listRoutines(widget.bot.id);
      if (mounted) {
        setState(() {
          _routines = list;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _toggle(Routine r, bool on) async {
    try {
      await _api.updateRoutine(widget.bot.id, r.id, {'active': on});
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
    await _load();
  }

  Future<void> _open(Routine r) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _RoutineScreen(bot: widget.bot, routine: r),
      ),
    );
    await _load();
  }

  Future<void> _create() async {
    final draft = await showGlassSheet<Json>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _RoutineSheet(),
    );
    if (draft == null) return;
    try {
      await _api.createRoutine(widget.bot.id, draft);
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final routines = _routines;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(leadingWidth: 64, leading: const GlassBack(), title: const Text('Routines')),
        floatingActionButton: routines == null
            ? null
            : FloatingActionButton(
                tooltip: 'New routine',
                backgroundColor: p.accent,
                foregroundColor: p.onAccent,
                onPressed: () {
                  tap();
                  _create();
                },
                child: const Icon(Ic.add),
              ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: routines == null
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
                        if (routines.isEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 48, 16, 0),
                            child: Column(
                              spacing: 10,
                              children: [
                                Icon(Ic.schedule, size: 44, color: p.textFaint),
                                Text(
                                  'No routines yet',
                                  style: TextStyle(
                                    color: p.text,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  'Give ${widget.bot.name} something to do by itself, like a check every weekday morning.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: p.textDim, fontSize: 15, height: 1.45),
                                ),
                              ],
                            ),
                          )
                        else
                          for (final r in routines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: RiseIn(
                                key: ValueKey(r.id),
                                child: _RoutineCard(
                                  routine: r,
                                  onTap: () => _open(r),
                                  onToggle: (on) => _toggle(r, on),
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

class _RoutineCard extends StatelessWidget {
  const _RoutineCard({required this.routine, required this.onTap, required this.onToggle});
  final Routine routine;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = routine;
    final last = r.lastRun;
    final lines = [
      _trigger(r),
      if (r.active && r.nextFireAt != null) 'Next: ${_at(r.nextFireAt!)}',
      if (last != null) '${_runStatus[last.status] ?? last.status} ${timeAgo(last.createdAt)} ago',
      if (r.approval == 'drafts') 'Drafts only',
    ];
    return GlassCard(
      child: InkWell(
        onTap: () {
          tap();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      r.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: r.active ? p.text : p.textDim,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      lines.join(' · '),
                      style: TextStyle(color: p.textFaint, fontSize: 13, height: 1.35),
                    ),
                    if (r.needsSecret)
                      Row(
                        spacing: 6,
                        children: [
                          Icon(Ic.warningAmberRounded, size: 16, color: p.danger),
                          Flexible(
                            child: Text(
                              'Needs a signing secret: open it and tap Edit',
                              style: TextStyle(color: p.danger, fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              Semantics(
                label: r.active ? 'Pause ${r.name}' : 'Turn on ${r.name}',
                child: Switch.adaptive(
                  value: r.active,
                  onChanged: (on) {
                    tap();
                    onToggle(on);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One routine: what it does, when, its recent runs, and running it now.
class _RoutineScreen extends StatefulWidget {
  const _RoutineScreen({required this.bot, required this.routine});
  final Bot bot;
  final Routine routine;

  @override
  State<_RoutineScreen> createState() => _RoutineScreenState();
}

class _RoutineScreenState extends State<_RoutineScreen> {
  late Routine _routine = widget.routine;
  List<RoutineRun>? _runs;
  String? _error;
  String? _notice;
  bool _running = false;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final runs = await _api.listRoutineRuns(widget.bot.id, _routine.id);
      if (mounted) {
        setState(() {
          _runs = runs;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _toggle(bool on) async {
    try {
      final r = await _api.updateRoutine(widget.bot.id, _routine.id, {'active': on});
      if (mounted) setState(() => _routine = r);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _runNow() async {
    setState(() {
      _running = true;
      _notice = null;
      _error = null;
    });
    try {
      final sent = await _api.testRoutine(widget.bot.id, _routine.id);
      if (!mounted) return;
      setState(
        () => sent.admitted
            ? _notice = '${widget.bot.name} is running it now, drafts only.'
            : _error = sent.refusalReason ?? 'It couldn’t run right now.',
      );
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _running = false);
    }
    await _load();
  }

  Future<void> _edit() async {
    final fields = await showGlassSheet<Json>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RoutineSheet(routine: _routine),
    );
    if (fields == null || fields.isEmpty) return;
    try {
      final r = await _api.updateRoutine(widget.bot.id, _routine.id, fields);
      if (mounted) {
        setState(() {
          _routine = r;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _delete() async {
    final p = Palette.of(context);
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this routine?'),
        content: Text('“${_routine.name}” stops running and its history goes with it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete', style: TextStyle(color: p.danger)),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await _api.deleteRoutine(widget.bot.id, _routine.id);
      if (mounted) Navigator.pop(context);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = _routine;
    final runs = _runs;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Routine'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: GlassGroup(
                children: [
                  GlassButton(icon: Ic.editOutlined, tooltip: 'Edit routine', onPressed: _edit),
                  GlassButton(
                    icon: Ic.deleteOutline,
                    tooltip: 'Delete routine',
                    onPressed: _delete,
                    child: Icon(Ic.deleteOutline, size: 20, color: p.danger),
                  ),
                ],
              ),
            ),
          ],
        ),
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
                padding: EdgeInsets.fromLTRB(20, 4, 20, MediaQuery.paddingOf(context).bottom + 24),
                children: [
                  Text(
                    r.name,
                    style: TextStyle(color: p.text, fontSize: 24, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    [
                      _trigger(r),
                      if (r.kind == 'schedule' && r.timezone.isNotEmpty) r.timezone,
                    ].join(' · '),
                    style: TextStyle(color: p.textDim, fontSize: 15),
                  ),
                  const SizedBox(height: 14),
                  RowGroup(
                    children: [
                      SwitchListTile.adaptive(
                        value: r.active,
                        onChanged: _toggle,
                        title: Text('On', style: TextStyle(color: p.text)),
                        subtitle: Text(
                          r.active && r.nextFireAt != null
                              ? 'Next run ${_at(r.nextFireAt!)}'
                              : r.active
                              ? 'Runs when an event arrives'
                              : 'Paused',
                          style: TextStyle(color: p.textFaint, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  if (r.needsSecret) ...[
                    const SizedBox(height: 12),
                    Notice(
                      '${_sources[r.source] ?? 'The sender'} deliveries are refused until a signing secret is set. Tap Edit to set one.',
                    ),
                  ],
                  const SectionLabel('Instruction'),
                  SelectableText(
                    r.instruction,
                    style: TextStyle(color: p.text, fontSize: 15.5, height: 1.45),
                  ),
                  if (r.hookUrl != null && r.hookUrl!.isNotEmpty) ...[
                    const SectionLabel('Events go to'),
                    RowGroup(
                      children: [
                        ListTile(
                          title: Text(
                            r.hookUrl!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.text, fontSize: 14),
                          ),
                          trailing: IconButton(
                            tooltip: 'Copy address',
                            icon: Icon(Ic.copy, size: 20, color: p.textFaint),
                            onPressed: () {
                              tap();
                              Clipboard.setData(ClipboardData(text: r.hookUrl!));
                              ScaffoldMessenger.of(context)
                                  .showSnackBar(const SnackBar(content: Text('Copied')));
                            },
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                      child: Text(
                        'Paste this into ${_pasteInto[r.source] ?? _pasteInto['webhook']}.',
                        style: TextStyle(color: p.textFaint, fontSize: 13, height: 1.4),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (_notice != null) ...[
                    Notice(_notice!, error: false),
                    const SizedBox(height: 10),
                  ],
                  if (_error != null) ...[Notice(_error!), const SizedBox(height: 10)],
                  PillButton(
                    label: 'Run now',
                    icon: Ic.playArrowRounded,
                    busy: _running,
                    onPressed: _runNow,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Drafts only: nothing is sent, posted or bought.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textFaint, fontSize: 13),
                    ),
                  ),
                  const SectionLabel('Recent runs'),
                  if (runs == null)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (runs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      child: Text(
                        'It hasn’t run yet.',
                        style: TextStyle(color: p.textFaint, fontSize: 14.5),
                      ),
                    )
                  else
                    RowGroup(
                      children: [
                        for (final run in runs)
                          ListTile(
                            leading: Icon(
                              switch (run.status) {
                                'started' => Ic.checkCircleOutline,
                                'queued' => Ic.hourglassEmpty,
                                _ => Ic.errorOutline,
                              },
                              color: run.status == 'refused' || run.status == 'missed'
                                  ? p.danger
                                  : p.textDim,
                            ),
                            title: Text(
                              '${_runStatus[run.status] ?? run.status} · ${run.trigger == 'test'
                                  ? 'Run now'
                                  : run.trigger == 'event'
                                  ? 'Event'
                                  : 'On schedule'}',
                              style: TextStyle(color: p.text, fontSize: 15),
                            ),
                            subtitle: Text(
                              [
                                _at(run.createdAt),
                                if (run.detail.isNotEmpty) run.detail,
                              ].join(' · '),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: p.textFaint, fontSize: 13),
                            ),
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

/// How often a routine runs; each makes one shape of cron.
enum _Every { day, weekdays, week, hour }

const _everyLabel = {
  _Every.day: 'Every day',
  _Every.weekdays: 'Weekdays',
  _Every.week: 'Every week',
  _Every.hour: 'Every hour',
};

/// The cron for a time picked [offset] ahead of the zone the routine is saved in. That
/// is zero when it is saved in the phone's own zone (or, when editing, its own). Where
/// the phone can't name its zone it is saved in UTC, shifted by the phone's offset —
/// moving the day too when the shift crosses midnight.
String scheduleCron(String every, TimeOfDay time, int weekday, [Duration offset = Duration.zero]) {
  final local = time.hour * 60 + time.minute;
  if (every == 'hour') return '${(time.minute - offset.inMinutes) % 60} * * * *';
  final utc = local - offset.inMinutes;
  final shift = (utc / 1440).floor();
  final minutes = utc % 1440;
  final at = '${minutes % 60} ${minutes ~/ 60}';
  return switch (every) {
    'weekdays' =>
      '$at * * ${switch (shift) {
        -1 => '0-4',
        1 => '2-6',
        _ => '1-5',
      }}',
    'week' => '$at * * ${(weekday + shift) % 7}',
    _ => '$at * * *',
  };
}

/// A cron the sheet's choices can make, read back; null for any other (kept as is).
({_Every every, TimeOfDay time, int weekday})? _parseCron(String? cron) {
  final m = RegExp(r'^(\d{1,2}) (\*|\d{1,2}) \* \* (\*|1-5|[0-6])$').firstMatch(cron ?? '');
  if (m == null) return null;
  final minute = int.parse(m[1]!);
  if (minute > 59) return null;
  if (m[2] == '*') {
    return m[3] == '*'
        ? (every: _Every.hour, time: TimeOfDay(hour: 0, minute: minute), weekday: 1)
        : null;
  }
  final hour = int.parse(m[2]!);
  if (hour > 23) return null;
  final time = TimeOfDay(hour: hour, minute: minute);
  return switch (m[3]) {
    '*' => (every: _Every.day, time: time, weekday: 1),
    '1-5' => (every: _Every.weekdays, time: time, weekday: 1),
    final d => (every: _Every.week, time: time, weekday: int.parse(d!)),
  };
}

/// A new routine, or the changes to [routine]: closes with the draft to create, or only
/// the fields that changed.
class _RoutineSheet extends StatefulWidget {
  const _RoutineSheet({this.routine});
  final Routine? routine;

  @override
  State<_RoutineSheet> createState() => _RoutineSheetState();
}

class _RoutineSheetState extends State<_RoutineSheet> {
  late final Routine? _old = widget.routine;
  late final _name = TextEditingController(text: _old?.name ?? '');
  late final _instruction = TextEditingController(text: _old?.instruction ?? '');
  late final _events = TextEditingController(text: _old?.match.events.join(', ') ?? '');
  late final _contains = TextEditingController(text: _old?.match.contains ?? '');
  late final _actor = TextEditingController(text: _old?.match.actor ?? '');
  final _secret = TextEditingController();
  late final _parsed = _parseCron(_old?.cron);
  late String _kind = _old?.kind ?? 'schedule';
  late String _source = _old?.source ?? 'github';

  /// Null: a schedule the choices can't make, kept as it is unless one is picked.
  late _Every? _every = _old == null || _old.kind != 'schedule' ? _Every.weekdays : _parsed?.every;
  late TimeOfDay _time = _parsed?.time ?? const TimeOfDay(hour: 9, minute: 0);
  late int _weekday = _parsed?.weekday ?? 1;
  late bool _drafts = _old?.approval == 'drafts';

  /// The zone a new routine is saved in: the phone's, once read; null means UTC.
  String? _zone;

  @override
  void initState() {
    super.initState();
    if (_old == null) {
      phoneZone().then((z) {
        if (mounted) setState(() => _zone = z);
      });
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _instruction, _events, _contains, _actor, _secret]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null) setState(() => _time = picked);
  }

  Json get _match => {
    'events': [
      for (final e in _events.text.split(','))
        if (e.trim().isNotEmpty) e.trim(),
    ],
    'contains': _contains.text.trim(),
    'actor': _actor.text.trim(),
  };

  Json _draft() {
    final old = _old;
    final schedule = _kind == 'schedule';
    if (old == null) {
      return {
        'name': _name.text.trim(),
        'instruction': _instruction.text.trim(),
        'kind': _kind,
        'cron': schedule
            ? scheduleCron(
                _every!.name,
                _time,
                _weekday,
                _zone == null ? DateTime.now().timeZoneOffset : Duration.zero,
              )
            : null,
        'timezone': _zone ?? 'UTC',
        'source': schedule ? null : _source,
        'inputs': '',
        'output': '',
        'approval': _drafts ? 'drafts' : 'default',
        'when_missing': '',
        'active': true,
        'match': schedule ? {'events': <String>[], 'contains': '', 'actor': ''} : _match,
        if (!schedule && _secret.text.isNotEmpty) 'signing_secret': _secret.text,
      };
    }
    // An edit keeps the routine's own zone: the times shown are in it.
    final cron = schedule && _every != null
        ? scheduleCron(_every!.name, _time, _weekday)
        : old.cron;
    final m = _match;
    final filtered =
        (m['events'] as List).join(',') != old.match.events.join(',') ||
        m['contains'] != old.match.contains ||
        m['actor'] != old.match.actor;
    return {
      if (_name.text.trim() != old.name) 'name': _name.text.trim(),
      if (_instruction.text.trim() != old.instruction) 'instruction': _instruction.text.trim(),
      if (schedule && cron != old.cron) 'cron': cron,
      if (!schedule && filtered) 'match': m,
      if ((_drafts ? 'drafts' : 'default') != old.approval)
        'approval': _drafts ? 'drafts' : 'default',
      if (!schedule && _secret.text.isNotEmpty) 'signing_secret': _secret.text,
    };
  }

  Widget _chips<T>(Map<T, String> options, T? value, ValueChanged<T> onPick) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final MapEntry(:key, value: label) in options.entries)
        ChoiceChip(
          label: Text(label),
          selected: value == key,
          showCheckmark: false,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onSelected: (_) => setState(() => onPick(key)),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final old = _old;
    final ready = _name.text.trim().isNotEmpty && _instruction.text.trim().isNotEmpty;
    final signed = _source == 'github' || _source == 'slack';
    Widget field(TextEditingController c, String hint, {bool secret = false, int lines = 1}) =>
        TextField(
          controller: c,
          onChanged: (_) => setState(() {}),
          obscureText: secret,
          autocorrect: !secret,
          enableSuggestions: !secret,
          minLines: lines,
          maxLines: secret ? 1 : lines + 3,
          textCapitalization: secret ? TextCapitalization.none : TextCapitalization.sentences,
          style: TextStyle(color: p.text, fontSize: 16),
          decoration: fieldDecoration(context, hint: hint),
        );
    final zoneNote = old != null
        ? (old.timezone.isNotEmpty && old.timezone != _phoneZone
              ? 'Times are in ${old.timezone}.'
              : null)
        : (_zone == null ? 'Your phone’s time, saved in UTC.' : null);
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
                old == null ? 'New routine' : 'Edit routine',
                style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
              field(_name, 'Name, like “Morning price check”'),
              const SizedBox(height: 10),
              field(_instruction, 'What should it do each time?', lines: 3),
              // The kind is chosen once: an edit keeps it, as on the web.
              if (old == null) ...[
                const SectionLabel('Runs'),
                _chips(
                  const {'schedule': 'On a schedule', 'event': 'When something happens'},
                  _kind,
                  (k) => _kind = k,
                ),
              ],
              if (_kind == 'schedule') ...[
                const SectionLabel('When'),
                _chips(_everyLabel, _every, (e) => _every = e),
                const SizedBox(height: 10),
                if (_every == null)
                  Text(
                    'Custom schedule: ${old?.cron ?? ''}. Pick one above to replace it.',
                    style: TextStyle(color: p.textDim, fontSize: 14.5, height: 1.4),
                  )
                else if (_every == _Every.hour)
                  DropdownButtonFormField<int>(
                    initialValue: const [0, 15, 30, 45].contains(_time.minute) ? _time.minute : 0,
                    isExpanded: true,
                    dropdownColor: p.surface,
                    decoration: fieldDecoration(context),
                    items: [
                      for (final m in const [0, 15, 30, 45])
                        DropdownMenuItem(
                          value: m,
                          child: Text('At ${m.toString().padLeft(2, '0')} past the hour'),
                        ),
                    ],
                    onChanged: (v) => setState(() => _time = TimeOfDay(hour: 0, minute: v ?? 0)),
                  )
                else ...[
                  if (_every == _Every.week)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: DropdownButtonFormField<int>(
                        initialValue: _weekday,
                        isExpanded: true,
                        dropdownColor: p.surface,
                        decoration: fieldDecoration(context),
                        items: [
                          for (var d = 0; d < 7; d++)
                            DropdownMenuItem(value: d, child: Text('On ${_days[d]}')),
                        ],
                        onChanged: (v) => setState(() => _weekday = v ?? _weekday),
                      ),
                    ),
                  PillButton(
                    label: 'At ${_time.format(context)}',
                    icon: Ic.schedule,
                    kind: ButtonKind.secondary,
                    onPressed: _pickTime,
                  ),
                ],
                if (zoneNote != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(zoneNote, style: TextStyle(color: p.textFaint, fontSize: 13)),
                  ),
              ] else ...[
                const SectionLabel('From'),
                if (old == null)
                  _chips(
                    const {'github': 'GitHub', 'slack': 'Slack', 'webhook': 'Any webhook'},
                    _source,
                    (s) => _source = s,
                  )
                else
                  Text(_sources[_source] ?? _source, style: TextStyle(color: p.text, fontSize: 16)),
                SectionLabel('Only these · leave blank for every delivery'),
                field(
                  _events,
                  _source == 'slack'
                      ? 'Events, like app_mention, message'
                      : 'Events, like issues.opened, pull_request',
                ),
                const SizedBox(height: 10),
                field(_contains, 'Containing (optional)'),
                const SizedBox(height: 10),
                field(_actor, 'From user (optional)'),
                SectionLabel(
                  old != null && old.hasSecret
                      ? 'Signing secret · type a new one to replace it'
                      : signed
                      ? 'Signing secret · required'
                      : 'Signing secret · recommended',
                ),
                field(_secret, 'Signing secret', secret: true),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    signed
                        ? 'Deliveries without it are refused.'
                        : 'So only the real sender can start it.',
                    style: TextStyle(color: p.textDim, fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _drafts,
                onChanged: (v) => setState(() => _drafts = v),
                title: Text('Drafts only', style: TextStyle(color: p.text)),
                subtitle: Text(
                  'It never sends, posts or buys: it leaves drafts for you.',
                  style: TextStyle(color: p.textFaint, fontSize: 13),
                ),
              ),
              const SizedBox(height: 14),
              PillButton(
                label: old == null ? 'Create routine' : 'Save',
                onPressed: ready ? () => Navigator.pop<Json>(context, _draft()) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
