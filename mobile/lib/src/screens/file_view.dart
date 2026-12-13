import 'package:flutter/material.dart';

import '../api.dart';
import '../open_file.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/rich_text.dart';
import 'files.dart';

/// One file from the team's drive. Text reads as a reply does and can be edited; an
/// image shows itself; a PDF or a document shows the text read out of it. A save names
/// the version that was opened, so it never silently undoes a bot's newer change: the
/// server refuses it, and this says so.
class FileScreen extends StatefulWidget {
  const FileScreen({super.key, required this.bot, required this.file});
  final Bot bot;

  /// From the listing (no contents); the full file loads on open.
  final TeamFile file;

  @override
  State<FileScreen> createState() => _FileScreenState();
}

class _FileScreenState extends State<FileScreen> {
  late TeamFile _file = widget.file;
  bool _loaded = false;
  String? _error;

  /// Editing: the draft, and whether the save was refused for a newer change.
  TextEditingController? _draft;
  bool _saving = false;
  bool _conflict = false;
  bool _opening = false;

  Api get _api => SessionScope.read(context).api;
  bool get _trashed => _file.deletedAt != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _draft?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final file = await _api.getFile(widget.bot.id, _file.id);
      if (mounted) {
        setState(() {
          _file = file;
          _loaded = true;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _edit() {
    tap();
    setState(() {
      _draft = TextEditingController(text: _file.content ?? '');
      _conflict = false;
    });
  }

  void _cancelEdit() {
    _draft?.dispose();
    setState(() {
      _draft = null;
      _conflict = false;
    });
  }

  Future<void> _save() async {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await _api.saveFile(widget.bot.id, _file.id, draft.text, _file.version);
      if (!mounted) return;
      draft.dispose();
      setState(() {
        _file = saved.id.isEmpty ? _file : saved;
        _draft = null;
      });
      await _load();
      _toast('Saved');
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.status == 409) {
          _conflict = true;
        } else {
          _error = e.message;
        }
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Someone saved first: take their version, keeping nothing of the draft.
  Future<void> _reload() async {
    _cancelEdit();
    await _load();
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: _file.path);
    final path = await showGlassDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename or move'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              autocorrect: false,
              decoration: fieldDecoration(context),
            ),
            Text(
              'End it with / to move the file into that folder.',
              style: TextStyle(color: Palette.of(context).textFaint, fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (path == null || path.isEmpty || path == _file.path) return;
    await _act(() => _api.moveFile(widget.bot.id, _file.id, path), 'Couldn’t move');
  }

  Future<void> _delete() async {
    final p = Palette.of(context);
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${_file.name}?'),
        content: const Text('It goes to Recently deleted, where you can restore it.'),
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
      await _api.deleteFile(widget.bot.id, _file.id);
      if (mounted) Navigator.pop(context);
    } on ApiError catch (e) {
      _toast('Couldn’t delete: ${e.message}');
    }
  }

  Future<void> _act(Future<void> Function() action, String failure) async {
    try {
      await action();
      await _load();
    } on ApiError catch (e) {
      _toast('$failure: ${e.message}');
    }
  }

  /// A PDF or a document, in the phone's own viewer.
  Future<void> _openExternally() async {
    setState(() => _opening = true);
    final opened = await openRemoteFile(
      _api.rawFileUrl(widget.bot.id, _file.id),
      _api.authHeaders,
      _file.name,
    );
    if (!mounted) return;
    setState(() => _opening = false);
    if (!opened) _toast('Nothing on this phone could open ${_file.name}.');
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final editing = _draft != null;
    final canEdit = _loaded && !_file.binary && !_trashed && !editing;
    return Scaffold(
      appBar: AppBar(
        leadingWidth: 64,
        leading: const GlassBack(),
        centerTitle: false,
        title: Text(
          _file.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (canEdit) GlassButton(icon: Ic.editOutlined, tooltip: 'Edit', onPressed: _edit),
          if (_loaded && !_trashed && !editing)
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: Icon(Ic.moreVert, color: p.text),
              color: p.surface,
              onSelected: (choice) => switch (choice) {
                'rename' => _rename(),
                'lock' => _act(
                  () => _api.lockFile(widget.bot.id, _file.id, !_file.locked),
                  'Couldn’t change the lock',
                ),
                _ => _delete(),
              },
              itemBuilder: (context) => [
                const PopupMenuItem(value: 'rename', child: Text('Rename or move')),
                PopupMenuItem(value: 'lock', child: Text(_file.locked ? 'Unlock' : 'Lock')),
                PopupMenuItem(
                  value: 'delete',
                  child: Text('Delete', style: TextStyle(color: p.danger)),
                ),
              ],
            ),
          const SizedBox(width: 6),
        ],
      ),
      body: SoftEdges(
        topFade: 20,
        bottom: MediaQuery.paddingOf(context).bottom > 0,
        bottomFade: MediaQuery.paddingOf(context).bottom + 8,
        child: Readable(
          child: !_loaded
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
              : editing
              ? _editor(p)
              : _reader(p),
        ),
      ),
    );
  }

  Widget _info(Palette p) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 4,
    children: [
      Text(_file.path, style: TextStyle(color: p.textDim, fontSize: 13.5)),
      Text(
        [
          changedBy(_file),
          'version ${_file.version}',
          if (_file.locked) 'locked: agents can read it but not change it',
        ].join(' · '),
        style: TextStyle(color: p.textFaint, fontSize: 13),
      ),
    ],
  );

