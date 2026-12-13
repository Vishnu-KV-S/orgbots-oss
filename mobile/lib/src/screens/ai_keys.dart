import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons_300.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import 'billing.dart';

/// The icon for AI providers in Settings.
const aiKeysIcon = LucideIcons300.sparkles;

/// The organization's own AI keys (`/ai-keys`): which providers the plan includes, which
/// have the organization's own key, and a place to paste, test and remove one. The
/// agents use the organization's key in place of the platform's. No response carries a
/// key, only its last four characters.
class AIKeysScreen extends StatefulWidget {
  const AIKeysScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AIKeysScreen()));

  @override
  State<AIKeysScreen> createState() => _AIKeysScreenState();
}

class _AIKeysScreenState extends State<AIKeysScreen> {
  AIKeys? _keys;
  String? _error;

  /// The provider whose editor is open.
  String? _open;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final keys = await _api.aiKeys();
      if (mounted) {
        setState(() {
          _keys = keys;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final keys = _keys;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('AI providers'),
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: keys == null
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
                      padding: EdgeInsets.fromLTRB(
                        16,
                        12,
                        16,
                        32 + MediaQuery.paddingOf(context).bottom,
                      ),
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            'Your agents use the AI your plan includes. Add your own key '
                            'for a provider and they use it instead — billed by that '
                            'provider, not counted against your plan.',
                            style: TextStyle(color: p.textDim, fontSize: 14, height: 1.45),
                          ),
                        ),
                        if (!keys.byok) ...[const SizedBox(height: 12), const _Upgrade()],
                        if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
                        const SectionLabel('Providers'),
                        for (final provider in keys.providers)
                          _ProviderCard(
                            key: ValueKey(provider.name),
                            provider: provider,
                            enabled: keys.byok,
                            open: _open == provider.name,
                            onToggle: () => setState(
                              () => _open = _open == provider.name ? null : provider.name,
                            ),
                            onChanged: (next) => setState(() => _keys = next),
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

class _Upgrade extends StatelessWidget {
  const _Upgrade();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.md)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Text(
            'Your plan doesn’t include your own AI keys. Upgrade to add one.',
            style: TextStyle(color: p.text, fontSize: 14.5, height: 1.4),
          ),
          PillButton(
            label: 'See plans',
            kind: ButtonKind.secondary,
            expand: false,
            onPressed: () => BillingScreen.open(context),
          ),
        ],
      ),
    );
  }
}

/// One provider: where its key stands and, opened, a field to paste one and the
/// buttons to save, test and remove it.
class _ProviderCard extends StatefulWidget {
  const _ProviderCard({
    super.key,
    required this.provider,
    required this.enabled,
    required this.open,
    required this.onToggle,
    required this.onChanged,
  });
  final AIProvider provider;
  final bool enabled;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<AIKeys> onChanged;

  @override
  State<_ProviderCard> createState() => _ProviderCardState();
}

class _ProviderCardState extends State<_ProviderCard> {
  final _key = TextEditingController();
  late final _url = TextEditingController(text: widget.provider.baseUrl);

  /// `save`, `test` or `remove` while it runs.
  String? _busy;
  String? _error;
  KeyTest? _test;

  @override
  void initState() {
    super.initState();
    _key.addListener(() => setState(() => _test = null));
    _url.addListener(() => setState(() => _test = null));
  }

  @override
  void dispose() {
    _key.dispose();
    _url.dispose();
    super.dispose();
  }

  Api get _api => SessionScope.read(context).api;
  AIProvider get _p => widget.provider;

  String? get _typedKey => _key.text.trim().isEmpty ? null : _key.text.trim();

  /// The address as typed, when the provider takes one and it changed.
  String? get _typedUrl {
    if (!_p.customUrl) return null;
    final url = _url.text.trim();
    return url == _p.baseUrl ? null : url;
  }

