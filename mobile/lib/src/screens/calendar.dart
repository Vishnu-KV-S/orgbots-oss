import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import 'routines.dart' show phoneZone;

/// The calendar — Orgbots' own, kept on the server: a month, and the day picked in it.
/// Events belong to the person's main space or to a project, picked at the top; an
/// agent can be an attendee, and is woken when its event starts. Reminders come to this
/// phone as notifications.
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key, this.projectId});

  /// The project whose calendar opens first; null for the main space.
  final String? projectId;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  late String? _projectId = widget.projectId;
  List<Project> _projects = const [];
  List<Bot> _bots = const [];
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _day = _dateOnly(DateTime.now());
  CalendarPage? _page;
  String? _error;
  int _loads = 0;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadSpaces();
      _load();
    });
  }

  /// The grid's first and last day: whole weeks, Monday first.
  DateTime get _gridStart => _month.subtract(Duration(days: _month.weekday - 1));
  DateTime get _gridEnd => _gridStart.add(const Duration(days: 42));

  Future<void> _loadSpaces() async {
    try {
      final results = await Future.wait([_api.listProjects(), _api.listBots()]);
      if (!mounted) return;
      setState(() {
        _projects = results[0] as List<Project>;
        _bots = results[1] as List<Bot>;
      });
    } on ApiError {
      // The calendar works without them: no project switcher, no agents to invite.
    }
  }

  Future<void> _load() async {
    final ticket = ++_loads;
    try {
      final page = await _api.listEvents(_gridStart, _gridEnd, projectId: _projectId);
      if (!mounted || ticket != _loads) return;
      setState(() {
        _page = page;
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted && ticket == _loads) setState(() => _error = e.message);
    }
  }

  void _moveMonth(int by) {
    setState(() {
      _month = DateTime(_month.year, _month.month + by);
      _day = _month;
      _page = null;
    });
    _load();
  }

  List<CalOccurrence> _on(DateTime day) {
    final next = day.add(const Duration(days: 1));
    return (_page?.occurrences ?? const <CalOccurrence>[])
        .where((o) => o.start.isBefore(next) && o.end.isAfter(day))
        .toList();
  }

  List<Bot> get _spaceAgents => _bots
      .where((b) => _projectId == null ? b.projectId == null : b.projectId == _projectId)
      .toList();

  Future<void> _edit({CalEvent? event}) async {
    final fields = await EventEditor.show(context, event: event, day: _day, agents: _spaceAgents);
    if (fields == null) return;
    try {
      if (event == null) {
        await _api.createEvent(fields, projectId: _projectId);
      } else {
        await _api.updateEvent(event.id, fields);
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
  }

  Future<void> _open(CalOccurrence o) async {
    final action = await showGlassSheet<_EventAction>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _EventSheet(occurrence: o),
    );
    if (action == null || !mounted) return;
    final p = Palette.of(context);
    switch (action) {
      case _EventAction.edit:
        await _edit(event: o.event);
      case _EventAction.skip:
        await _run(() => _api.skipOccurrence(o.event.id, o.start));
      case _EventAction.delete:
        final sure = await showGlassDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Delete “${o.event.title}”?'),
            content: Text(
              o.event.repeats
                  ? 'Every occurrence of it goes. To drop only this one, cancel it instead.'
                  : 'It goes from everyone’s calendar.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text('Delete', style: TextStyle(color: p.danger)),
              ),
            ],
          ),
        );
        if (sure == true) await _run(() => _api.deleteEvent(o.event.id));
    }
  }

  Future<void> _run(Future<Object?> Function() action) async {
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final today = _dateOnly(DateTime.now());
    final dayEvents = _on(_day);
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Calendar'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: GlassButton(
                outlined: true,
                icon: Ic.add,
                tooltip: 'New event',
                onPressed: () => _edit(),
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
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_projects.isNotEmpty)
                    SizedBox(
                      height: 40,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final (id, name) in [
                            (null, 'Main'),
                            for (final pr in _projects) (pr.id, pr.name),
                          ])
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(name),
                                selected: _projectId == id,
                                onSelected: (_) {
                                  setState(() {
                                    _projectId = id;
                                    _page = null;
                                  });
                                  _load();
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (_error != null) ...[const SizedBox(height: 10), Notice(_error!)],
                  const SizedBox(height: 10),
                  GlassCard(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
                      child: _MonthGrid(
                        month: _month,
                        start: _gridStart,
                        selected: _day,
                        today: today,
                        busy: (day) => _on(day).isNotEmpty,
                        onPick: (day) => setState(() => _day = day),
                        onMove: _moveMonth,
                      ),
                    ),
                  ),
                  SectionLabel(_dayTitle(_day, today)),
                  if (_page == null && _error == null)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (dayEvents.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Text(
                        'Nothing on this day.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.textFaint, fontSize: 15),
                      ),
                    ),
                  for (final o in dayEvents) _OccurrenceRow(occurrence: o, onTap: () => _open(o)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

DateTime _dateOnly(DateTime t) => DateTime(t.year, t.month, t.day);

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String _dayTitle(DateTime day, DateTime today) {
  final name = '${_weekdays[day.weekday - 1]} ${day.day} ${_months[day.month - 1]}';
  if (day == today) return 'Today · $name';
  if (day == today.add(const Duration(days: 1))) return 'Tomorrow · $name';
  return name;
}

String _clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String _span(CalOccurrence o) => o.event.allDay ? 'All day' : '${_clock(o.start)}–${_clock(o.end)}';

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.start,
    required this.selected,
    required this.today,
    required this.busy,
    required this.onPick,
    required this.onMove,
  });
  final DateTime month;
  final DateTime start;
  final DateTime selected;
  final DateTime today;
  final bool Function(DateTime) busy;
  final ValueChanged<DateTime> onPick;
  final ValueChanged<int> onMove;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Previous month',
              icon: Icon(Ic.arrowBack, color: p.text, size: 20),
              onPressed: () => onMove(-1),
            ),
            Expanded(
              child: Text(
                '${_months[month.month - 1]} ${month.year}',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: 'Next month',
              icon: Icon(Ic.arrowForward, color: p.text, size: 20),
              onPressed: () => onMove(1),
            ),
          ],
        ),
        Row(
          children: [
            for (final d in ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
              Expanded(
                child: Text(
                  d,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.textFaint, fontSize: 12.5),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var week = 0; week < 6; week++)
          Row(
            children: [
              for (var d = 0; d < 7; d++)
                Expanded(child: _dayCell(context, start.add(Duration(days: week * 7 + d)))),
            ],
          ),
      ],
    );
  }

  Widget _dayCell(BuildContext context, DateTime raw) {
    final p = Palette.of(context);
    final day = _dateOnly(raw);
    final inMonth = day.month == month.month;
    final isSelected = day == selected;
    final isToday = day == today;
    return Semantics(
      button: true,
      selected: isSelected,
      label: '${day.day} ${_months[day.month - 1]}${busy(day) ? ', has events' : ''}',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => onPick(day),
        child: SizedBox(
          height: 44,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isSelected ? p.accent : (isToday ? p.raised : null),
                ),
                child: Text(
                  '${day.day}',
                  style: TextStyle(
                    color: isSelected ? p.onAccent : (inMonth ? p.text : p.textFaint),
                    fontSize: 15,
                    fontWeight: isToday || isSelected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              Container(
                width: 5,
                height: 5,
                margin: const EdgeInsets.only(top: 2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: busy(day) ? p.signal : Colors.transparent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OccurrenceRow extends StatelessWidget {
  const _OccurrenceRow({required this.occurrence, required this.onTap});
  final CalOccurrence occurrence;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final e = occurrence.event;
    final agents = e.attendees.where((a) => a.kind == 'agent').map((a) => a.name);
    final detail = [
      if (e.location.isNotEmpty) e.location,
      if (agents.isNotEmpty) 'Agents: ${agents.join(', ')}',
      if (e.repeats) e.repeatText,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 4,
                  height: 40,
                  decoration: BoxDecoration(
                    color: p.signal,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e.title,
                        style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(_span(occurrence), style: TextStyle(color: p.textDim, fontSize: 14)),
                      if (detail.isNotEmpty)
                        Text(
                          detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.textFaint, fontSize: 13),
                        ),
                    ],
                  ),
                ),
                if (e.repeats) Icon(Ic.refresh, size: 16, color: p.textFaint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _EventAction { edit, skip, delete }

class _EventSheet extends StatelessWidget {
  const _EventSheet({required this.occurrence});
  final CalOccurrence occurrence;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final o = occurrence;
    final e = o.event;
    Widget line(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Icon(icon, size: 18, color: p.textDim),
          Expanded(
            child: Text(text, style: TextStyle(color: p.text, fontSize: 15, height: 1.35)),
          ),
        ],
      ),
    );
    Widget action(_EventAction a, IconData icon, String label, {bool danger = false}) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: danger ? p.danger : p.text),
      title: Text(label, style: TextStyle(color: danger ? p.danger : p.text)),
      onTap: () => Navigator.pop(context, a),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              e.title,
              style: TextStyle(color: p.text, fontSize: 21, fontWeight: FontWeight.w600),
            ),
            line(
              Ic.schedule,
              '${_dayTitle(_dateOnly(o.start), _dateOnly(DateTime.now()))} · ${_span(o)}',
            ),
            if (e.repeats) line(Ic.refresh, _capital(e.repeatText)),
            if (e.location.isNotEmpty) line(Ic.nearMeOutlined, e.location),
            if (e.attendees.isNotEmpty)
              line(
                Ic.groupOutlined,
                e.attendees.map((a) => a.kind == 'agent' ? '${a.name} (agent)' : a.name).join(', '),
              ),
            if (e.reminders.isNotEmpty)
              line(Ic.notificationsOutlined, 'Reminder ${e.reminders.map(_before).join(', ')}'),
            if (e.notes.isNotEmpty) line(Ic.descriptionOutlined, e.notes),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'Made by ${e.createdBy.isEmpty ? 'someone' : e.createdBy}'
                '${e.updatedBy.isNotEmpty && e.updatedBy != e.createdBy ? ' · changed by ${e.updatedBy}' : ''}',
                style: TextStyle(color: p.textFaint, fontSize: 13),
              ),
            ),
            const SizedBox(height: 8),
            action(_EventAction.edit, Ic.editOutlined, 'Edit'),
            if (e.repeats) action(_EventAction.skip, Ic.close, 'Cancel only this one'),
            action(_EventAction.delete, Ic.deleteOutline, 'Delete event', danger: true),
          ],
        ),
      ),
    );
  }
}

