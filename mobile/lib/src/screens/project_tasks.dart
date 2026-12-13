import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/page.dart';
import '../widgets/rows.dart';

/// A project's task board, as a company's: what is blocked and in review first, then
/// what is being done and what is to do, and what is done last — each task with its
/// owner and due date. Agents move their own; the person can move any.
const taskStatuses = ['blocked', 'review', 'doing', 'todo', 'done', 'cancelled'];

/// Off the board's open work: finished, or dropped.
const closedStatuses = {'done', 'cancelled'};

const statusWords = {
  'todo': 'To do',
  'doing': 'In progress',
  'review': 'In review',
  'done': 'Done',
  'blocked': 'Blocked',
  'cancelled': 'Cancelled',
};

const statusIcons = {
  'todo': Ic.radioButtonUnchecked,
  'doing': Ic.hourglassEmpty,
  'review': Ic.visibilityOutlined,
  'done': Ic.checkCircleOutline,
  'blocked': Ic.errorOutline,
  'cancelled': Ic.close,
};

const roleWords = {'lead': 'Lead', 'member': 'Member', 'reviewer': 'Reviewer'};

/// A small chip for an agent's role in its project.
class RoleChip extends StatelessWidget {
  const RoleChip(this.role, {super.key});
  final String role;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final lead = role == 'lead';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: lead ? p.text.withValues(alpha: 0.1) : Colors.transparent,
        border: Border.all(color: p.lineStrong),
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Text(
        roleWords[role] ?? role,
        style: TextStyle(
          color: lead ? p.text : p.textDim,
          fontSize: 11.5,
          fontWeight: lead ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }
}

class ProjectTasks extends StatefulWidget {
  const ProjectTasks({super.key, required this.project});
  final Project project;

  @override
  State<ProjectTasks> createState() => _ProjectTasksState();
}

class _ProjectTasksState extends State<ProjectTasks> {
  List<ProjectTask>? _tasks;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(ProjectTasks old) {
    super.didUpdateWidget(old);
    // The project page reloads every few seconds; the board follows it.
    if (old.project != widget.project) _load();
  }

