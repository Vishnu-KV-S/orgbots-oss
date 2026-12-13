import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../open_file.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/page.dart';
import '../widgets/pick_files.dart';
import '../widgets/rows.dart';
import 'sheet_view.dart';

/// Picks one spreadsheet file to import; null when the person cancels. Tests pass their own.
typedef SheetFilePick = Future<Picked?> Function();

/// The phone's document picker, kept to the files a sheet can be made from.
Future<Picked?> pickSheetFile() async {
  final picked = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['xlsx', 'xlsm', 'csv', 'tsv'],
  );
  if (picked.isEmpty) return null;
  final f = picked.first;
  if ((await f.length() ?? 0) > maxUploadBytes) throw TooBig(f.name);
  return (name: f.name, mediaType: mediaTypeFor(f.name), bytes: await f.readAsBytes());
}

/// What a space is called on screen: "Main", or the project's name.
String spaceName(String label) => label.isEmpty || label == 'main' ? 'Main' : label;

/// A space's spreadsheets — the person's main space (their main agents') or a
/// project's — with a picker between them. Sheets are made here, imported from an
/// `.xlsx` or `.csv` file, renamed, exported and deleted; one opens in [SheetScreen].
class SheetsScreen extends StatefulWidget {
  const SheetsScreen({super.key, this.projectId, this.pick = pickSheetFile});

  /// The space it opens on: a project, or null for the main space.
  final String? projectId;
  final SheetFilePick pick;

  @override
  State<SheetsScreen> createState() => _SheetsScreenState();
}

