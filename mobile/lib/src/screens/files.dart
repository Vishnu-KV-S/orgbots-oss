import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/pick_files.dart';
import '../widgets/rows.dart';
import 'file_view.dart';

/// The team's shared drive: the files a bot and its helpers have saved for each other,
/// by folder, and what was deleted recently — the phone's version of the web app's
/// Files pane. Any bot on the team opens the same drive. Searching asks the server,
/// which looks inside the files too and shows the text around the first hit.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.bot, this.pick = pickFiles});
  final Bot bot;

  /// Opens the phone's pickers; tests pass their own.
  final FilePick pick;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  TeamFiles? _drive;
  List<TeamFile>? _matches;
  String? _error;
  String _query = '';
  Timer? _debounce;
  bool _showTrash = false;
  int _uploading = 0;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final drive = await _api.listFiles(widget.bot.id);
      if (mounted) {
        setState(() {
          _drive = drive;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (_query.trim().isNotEmpty) await _search();
  }

  void _queryChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() => _matches = null);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), _search);
  }

  Future<void> _search() async {
    final q = _query;
    try {
      final found = await _api.listFiles(widget.bot.id, q);
      // A newer search may have started while this one was out.
      if (mounted && q == _query) setState(() => _matches = found.matches ?? const []);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open(TeamFile file) async {
    tap();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FileScreen(bot: widget.bot, file: file),
      ),
    );
    await _load();
  }

  Future<void> _newFile() async {
    tap();
    final made = await Navigator.of(context).push<bool>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => _NewFileScreen(bot: widget.bot)),
    );
    if (made == true) await _load();
  }

  /// Photos, the camera or any file, into a folder of the person's choosing (by
  /// default, today's attachments folder, as the web app uploads).
  Future<void> _upload() async {
    tap();
    final folders = {
      for (final f in _drive?.files ?? const <TeamFile>[])
        if (f.folder.isNotEmpty) f.folder,
    }.toList()..sort();
    final choice = await showGlassSheet<({PickSource source, String? folder})>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _UploadSheet(folders: folders),
    );
    if (choice == null || !mounted) return;
    final List<Picked> files;
    try {
      files = await widget.pick(choice.source);
    } on TooBig catch (e) {
      return _toast('$e');
    } catch (e) {
      return _toast('Couldn’t open ${choice.source == PickSource.files ? 'files' : 'photos'}: $e');
    }
    if (files.isEmpty || !mounted) return;
    setState(() => _uploading += files.length);
    try {
      await _api.uploadFiles(widget.bot.id, files, folder: choice.folder);
      _toast(files.length == 1 ? 'Uploaded ${files.first.name}' : 'Uploaded ${files.length} files');
      await _load();
    } on ApiError catch (e) {
      _toast('Couldn’t upload: ${e.message}');
    } finally {
      if (mounted) setState(() => _uploading -= files.length);
    }
  }

  Future<void> _restore(TeamFile file) async {
    try {
      await _api.restoreFile(widget.bot.id, file.id);
      _toast('Restored ${file.name}');
      await _load();
    } on ApiError catch (e) {
      _toast('Couldn’t restore: ${e.message}');
    }
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final drive = _drive;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          centerTitle: false,
          title: Text(
            'Files',
            style: TextStyle(color: p.text, fontWeight: FontWeight.w700),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: GlassGroup(
                children: [
                  if (_uploading == 0)
                    GlassButton(icon: Ic.uploadOutlined, tooltip: 'Upload', onPressed: _upload),
                  GlassButton(icon: Ic.noteAddOutlined, tooltip: 'New file', onPressed: _newFile),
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
            child: Column(
              children: [
                // While files go up: what is happening, where the upload button was.
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  child: _uploading == 0
                      ? const SizedBox(width: double.infinity)
                      : Container(
                          width: double.infinity,
                          color: p.raised,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          child: Row(
                            spacing: 10,
                            children: [
                              SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: p.textDim,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _uploading == 1
                                      ? 'Uploading 1 file…'
                                      : 'Uploading $_uploading files…',
                                  style: TextStyle(color: p.textDim, fontSize: 14),
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: GlassField(
                    child: TextField(
                      onChanged: _queryChanged,
                      textInputAction: TextInputAction.search,
                      style: TextStyle(color: p.text, fontSize: 16),
                      decoration:
                          fieldDecoration(
                            context,
                            hint: 'Search names and contents',
                            pill: true,
                          ).copyWith(
                            prefixIcon: Icon(Ic.search, color: p.textFaint, size: 20),
                            contentPadding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                    ),
                  ),
                ),
                if (_error != null && drive != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Notice(_error!),
                  ),
                Expanded(
                  child: drive == null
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
                              MediaQuery.paddingOf(context).bottom + 32,
                            ),
                            children: _query.trim().isNotEmpty ? _results() : _folders(drive),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _results() {
    final p = Palette.of(context);
    final matches = _matches;
    if (matches == null) {
      return const [
        Padding(
          padding: EdgeInsets.only(top: 48),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    if (matches.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 48),
          child: Text(
            'Nothing matches “$_query”.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 16),
          ),
        ),
      ];
    }
    return [
      SectionLabel('${matches.length} found'),
      RowGroup(
        children: [
          for (final f in matches) _FileRow(file: f, showFolder: true, onTap: () => _open(f)),
        ],
      ),
    ];
  }

  List<Widget> _folders(TeamFiles drive) {
    final p = Palette.of(context);
    // Folders in path order, the top level first; files by name within each.
    final byFolder = <String, List<TeamFile>>{};
    for (final f in drive.files) {
      byFolder.putIfAbsent(f.folder.isEmpty ? '/' : f.folder, () => []).add(f);
    }
    final folders = byFolder.keys.toList()
      ..sort((a, b) => a == '/' ? -1 : (b == '/' ? 1 : a.toLowerCase().compareTo(b.toLowerCase())));
    for (final list in byFolder.values) {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return [
      if (drive.files.isEmpty)
        RiseIn(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
            child: Column(
              spacing: 12,
              children: [
                Icon(Ic.folderOpenOutlined, size: 48, color: p.textFaint),
                Text(
                  'No files yet',
                  style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700),
                ),
                Text(
                  'What ${widget.bot.name} and its helpers save lands here, and so do your uploads.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.textDim, fontSize: 15, height: 1.45),
                ),
                const SizedBox(height: 4),
                PillButton(label: 'New file', icon: Ic.add, onPressed: _newFile),
              ],
            ),
          ),
        ),
      for (final folder in folders) ...[
        SectionLabel(folder == '/' ? 'Top level' : folder.replaceAll(RegExp(r'^/|/$'), '')),
        RowGroup(
          children: [for (final f in byFolder[folder]!) _FileRow(file: f, onTap: () => _open(f))],
        ),
      ],
      if (drive.trash.isNotEmpty) ...[
        const SizedBox(height: 12),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          onTap: () {
            tap();
            setState(() => _showTrash = !_showTrash);
          },
          leading: Icon(Ic.deleteOutline, color: p.textDim),
          title: Text(
            'Recently deleted (${drive.trash.length})',
            style: TextStyle(color: p.textDim, fontSize: 15),
          ),
          trailing: Icon(_showTrash ? Ic.expandLess : Ic.expandMore, color: p.textFaint),
        ),
        AnimatedSize(
          duration: Motion.base,
          curve: Motion.ease,
          alignment: Alignment.topCenter,
          child: _showTrash
              ? RowGroup(
                  children: [
                    for (final f in drive.trash)
                      _FileRow(
                        file: f,
                        showFolder: true,
                        onTap: () => _open(f),
                        trailing: TextButton(
                          onPressed: () {
                            tap();
                            _restore(f);
                          },
                          style: TextButton.styleFrom(
                            foregroundColor: p.text,
                            minimumSize: const Size(48, 48),
                          ),
                          child: const Text('Restore'),
                        ),
                      ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    ];
  }
}

IconData fileIcon(TeamFile f) => switch (f.kind) {
  'image' => Ic.imageOutlined,
  'PDF' => Ic.pictureAsPdfOutlined,
  'spreadsheet' => Ic.tableChartOutlined,
  'presentation' => Ic.slideshowOutlined,
  'text' => Ic.descriptionOutlined,
  _ => Ic.insertDriveFileOutlined,
};

/// Who changed it last, and when: "Price Tracker · 2h ago".
String changedBy(TeamFile f) {
  final who = f.updatedByKind == 'person' && f.updatedByName.isEmpty ? 'You' : f.updatedByName;
  final when = timeAgo(f.deletedAt ?? f.updatedAt);
  return '${who.isEmpty ? '' : '$who · '}${when == 'now' ? 'just now' : '$when ago'}';
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.file, required this.onTap, this.showFolder = false, this.trailing});
  final TeamFile file;
  final VoidCallback onTap;
  final bool showFolder;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final snippet = file.snippet?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return ListTile(
      onTap: onTap,
      leading: Icon(fileIcon(file), color: p.textDim),
      title: Row(
        spacing: 6,
        children: [
          Flexible(
            child: Text(
              file.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
            ),
          ),
          if (file.locked)
            Semantics(
              label: 'Locked',
              child: Icon(Ic.lockOutline, size: 15, color: p.textFaint),
            ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(
            showFolder ? '${file.folder} · ${changedBy(file)}' : changedBy(file),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textFaint, fontSize: 13),
          ),
          if (snippet != null && snippet.isNotEmpty)
            Text(
              snippet,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textDim, fontSize: 13.5, height: 1.35),
            ),
        ],
      ),
      trailing: trailing,
    );
  }
}

/// A new text file: its path (folders are part of it) and what it says.
class _NewFileScreen extends StatefulWidget {
  const _NewFileScreen({required this.bot});
  final Bot bot;

  @override
  State<_NewFileScreen> createState() => _NewFileScreenState();
}

class _NewFileScreenState extends State<_NewFileScreen> {
  final _path = TextEditingController(text: '/notes/');
  final _content = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _path.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    var path = _path.text.trim();
    if (path.isEmpty || path.endsWith('/')) {
      setState(() => _error = 'Give the file a name, like /notes/ideas.md');
      return;
    }
    if (!path.startsWith('/')) path = '/$path';
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.read(context).api.createFile(widget.bot.id, path, _content.text);
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            'New file',
            style: TextStyle(color: p.text, fontWeight: FontWeight.w700),
          ),
          leading: IconButton(
            tooltip: 'Cancel',
            icon: const Icon(Ic.close),
            onPressed: () => Navigator.pop(context),
          ),
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const SectionLabel('Path'),
                TextField(
                  controller: _path,
                  autofocus: true,
                  autocorrect: false,
                  style: TextStyle(color: p.text, fontSize: 16),
                  decoration: fieldDecoration(context, hint: '/notes/ideas.md'),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                  child: Text(
                    'Folders are part of the path; they appear when a file is in them.',
                    style: TextStyle(color: p.textFaint, fontSize: 13),
                  ),
                ),
                const SectionLabel('Contents'),
                TextField(
                  controller: _content,
                  minLines: 8,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  style: TextStyle(color: p.text, fontSize: 15.5, height: 1.45),
                  decoration: fieldDecoration(context, hint: 'Write anything. Markdown works.'),
                ),
                const SizedBox(height: 16),
                if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
                PillButton(label: 'Create file', busy: _busy, onPressed: _create),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where an upload goes, then where it comes from. Pops with both.
class _UploadSheet extends StatefulWidget {
  const _UploadSheet({required this.folders});
  final List<String> folders;

  @override
  State<_UploadSheet> createState() => _UploadSheetState();
}

class _UploadSheetState extends State<_UploadSheet> {
  String? _folder;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget option(String? folder, String label) {
      final on = _folder == folder;
      return Semantics(
        selected: on,
        button: true,
        child: Material(
          color: on ? p.accent : p.raised,
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () {
              tap();
              setState(() => _folder = folder);
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, maxWidth: 260),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: on ? p.onAccent : p.text, fontSize: 14.5),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: SectionLabel('Upload into'),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    option(null, 'Today’s attachments'),
                    for (final f in widget.folders)
                      option(f, f == '/' ? 'Top level' : f.replaceAll(RegExp(r'^/|/$'), '')),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              ...pickSourceRows(
                context,
                onPick: (source) => Navigator.pop(context, (source: source, folder: _folder)),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