  Future<void> _load() async {
    try {
      final tasks = await _api.listTasks(widget.project.id);
      if (mounted) {
        setState(() {
          _tasks = tasks;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open(ProjectTask t) async {
    tap();
    await showTaskSheet(context, widget.project, t);
    await _load();
  }

  Future<void> _new() async {
    tap();
    await showNewTask(context, widget.project);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final tasks = _tasks;
    if (tasks == null) {
      return Padding(
        padding: const EdgeInsets.all(40),
        child: Center(
          child: _error != null ? Notice(_error!) : const CircularProgressIndicator.adaptive(),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tasks.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 32, 32, 16),
            child: Text(
              'No tasks yet. Add one, or ask the project’s lead to plan the work — its '
              'agents take tasks, move them along and send them to review.',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textFaint, fontSize: 15.5, height: 1.45),
            ),
          ),
        for (final status in taskStatuses)
          if (tasks.where((t) => t.status == status).toList() case final group
              when group.isNotEmpty) ...[
            GroupLabel('${statusWords[status]} · ${group.length}'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: RowGroup(
                children: [for (final t in group) _TaskRow(task: t, onTap: () => _open(t))],
              ),
            ),
          ],
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: PillButton(
            label: 'New task',
            icon: Ic.add,
            kind: ButtonKind.secondary,
            onPressed: _new,
          ),
        ),
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task, required this.onTap});
  final ProjectTask task;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final t = task;
    final late =
        t.due != null && !closedStatuses.contains(t.status) && t.due!.isBefore(DateTime.now());
    final last = t.notes.trim().isEmpty ? '' : t.notes.trim().split('\n').last;
    return ListTile(
      minTileHeight: 60,
      onTap: onTap,
      leading: Icon(
        statusIcons[t.status],
        size: 22,
        color: t.status == 'blocked'
            ? p.danger
            : (closedStatuses.contains(t.status) ? p.textFaint : p.textDim),
      ),
      title: Text(
        '#${t.number}  ${t.title}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: closedStatuses.contains(t.status) ? p.textDim : p.text,
          fontWeight: FontWeight.w500,
          decoration: closedStatuses.contains(t.status) ? TextDecoration.lineThrough : null,
          decorationColor: p.textFaint,
        ),
      ),
      subtitle: Text(
        [
          t.ownerName ?? 'Unassigned',
          if (t.due != null) '${late ? 'overdue · ' : 'due '}${_day(t.due!)}',
          if (last.isNotEmpty) last,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: late ? p.danger : p.textFaint, fontSize: 13),
      ),
      trailing: Icon(Ic.chevronRightRounded, color: p.textFaint),
    );
  }
}

String _day(DateTime d) {
  final l = d.toLocal();
  const months = [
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
  return '${l.day} ${months[l.month - 1]}';
}

/// Choose an agent of the project, or nobody.
Future<ProjectBot?> _pickOwner(BuildContext context, Project project, {String? current}) async {
  final picked = await showActions<String>(
    context,
    title: 'Who does it?',
    actions: [
      for (final b in project.bots)
        SheetAction(
          b.id,
          '${b.name}${b.id == current ? '  ✓' : ''}',
          b.role == 'lead' ? Ic.pushPin : Ic.smartToyOutlined,
        ),
      const SheetAction('', 'Nobody yet', Ic.close),
    ],
  );
  if (picked == null) return null;
  return project.bots.where((b) => b.id == picked).firstOrNull ?? _nobody;
}

/// "Nobody yet", picked: the task is given to no one.
final _nobody = ProjectBot(
  id: '',
  name: '',
  label: '',
  parentBotId: null,
  appearance: const {},
  unread: false,
  needsAttention: false,
  working: false,
);

/// A task in full: what it is, who has it, where it is, and its log — and the
/// person's hand on all of it.
Future<void> showTaskSheet(BuildContext context, Project project, ProjectTask task) =>
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TaskSheet(project: project, task: task),
    );

class _TaskSheet extends StatefulWidget {
  const _TaskSheet({required this.project, required this.task});
  final Project project;
  final ProjectTask task;