String _capital(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _before(int minutes) => switch (minutes) {
  0 => 'at the start',
  < 60 => '$minutes min before',
  1440 => '1 day before',
  _ when minutes % 1440 == 0 => '${minutes ~/ 1440} days before',
  _ when minutes % 60 == 0 => '${minutes ~/ 60} h before',
  _ => '$minutes min before',
};

// --- the editor ------------------------------------------------------------------------------

const _repeats = [
  ('', 'Does not repeat'),
  ('daily', 'Every day'),
  ('weekdays', 'Every weekday'),
  ('weekly', 'Every week'),
  ('fortnightly', 'Every 2 weeks'),
  ('monthly', 'Every month'),
  ('yearly', 'Every year'),
];
const _reminderChoices = [-1, 0, 5, 10, 15, 30, 60, 1440];

/// A new event, or changes to one: the fields the API takes, or null if dismissed.
class EventEditor extends StatefulWidget {
  const EventEditor({super.key, this.event, required this.day, required this.agents});
  final CalEvent? event;
  final DateTime day;
  final List<Bot> agents;

  static Future<Json?> show(
    BuildContext context, {
    CalEvent? event,
    required DateTime day,
    required List<Bot> agents,
  }) => showGlassSheet<Json>(
    context: context,
    isScrollControlled: true,
    builder: (context) => EventEditor(event: event, day: day, agents: agents),
  );

  @override
  State<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends State<EventEditor> {
  late final _title = TextEditingController(text: widget.event?.title ?? '');
  late final _location = TextEditingController(text: widget.event?.location ?? '');
  late final _notes = TextEditingController(text: widget.event?.notes ?? '');
  late final _people = TextEditingController(
    text: (widget.event?.attendees ?? const <CalAttendee>[])
        .where((a) => a.kind == 'person')
        .map((a) => a.email.isEmpty ? a.name : '${a.name} <${a.email}>')
        .join(', '),
  );
  late bool _allDay = widget.event?.allDay ?? false;
  late DateTime _start =
      widget.event?.start ??
      DateTime(widget.day.year, widget.day.month, widget.day.day, _nextHour().hour);
  late DateTime _end = widget.event == null
      ? _start.add(const Duration(hours: 1))
      : (widget.event!.allDay
            ? widget.event!.end.subtract(const Duration(days: 1))
            : widget.event!.end);
  late String _repeat = _initialRepeat();
  late int _reminder = (widget.event?.reminders.isEmpty ?? false)
      ? -1
      : (widget.event?.reminders.first ?? 10);
  late final Set<String> _agents = {
    for (final a in widget.event?.attendees ?? const <CalAttendee>[])
      if (a.kind == 'agent') a.id,
  };
  String? _problem;

  static DateTime _nextHour() => DateTime.now().add(const Duration(hours: 1));

  String _initialRepeat() {
    final e = widget.event;
    if (e == null || !e.repeats) return '';
    const known = {
      'FREQ=DAILY': 'daily',
      'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR': 'weekdays',
      'FREQ=WEEKLY': 'weekly',
      'FREQ=WEEKLY;INTERVAL=2': 'fortnightly',
      'FREQ=MONTHLY': 'monthly',
      'FREQ=YEARLY': 'yearly',
    };
    return known[e.repeat] ?? e.repeat;
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    _people.dispose();
    super.dispose();
  }

  Future<void> _pickDate(bool start) async {
    final current = start ? _start : _end;
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      final moved = DateTime(picked.year, picked.month, picked.day, current.hour, current.minute);
      if (start) {
        final length = _end.difference(_start);
        _start = moved;
        _end = moved.add(length);
      } else {
        _end = moved;
      }
    });
  }

  Future<void> _pickTime(bool start) async {
    final current = start ? _start : _end;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
    );
    if (picked == null) return;
    setState(() {
      final moved = DateTime(current.year, current.month, current.day, picked.hour, picked.minute);
      if (start) {
        final length = _end.difference(_start);
        _start = moved;
        _end = moved.add(length);
      } else {
        _end = moved;
      }
    });
  }

  String _iso(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _problem = 'Give the event a title.');
      return;
    }
    final lastDay = _dateOnly(_end);
    if (_allDay ? lastDay.isBefore(_dateOnly(_start)) : !_end.isAfter(_start)) {
      setState(() => _problem = 'The event has to end after it starts.');
      return;
    }
    final zone = await phoneZone() ?? 'UTC';
    if (!mounted) return;
    final people = _people.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).map((s) {
      final m = RegExp(r'^(.*?)\s*<([^>]+)>$').firstMatch(s);
      if (m != null) return CalAttendee(kind: 'person', name: m[1]!, email: m[2]!);
      return s.contains('@') && !s.contains(' ')
          ? CalAttendee(kind: 'person', name: s, email: s)
          : CalAttendee(kind: 'person', name: s);
    });
    Navigator.pop(context, <String, dynamic>{
      'title': title,
      'timezone': zone,
      'all_day': _allDay,
      'start': _allDay ? _iso(_start) : '${_iso(_start)}T${_clock(_start)}',
      // An all-day event ends the midnight after its last day.
      'end': _allDay ? _iso(lastDay.add(const Duration(days: 1))) : '${_iso(_end)}T${_clock(_end)}',
      'repeat': _repeat.isEmpty ? 'none' : _repeat,
      'location': _location.text.trim(),
      'notes': _notes.text.trim(),
      'reminders': _reminder < 0 ? <int>[] : [_reminder],
      'attendees': [
        for (final b in widget.agents)
          if (_agents.contains(b.id)) CalAttendee(kind: 'agent', name: b.name, id: b.id).toJson(),
        ...people.map((a) => a.toJson()),
      ],
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final known = _repeats.any((r) => r.$1 == _repeat);
    Widget when(String label, DateTime t, bool start) => Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: 56,
          child: Text(label, style: TextStyle(color: p.textDim, fontSize: 14)),
        ),
        TextButton(
          onPressed: () => _pickDate(start),
          child: Text(
            '${_weekdays[t.weekday - 1].substring(0, 3)} ${t.day} ${_months[t.month - 1].substring(0, 3)} ${t.year}',
          ),
        ),
        if (!_allDay) TextButton(onPressed: () => _pickTime(start), child: Text(_clock(t))),
      ],
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(
              widget.event == null ? 'New event' : 'Edit event',
              style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
            ),
            TextField(
              controller: _title,
              autofocus: widget.event == null,
              textCapitalization: TextCapitalization.sentences,
              decoration: fieldDecoration(context, hint: 'Title'),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _allDay,
              title: Text('All day', style: TextStyle(color: p.text)),
              onChanged: (v) => setState(() => _allDay = v),
            ),
            when('Starts', _start, true),
            when('Ends', _end, false),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _repeat,
              decoration: fieldDecoration(context),
              items: [
                for (final (value, label) in _repeats)
                  DropdownMenuItem(value: value, child: Text(label)),
                if (!known) DropdownMenuItem(value: _repeat, child: const Text('Custom repeat')),
              ],
              onChanged: (v) => setState(() => _repeat = v ?? ''),
            ),
            DropdownButtonFormField<int>(
              isExpanded: true,
              initialValue: _reminderChoices.contains(_reminder) ? _reminder : 10,
              decoration: fieldDecoration(context),
              items: [
                for (final m in _reminderChoices)
                  DropdownMenuItem(
                    value: m,
                    child: Text(m < 0 ? 'No reminder' : 'Remind ${_before(m)}'),
                  ),
              ],
              onChanged: (v) => setState(() => _reminder = v ?? 10),
            ),
            TextField(
              controller: _location,
              decoration: fieldDecoration(context, hint: 'Location or link'),
            ),
            if (widget.agents.isNotEmpty) ...[
              Text(
                'Agents attending — woken when it starts',
                style: TextStyle(color: p.textDim, fontSize: 13.5),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final b in widget.agents)
                    FilterChip(
                      label: Text(b.name),
                      selected: _agents.contains(b.id),
                      onSelected: (on) =>
                          setState(() => on ? _agents.add(b.id) : _agents.remove(b.id)),
                    ),
                ],
              ),
            ],
            TextField(
              controller: _people,
              decoration: fieldDecoration(context, hint: 'People: Asha <asha@company.com>, Ravi'),
            ),
            TextField(
              controller: _notes,
              minLines: 2,
              maxLines: 6,
              decoration: fieldDecoration(context, hint: 'Notes'),
            ),
            if (_problem != null) Notice(_problem!),
            FilledButton(onPressed: _save, child: Text(widget.event == null ? 'Add' : 'Save')),
          ],
        ),
      ),
    );
  }
}
