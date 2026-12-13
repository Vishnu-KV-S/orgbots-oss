import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';
import '../widgets/page.dart';
import '../widgets/rows.dart';
import 'file_view.dart';
import 'projects.dart' show FileRow;

/// Every file the bots have saved, in one place: each project's teams' drives under the
/// project, then the drives of teams in no project. A file opens through its team.
class FilesPage extends StatefulWidget {
  const FilesPage({super.key, this.onMenu, this.bottomInset = 0, this.active = true});
  final VoidCallback? onMenu;
  final double bottomInset;

  /// On screen: the drives are read again each time the page comes back into view.
  final bool active;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

/// One section of the page: a project's drives, or a team's outside any project.
typedef _Section = ({String title, List<({Bot lead, TeamFile file})> files});

class _FilesPageState extends State<FilesPage> {
  List<_Section>? _sections;
  String? _error;
  String _query = '';

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(FilesPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _load();
  }

  Future<void> _load() async {
    try {
      final bots = await _api.listBots();
      final projects = await _api.listProjects();
      final byId = {for (final b in bots) b.id: b};
      final sections = <_Section>[];
      for (final project in projects) {
        final drives = await _api.projectFiles(project.id);
        sections.add((
          title: project.name,
          files: [
            for (final d in drives)
              if (byId[d.leadId] case final lead?)
                for (final f in d.files) (lead: lead, file: f),
          ],
        ));
      }
      // Teams outside any project, each by its lead.
      for (final lead in bots.where((b) => b.parentBotId == null && b.projectId == null)) {
        final drive = await _api.listFiles(lead.id);
        if (drive.files.isEmpty) continue;
        sections.add((
          title: '${lead.name}’s team',
          files: [for (final f in drive.files) (lead: lead, file: f)],
        ));
      }
      if (mounted) {
        setState(() {
          _sections = sections;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open(Bot lead, TeamFile file) async {
    tap();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FileScreen(bot: lead, file: file),
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final q = _query.trim().toLowerCase();
    final sections = [
      for (final s in _sections ?? const <_Section>[])
        (
          title: s.title,
          files: [
            for (final f in s.files)
              if (q.isEmpty || f.file.path.toLowerCase().contains(q)) f,
          ],
        ),
    ].where((s) => s.files.isNotEmpty).toList();
    return ShellPage(
      title: 'Files',
      onMenu: widget.onMenu,
      bottomInset: widget.bottomInset,
      onRefresh: _load,
      header: GlassField(
        child: TextField(
          onChanged: (v) => setState(() => _query = v),
          textInputAction: TextInputAction.search,
          style: TextStyle(color: p.text, fontSize: 16),
          decoration: fieldDecoration(context, hint: 'Search files', pill: true).copyWith(
            prefixIcon: Icon(Ic.search, color: p.textFaint, size: 19),
            contentPadding: const EdgeInsets.symmetric(vertical: 11),
          ),
        ),
      ),
      slivers: [
        if (_sections == null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _error == null
                  ? const CircularProgressIndicator.adaptive()
                  : Padding(padding: const EdgeInsets.all(24), child: Notice(_error!)),
            ),
          )
        else if (sections.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(36, 56, 36, 0),
              child: Column(
                spacing: 12,
                children: [
                  Icon(Ic.folderOutlined, size: 34, color: p.textFaint),
                  Text(
                    q.isEmpty ? 'No files yet' : 'Nothing matches “$_query”.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  if (q.isEmpty)
                    Text(
                      'Research notes, drafts and reports your agents save show up here, '
                      'by project.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textFaint, fontSize: 15, height: 1.45),
                    ),
                ],
              ),
            ),
          )
        else
          for (final s in sections) ...[
            SliverToBoxAdapter(child: GroupLabel(s.title)),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              sliver: SliverToBoxAdapter(
                child: RowGroup(
                  children: [
                    for (final f in s.files)
                      FileRow(file: f.file, onTap: () => _open(f.lead, f.file)),
                  ],
                ),
              ),
            ),
          ],
      ],
    );
  }
}