  @override
  State<_TaskSheet> createState() => _TaskSheetState();
}

class _TaskSheetState extends State<_TaskSheet> {
  late ProjectTask _task = widget.task;
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _change(Json fields) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final after = await SessionScope.read(context).api
          .updateTask(widget.project.id, _task.number, fields);
      if (mounted) setState(() => _task = after);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final t = _task;
    final height = MediaQuery.sizeOf(context).height;
    final log = t.notes.trim().isEmpty ? const <String>[] : t.notes.trim().split('\n');
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height * 0.88),
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '#${t.number}  ${t.title}',
                    style: TextStyle(
                      color: p.text,
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Ic.close, size: 20, color: p.textDim),
                ),
              ],
            ),
            Text(
              [
                'Added by ${t.createdBy.isEmpty ? 'you' : t.createdBy}',
                if (t.due != null) 'due ${_day(t.due!)}',
              ].join(' · '),
              style: TextStyle(color: p.textFaint, fontSize: 13),
            ),
            if (t.detail.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(t.detail, style: TextStyle(color: p.text, fontSize: 15, height: 1.45)),
            ],
            const SizedBox(height: 18),
            Text('Status', style: TextStyle(color: p.textDim, fontSize: 13.5)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in ['todo', 'doing', 'review', 'done', 'blocked', 'cancelled'])
                  ChoiceChip(
                    label: Text(statusWords[s]!),
                    avatar: Icon(statusIcons[s], size: 16),
                    selected: t.status == s,
                    showCheckmark: false,
                    onSelected: _busy || t.status == s
                        ? null
                        : (_) {
                            tap();
                            _change({'status': s});
                          },
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Text('Owner', style: TextStyle(color: p.textDim, fontSize: 13.5)),
            const SizedBox(height: 4),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Ic.smartToyOutlined, color: p.textDim),
              title: Text(t.ownerName ?? 'Nobody yet', style: TextStyle(color: p.text)),
              subtitle: Text(
                'Giving it to an agent tells it, and it starts.',
                style: TextStyle(color: p.textFaint, fontSize: 12.5),
              ),
              trailing: Icon(Ic.chevronRightRounded, color: p.textFaint),
              onTap: _busy
                  ? null
                  : () async {
                      final who = await _pickOwner(context, widget.project, current: t.ownerId);
                      if (who == null) return;
                      await _change(who.id.isEmpty ? {'unassign': true} : {'owner_bot_id': who.id});
                    },
            ),
            if (log.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text('Log', style: TextStyle(color: p.textDim, fontSize: 13.5)),
              const SizedBox(height: 6),
              for (final line in log.reversed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        if (line.contains(': '))
                          TextSpan(
                            text: '${line.substring(0, line.indexOf(': '))}  ',
                            style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
                          ),
                        TextSpan(
                          text: line.contains(': ') ? line.substring(line.indexOf(': ') + 2) : line,
                        ),
                      ],
                    ),
                    style: TextStyle(color: p.textDim, fontSize: 14, height: 1.4),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _note,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(color: p.text, fontSize: 15.5),
              decoration: fieldDecoration(context, hint: 'Add a note for the agents…'),
              onSubmitted: (_) => _addNote(),
            ),
            const SizedBox(height: 10),
            PillButton(
              label: 'Add note',
              kind: ButtonKind.secondary,
              busy: _busy,
              onPressed: _busy ? null : _addNote,
            ),
            if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
          ],
        ),
      ),
    );
  }

  Future<void> _addNote() async {
    final text = _note.text.trim();
    if (text.isEmpty) return;
    await _change({'note': text});
    if (_error == null) _note.clear();
  }
}

/// A new task: its title, what done looks like, who does it and by when.
Future<void> showNewTask(BuildContext context, Project project) => showGlassSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _NewTask(project: project),
);

class _NewTask extends StatefulWidget {
  const _NewTask({required this.project});
  final Project project;

  @override
  State<_NewTask> createState() => _NewTaskState();
}

class _NewTaskState extends State<_NewTask> {
  final _title = TextEditingController();
  final _detail = TextEditingController();
  ProjectBot? _owner;
  DateTime? _due;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _detail.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.read(context).api.createTask(
        widget.project.id,
        title: _title.text.trim(),
        detail: _detail.text.trim(),
        ownerId: _owner?.id.isEmpty ?? true ? null : _owner!.id,
        due: _due,
      );
      if (mounted) Navigator.pop(context);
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
    final lead = widget.project.bots.where((b) => b.role == 'lead').firstOrNull;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Text(
            'New task',
            style: TextStyle(color: p.text, fontSize: 19, fontWeight: FontWeight.w600),
          ),
          TextField(
            controller: _title,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: p.text, fontSize: 16),
            decoration: fieldDecoration(context, hint: 'What needs doing'),
            onChanged: (_) => setState(() {}),
          ),
          TextField(
            controller: _detail,
            minLines: 2,
            maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: p.text, fontSize: 15.5),
            decoration: fieldDecoration(context, hint: 'What done looks like (optional)'),
          ),
          RowGroup(
            children: [
              ListTile(
                leading: Icon(Ic.smartToyOutlined, color: p.textDim),
                title: Text(
                  _owner == null || _owner!.id.isEmpty ? 'Nobody yet' : _owner!.name,
                  style: TextStyle(color: p.text),
                ),
                subtitle: _owner == null && lead != null
                    ? Text(
                        '${lead.name}, the lead, can hand it out',
                        style: TextStyle(color: p.textFaint, fontSize: 12.5),
                      )
                    : null,
                trailing: Icon(Ic.chevronRightRounded, color: p.textFaint),
                onTap: () async {
                  final who = await _pickOwner(context, widget.project, current: _owner?.id);
                  if (who != null) setState(() => _owner = who);
                },
              ),
              ListTile(
                leading: Icon(Ic.schedule, color: p.textDim),
                title: Text(
                  _due == null ? 'No due date' : 'Due ${_day(_due!)}',
                  style: TextStyle(color: p.text),
                ),
                trailing: Icon(Ic.chevronRightRounded, color: p.textFaint),
                onTap: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: context,
                    firstDate: now,
                    lastDate: now.add(const Duration(days: 365)),
                    initialDate: _due ?? now.add(const Duration(days: 7)),
                  );
                  if (picked != null) setState(() => _due = picked);
                },
              ),
            ],
          ),
          if (_error != null) Notice(_error!),
          PillButton(
            label: 'Add task',
            busy: _busy,
            onPressed: _title.text.trim().isEmpty || _busy ? null : _save,
          ),
        ],
      ),
    );
  }
}