class _SheetsScreenState extends State<SheetsScreen> {
  late String? _projectId = widget.projectId;
  List<Project> _projects = const [];
  SheetSpace? _space;
  List<SheetBrief>? _sheets;
  String? _error;
  bool _importing = false;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadProjects();
    });
  }

  Future<void> _loadProjects() async {
    try {
      final projects = await _api.listProjects();
      if (mounted) setState(() => _projects = projects);
    } on ApiError {
      // The picker keeps to the space it opened on.
    }
  }

  Future<void> _load() async {
    final asked = _projectId;
    try {
      final found = await _api.listSheets(projectId: asked);
      // The person may have switched spaces while this was out.
      if (!mounted || asked != _projectId) return;
      setState(() {
        _space = found.space;
        _sheets = found.sheets;
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted && asked == _projectId) setState(() => _error = e.message);
    }
  }

  void _switch(String? projectId) {
    if (projectId == _projectId) return;
    tap();
    setState(() {
      _projectId = projectId;
      _sheets = null;
      _error = null;
    });
    _load();
  }

  Future<void> _open(SheetBrief sheet) async {
    tap();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SheetScreen(sheetId: sheet.id, title: sheet.name)),
    );
    await _load();
  }

  Future<String?> _askName({required String title, required String action, String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showGlassDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: fieldDecoration(context, hint: 'Budget'),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _new() async {
    tap();
    final name = await _askName(title: 'New sheet', action: 'Create');
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final made = await _api.createSheet(name, projectId: _projectId);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SheetScreen(sheetId: made.id, title: made.name)),
      );
      await _load();
    } on ApiError catch (e) {
      _toast('Couldn’t create it: ${e.message}');
    }
  }

  Future<void> _import() async {
    tap();
    final Picked? file;
    try {
      file = await widget.pick();
    } on TooBig catch (e) {
      return _toast('$e');
    } catch (e) {
      return _toast('Couldn’t open files: $e');
    }
    if (file == null || !mounted) return;
    setState(() => _importing = true);
    try {
      final made = await _api.importSheet(file.name, file.bytes, projectId: _projectId);
      _toast('Imported ${made.name}');
      await _load();
    } on ApiError catch (e) {
      _toast('Couldn’t import ${file.name}: ${e.message}');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _options(SheetBrief sheet) async {
    final choice = await showActions<String>(
      context,
      title: sheet.name,
      actions: const [
        SheetAction('open', 'Open', Ic.sheets),
        SheetAction('rename', 'Rename', Ic.editOutlined),
        SheetAction('xlsx', 'Export as Excel (.xlsx)', Ic.downloadOutlined),
        SheetAction('csv', 'Export first tab as .csv', Ic.downloadOutlined),
        SheetAction('delete', 'Delete', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'open':
        await _open(sheet);
      case 'rename':
        final name = await _askName(title: 'Rename sheet', action: 'Rename', initial: sheet.name);
        if (name == null || name.isEmpty || name == sheet.name) return;
        try {
          await _api.renameSheet(sheet.id, name);
          await _load();
        } on ApiError catch (e) {
          _toast('Couldn’t rename it: ${e.message}');
        }
      case 'xlsx' || 'csv':
        await exportSheet(context, _api, sheet.id, sheet.name, format: choice);
      case 'delete':
        final sure = await confirm(
          context,
          title: 'Delete ${sheet.name}?',
          message: 'Every tab goes with it, for everyone in this space. This can’t be undone.',
          action: 'Delete',
        );
        if (!sure) return;
        try {
          await _api.deleteSheet(sheet.id);
          await _load();
        } on ApiError catch (e) {
          _toast('Couldn’t delete it: ${e.message}');
        }
    }
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sheets = _sheets;
    final where = _space == null ? null : spaceName(_space!.label);
    return Scaffold(
      body: ShellPage(
        title: 'Sheets',
        subtitle: where == null
            ? null
            : _projectId == null
            ? 'Yours and your main agents’'
            : 'Shared by $where’s people and agents',
        onRefresh: _load,
        actions: [
          GlassButton(
            icon: Ic.uploadOutlined,
            tooltip: 'Import .xlsx or .csv',
            onPressed: _importing ? null : _import,
          ),
          GlassButton(icon: Ic.add, tooltip: 'New sheet', onPressed: _new),
        ],
        header: Column(
          spacing: 10,
          children: [
            _SpacePicker(projects: _projects, selected: _projectId, onSelect: _switch),
            if (_importing)
              Row(
                spacing: 10,
                children: [
                  SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: p.textDim),
                  ),
                  Text('Importing…', style: TextStyle(color: p.textDim, fontSize: 14)),
                ],
              ),
            if (_error != null && sheets != null) Notice(_error!),
          ],
        ),
        slivers: [
          if (sheets == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: _error == null
                    ? const CircularProgressIndicator.adaptive()
                    : Padding(
                        padding: const EdgeInsets.all(24),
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
              ),
            )
          else if (sheets.isEmpty)
            SliverToBoxAdapter(
              child: RiseIn(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(32, 48, 32, 16),
                  child: Column(
                    spacing: 12,
                    children: [
                      Icon(Ic.sheets, size: 40, color: p.textFaint),
                      Text(
                        'No sheets here yet',
                        style: TextStyle(color: p.text, fontSize: 19, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        'Budgets, trackers and lists, with formulas, shared with '
                        '${_projectId == null ? 'your main agents' : 'the agents in this project'}. '
                        'Start one, or import an Excel or CSV file.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.textFaint, fontSize: 15, height: 1.45),
                      ),
                      const SizedBox(height: 4),
                      PillButton(label: 'New sheet', icon: Ic.add, expand: false, onPressed: _new),
                      PillButton(
                        label: 'Import a file',
                        icon: Ic.uploadOutlined,
                        kind: ButtonKind.secondary,
                        expand: false,
                        onPressed: _importing ? null : _import,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.paddingOf(context).bottom + 32),
              sliver: SliverToBoxAdapter(
                child: RowGroup(
                  children: [
                    for (final s in sheets)
                      _SheetRow(
                        sheet: s,
                        onTap: () => _open(s),
                        onMore: () => _options(s),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Downloads the sheet as a file and hands it to the phone's own viewer (from which it
/// can be shared, saved to Files or opened in another app).
Future<void> exportSheet(
  BuildContext context,
  Api api,
  String id,
  String name, {
  String format = 'xlsx',
  String? tab,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(content: Text('Exporting $name…')));
  final safe = name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
  final opened = await openRemoteFile(
    api.sheetExportUrl(id, format: format, tab: tab),
    api.authHeaders,
    '$safe.$format',
  );
  messenger.hideCurrentSnackBar();
  if (!opened) {
    messenger.showSnackBar(
      SnackBar(content: Text('Couldn’t export $name, or nothing on this phone opens a .$format file.')),
    );
  }
}

/// "Main" and each project, as a row of chips.
class _SpacePicker extends StatelessWidget {
  const _SpacePicker({required this.projects, required this.selected, required this.onSelect});
  final List<Project> projects;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget chip(String? id, String label, IconData icon) {
      final on = selected == id;
      return Semantics(
        selected: on,
        button: true,
        child: Material(
          color: on ? p.accent : p.raised,
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => onSelect(id),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40, maxWidth: 220),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    Icon(icon, size: 16, color: on ? p.onAccent : p.textDim),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: on ? p.onAccent : p.text, fontSize: 14.5),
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

    // The space it opened on stays a choice even before the projects arrive.
    final known = selected == null || projects.any((x) => x.id == selected);
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final c in [
            chip(null, 'Main', Ic.bots),
            if (!known) chip(selected, 'This project', Ic.projects),
            for (final project in projects) chip(project.id, project.name, Ic.projects),
          ]) ...[c, const SizedBox(width: 8)],
        ],
      ),
    );
  }
}

/// Who changed a sheet last, and when: "Updated by Asha · 2h ago".
String sheetChanged(SheetBrief s) {
  final when = timeAgo(s.updatedAt);
  final ago = when == 'now' ? 'just now' : '$when ago';
  return s.updatedBy.isEmpty ? 'Updated $ago' : 'Updated by ${s.updatedBy} · $ago';
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.sheet, required this.onTap, required this.onMore});
  final SheetBrief sheet;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final tabs = sheet.tabs.length;
    return ListTile(
      onTap: onTap,
      onLongPress: onMore,
      contentPadding: const EdgeInsets.only(left: 18, right: 4),
      leading: Icon(Ic.sheets, color: p.textDim),
      title: Text(
        sheet.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(
            tabs <= 1
                ? (sheet.tabs.isEmpty ? 'No tabs' : sheet.tabs.first)
                : '$tabs tabs · ${sheet.tabs.join(', ')}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textDim, fontSize: 13.5),
          ),
          Text(
            sheetChanged(sheet),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textFaint, fontSize: 13),
          ),
        ],
      ),
      trailing: IconButton(
        tooltip: 'More',
        icon: Icon(Ic.more, color: p.textFaint),
        onPressed: onMore,
      ),
    );
  }
}
