import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';

/// The login vault, as far as anyone can see it: sites and hints, never a value. Every
/// bot shares it, the way they share the browser's cookies; a login is changed by
/// entering it again on a sign-in card.
class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  List<VaultEntry>? _entries;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final entries = await _api.listVault();
      if (mounted) {
        setState(() {
          _entries = entries;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _autoUse(VaultEntry e, bool on) async {
    try {
      await _api.setVaultAutoUse(e.id, on);
    } on ApiError catch (err) {
      if (mounted) setState(() => _error = err.message);
    }
    await _load();
  }

  Future<void> _delete(VaultEntry e) async {
    final p = Palette.of(context);
    final sure = await showGlassDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Forget the login for ${e.host}?'),
        content: const Text('Your agents will ask you for it again next time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Forget', style: TextStyle(color: p.danger)),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await _api.deleteVaultEntry(e.id);
    } on ApiError catch (err) {
      if (mounted) setState(() => _error = err.message);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final entries = _entries;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Saved logins'),
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: entries == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : Padding(padding: const EdgeInsets.all(20), child: Notice(_error!)),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    color: p.text,
                    backgroundColor: p.raised,
                    child: ListView(
                      padding: const EdgeInsets.all(20),
                      children: [
                        Text(
                          'When an agent reaches a sign-in page, it asks you in the chat. What you enter is encrypted and typed straight into the browser; no agent ever sees it. Saved logins are shared by all your agents and filled in automatically unless you switch that off. Codes are never saved.',
                          style: TextStyle(color: p.textDim, fontSize: 14, height: 1.45),
                        ),
                        if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
                        const SectionLabel('Logins'),
                        if (entries.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              'No saved logins yet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.textFaint, fontSize: 15),
                            ),
                          ),
                        for (final e in entries)
                          _EntryRow(entry: e, onAutoUse: _autoUse, onDelete: _delete),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry, required this.onAutoUse, required this.onDelete});
  final VaultEntry entry;
  final void Function(VaultEntry, bool) onAutoUse;
  final void Function(VaultEntry) onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final e = entry;
    final used = e.useCount > 0
        ? 'used ${e.useCount}×${e.lastUsedAt == null ? '' : ' · ${timeAgo(e.lastUsedAt!)}'}'
        : 'not used yet';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      decoration: glassCard(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Ic.keyOutlined, size: 20, color: p.textDim),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  e.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: 'Forget the login for ${e.host}',
                icon: Icon(Ic.deleteOutline, color: p.danger),
                onPressed: () => onDelete(e),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 30, right: 12),
            child: Text(
              [e.label, if (e.kinds.isNotEmpty) e.kinds.join(', '), used].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textDim, fontSize: 13.5),
            ),
          ),
          MergeSemantics(
            child: Row(
              children: [
                const SizedBox(width: 30),
                Expanded(
                  child: Text(
                    'Fill in without asking',
                    style: TextStyle(color: p.text, fontSize: 14.5),
                  ),
                ),
                Switch.adaptive(value: e.autoUse, onChanged: (on) => onAutoUse(e, on)),
                const SizedBox(width: 8),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