/// What each role may do in this project, with a switch per permission: a project
/// changes them for itself; the rest follow the defaults.
class RolesScreen extends StatefulWidget {
  const RolesScreen({super.key, required this.project});
  final Project project;

  static Future<void> show(BuildContext context, Project project) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => RolesScreen(project: project)));

  @override
  State<RolesScreen> createState() => _RolesScreenState();
}

class _RolesScreenState extends State<RolesScreen> {
  late Map<String, Set<String>> _granted = {
    for (final MapEntry(:key, :value) in widget.project.permissions.entries) key: {...value},
  };
  bool _busy = false;
  String? _error;

  Future<void> _set(String role, String permission, bool on) async {
    tap();
    final before = _granted;
    setState(() {
      _granted = {
        for (final e in _granted.entries) e.key: {...e.value},
      };
      on ? _granted[role]!.add(permission) : _granted[role]!.remove(permission);
      _busy = true;
      _error = null;
    });
    try {
      // The whole table: the server keeps only where it differs from the defaults.
      final saved = await SessionScope.read(context).api.updateProject(widget.project.id, {
        'permissions': {
          for (final role in _granted.keys)
            role: {
              for (final name in widget.project.permissionNames.keys)
                name: _granted[role]!.contains(name),
            },
        },
      });
      if (mounted) {
        setState(
          () => _granted = {
            for (final MapEntry(:key, :value) in saved.permissions.entries) key: {...value},
          },
        );
      }
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _granted = before;
          _error = e.message;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final names = widget.project.permissionNames;
    return Scaffold(
      body: ShellPage(
        title: 'Roles & permissions',
        subtitle: widget.project.name,
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null)
                  Padding(padding: const EdgeInsets.all(16), child: Notice(_error!)),
                for (final role in ['lead', 'member', 'reviewer'])
                  if (_granted[role] case final granted?) ...[
                    GroupLabel(roleWords[role]!),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(32, 0, 32, 8),
                      child: Text(
                        widget.project.roles[role] ?? '',
                        style: TextStyle(color: p.textFaint, fontSize: 13.5),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: RowGroup(
                        children: [
                          for (final MapEntry(key: name, value: words) in names.entries)
                            SwitchListTile.adaptive(
                              value: granted.contains(name),
                              onChanged: _busy ? null : (on) => _set(role, name, on),
                              title: Text(
                                words[0].toUpperCase() + words.substring(1),
                                style: TextStyle(color: p.text, fontSize: 15),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 4, 32, 24),
                  child: Text(
                    'Main agents may do all of this in every project. Whatever a role may '
                    'do, deleting still waits for your approval.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.textFaint, fontSize: 13.5),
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