  Future<void> _run(String what, Future<void> Function() action) async {
    setState(() {
      _busy = what;
      _error = null;
    });
    try {
      await action();
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
      if (e.status == 402) await showPlanLimit(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _save() => _run('save', () async {
    final next = await _api.saveAIKey(_p.name, apiKey: _typedKey, baseUrl: _typedUrl);
    _key.clear();
    if (!mounted) return;
    widget.onChanged(next);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${_p.label} key saved')));
  });

  Future<void> _testKey() => _run('test', () async {
    final result = await _api.testAIKey(
      _p.name,
      apiKey: _typedKey,
      baseUrl: _p.customUrl && _url.text.trim().isNotEmpty ? _url.text.trim() : null,
    );
    if (mounted) setState(() => _test = result);
  });

  Future<void> _remove() async {
    final sure = await confirm(
      context,
      title: 'Remove your ${_p.label} key?',
      message: _p.included
          ? 'Your agents go back to the ${_p.label} your plan includes.'
          : 'Agents that use ${_p.label} stop working until a key is added again.',
      action: 'Remove',
    );
    if (!sure || !mounted) return;
    await _run('remove', () async {
      final next = await _api.deleteAIKey(_p.name);
      _key.clear();
      if (mounted) widget.onChanged(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final prov = _p;
    final (String state, Color color) = prov.set
        ? ('Your key ••••${prov.hint.isEmpty ? '' : ' ${prov.hint}'}', p.text)
        : prov.included
        ? ('Included in your plan', p.textDim)
        : (prov.needsKey ? 'Not set up' : 'No key needed', p.textFaint);
    final canSave = widget.enabled && _busy == null && (_typedKey != null || _typedUrl != null);
    final canTest =
        _busy == null &&
        (_typedKey != null || prov.set || !prov.needsKey) &&
        (!prov.customUrl || _url.text.trim().isNotEmpty || prov.defaultUrl.isNotEmpty);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: glassCard(p, face: sheetCardColor(p)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              onTap: widget.onToggle,
              minTileHeight: 60,
              contentPadding: const EdgeInsets.symmetric(horizontal: 18),
              horizontalTitleGap: 14,
              leading: Icon(
                prov.set ? Ic.keyOutlined : (prov.included ? Ic.checkCircleOutline : aiKeysIcon),
                size: 22,
                color: prov.set || prov.included ? p.text : p.textDim,
              ),
              title: Text(
                prov.label,
                style: TextStyle(color: p.text, fontSize: 16.5, fontWeight: FontWeight.w500),
              ),
              subtitle: Text(state, style: TextStyle(color: color, fontSize: 13.5)),
              trailing: Icon(
                widget.open ? Ic.expandLess : Ic.expandMore,
                size: 20,
                color: p.textFaint,
              ),
            ),
            if (widget.open)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    if (prov.needsKey)
                      TextField(
                        controller: _key,
                        enabled: widget.enabled,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: TextStyle(color: p.text, fontSize: 16),
                        decoration: fieldDecoration(
                          context,
                          hint: prov.set
                              ? 'Paste a new key to replace it'
                              : (prov.keyHint.isEmpty ? 'Paste your API key' : prov.keyHint),
                        ),
                      ),
                    if (prov.customUrl)
                      TextField(
                        controller: _url,
                        enabled: widget.enabled,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        style: TextStyle(color: p.text, fontSize: 16),
                        decoration: fieldDecoration(
                          context,
                          hint: prov.defaultUrl.isEmpty ? 'https://…/v1' : prov.defaultUrl,
                        ),
                      ),
                    if (_test != null)
                      Notice(
                        _test!.ok
                            ? 'It works${_test!.models.isEmpty ? '' : ' — ${_test!.models.length} models'}'
                            : (_test!.error.isEmpty ? 'That key didn’t work' : _test!.error),
                        error: !_test!.ok,
                      ),
                    if (_error != null) Notice(_error!),
                    Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: PillButton(
                            label: 'Save',
                            busy: _busy == 'save',
                            onPressed: canSave ? _save : null,
                          ),
                        ),
                        Expanded(
                          child: PillButton(
                            label: 'Test',
                            kind: ButtonKind.secondary,
                            busy: _busy == 'test',
                            onPressed: canTest ? _testKey : null,
                          ),
                        ),
                        if (prov.set)
                          Expanded(
                            child: PillButton(
                              label: 'Remove',
                              kind: ButtonKind.danger,
                              busy: _busy == 'remove',
                              onPressed: _busy == null ? _remove : null,
                            ),
                          ),
                      ],
                    ),
                    if (prov.signupUrl.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => launchUrl(
                            Uri.parse(prov.signupUrl),
                            mode: LaunchMode.externalApplication,
                          ),
                          icon: Icon(Ic.openInNew, size: 16, color: p.textDim),
                          label: Text(
                            'Get a ${prov.label} key',
                            style: TextStyle(color: p.textDim, fontSize: 14.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