  Widget _reader(Palette p) {
    final content = _file.content ?? '';
    return ListView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.paddingOf(context).bottom + 32),
      children: [
        _info(p),
        const SizedBox(height: 16),
        if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
        if (_trashed) ...[
          const Notice('This file is in Recently deleted.', error: false),
          const SizedBox(height: 10),
          PillButton(
            label: 'Restore',
            icon: Ic.restore,
            onPressed: () =>
                _act(() => _api.restoreFile(widget.bot.id, _file.id), 'Couldn’t restore'),
          ),
          const SizedBox(height: 16),
        ],
        if (_file.kind == 'image')
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.md),
            child: Image.network(
              _api.rawFileUrl(widget.bot.id, _file.id).toString(),
              headers: _api.authHeaders,
              fit: BoxFit.contain,
              semanticLabel: _file.name,
              errorBuilder: (context, _, _) =>
                  const Notice('The image couldn’t be loaded.', error: false),
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()),
                    ),
            ),
          )
        else ...[
          if (_file.binary) ...[
            if (!_trashed) ...[
              PillButton(
                label: 'Open',
                icon: Ic.openInNew,
                kind: ButtonKind.secondary,
                busy: _opening,
                onPressed: _openExternally,
              ),
              const SizedBox(height: 12),
            ],
            Notice(
              'A ${_file.kind == 'file' ? 'file' : _file.kind} can’t be edited here. '
              '${content.trim().isEmpty ? 'There’s no text in it to show.' : 'This is the text read out of it.'}',
              error: false,
            ),
            const SizedBox(height: 16),
          ],
          if (content.trim().isEmpty && !_file.binary)
            Text('This file is empty.', style: TextStyle(color: p.textFaint, fontSize: 15))
          else
            SelectionArea(child: BotText(content)),
        ],
      ],
    );
  }

  Widget _editor(Palette p) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              if (_conflict) ...[
                const Notice(
                  'Someone changed this file while you were editing, so it wasn’t saved. Reload to see their version; copy anything of yours you want to keep first.',
                ),
                const SizedBox(height: 10),
                PillButton(label: 'Reload', kind: ButtonKind.secondary, onPressed: _reload),
                const SizedBox(height: 12),
              ],
              if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
              TextField(
                controller: _draft,
                autofocus: true,
                minLines: 12,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                style: TextStyle(color: p.text, fontSize: 15.5, height: 1.45),
                decoration: fieldDecoration(context),
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Row(
              spacing: 10,
              children: [
                Expanded(
                  child: PillButton(
                    label: 'Cancel',
                    kind: ButtonKind.secondary,
                    onPressed: _saving ? null : _cancelEdit,
                  ),
                ),
                Expanded(
                  child: PillButton(
                    label: 'Save',
                    busy: _saving,
                    onPressed: _conflict ? null : _save,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
