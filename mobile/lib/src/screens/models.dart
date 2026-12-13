import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/model_picker.dart';
import '../widgets/rows.dart';

/// The providers the server can call; a model names one of them.
const providers = ['deepseek'];
const efforts = ['low', 'medium', 'high', 'max'];

/// For an admin: the models people can pick for their chats — added, edited, turned
/// off, or removed.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key});

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  List<AiModel>? _models;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final models = await _api.manageModels();
      // Chats read the catalog once; tell them it changed.
      ModelCatalog.load(_api, fresh: true).ignore();
      if (mounted) {
        setState(() {
          _models = models;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _edit([AiModel? model]) async {
    tap();
    final changed = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => EditModelScreen(model: model)));
    if (changed == true) await _load();
  }

  Future<void> _toggle(AiModel model, bool on) async {
    try {
      await _api.updateModel(model.id, {'enabled': on});
      await _load();
    } on ApiError catch (e) {
      _toast(e.message);
    }
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final models = _models;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Models'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: GlassButton(icon: Ic.add, tooltip: 'Add a model', onPressed: _edit),
            ),
          ],
        ),
        body: models == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator.adaptive()
                    : Padding(padding: const EdgeInsets.all(24), child: Notice(_error!)),
              )
            : RefreshIndicator.adaptive(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 14),
                      child: Text(
                        'People pick from these in a chat’s composer. Auto, which picks for '
                        'each step, is always there too.',
                        style: TextStyle(color: p.textDim, fontSize: 14, height: 1.4),
                      ),
                    ),
                    if (models.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No models yet.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.textFaint),
                        ),
                      )
                    else
                      RowGroup(
                        children: [
                          for (final m in models)
                            ListTile(
                              onTap: () => _edit(m),
                              contentPadding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                              title: Text(
                                m.isDefault ? '${m.name} · default' : m.name,
                                style: TextStyle(
                                  color: m.enabled ? p.text : p.textFaint,
                                  fontSize: 16.5,
                                ),
                              ),
                              subtitle: Text(
                                '${m.provider} · ${m.model}',
                                style: TextStyle(color: p.textFaint, fontSize: 13),
                              ),
                              trailing: Semantics(
                                label: 'Offer ${m.name}',
                                child: Switch.adaptive(
                                  value: m.enabled,
                                  onChanged: (on) => _toggle(m, on),
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// A model's details: what people see (name, what it's for) and what the server calls
/// (provider, the provider's model name, the efforts it takes).
class EditModelScreen extends StatefulWidget {
  const EditModelScreen({super.key, this.model});
  final AiModel? model;

  @override
  State<EditModelScreen> createState() => _EditModelScreenState();
}

class _EditModelScreenState extends State<EditModelScreen> {
  late final _name = TextEditingController(text: widget.model?.name);
  late final _description = TextEditingController(text: widget.model?.description);
  late final _model = TextEditingController(text: widget.model?.model);
  late String _provider = widget.model?.provider ?? providers.first;
  late final Set<String> _efforts = {...?widget.model?.efforts};
  late String _defaultEffort = widget.model?.defaultEffort ?? 'high';
  late bool _isDefault = widget.model?.isDefault ?? false;
  bool _busy = false;
  String? _error;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    if (_efforts.isEmpty) _efforts.addAll(['low', 'high', 'max']);
    for (final c in [_name, _model]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _model.dispose();
    super.dispose();
  }

  bool get _valid =>
      _name.text.trim().isNotEmpty && _model.text.trim().isNotEmpty && _efforts.isNotEmpty;

  Future<void> _save() async {
    if (!_valid) {
      setState(() => _error = 'A model needs a name, the provider’s name for it and an effort.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final fields = {
      'name': _name.text.trim(),
      'description': _description.text.trim(),
      'provider': _provider,
      'model': _model.text.trim(),
      'efforts': [
        for (final e in efforts)
          if (_efforts.contains(e)) e,
      ],
      'default_effort': _efforts.contains(_defaultEffort) ? _defaultEffort : _efforts.first,
      'is_default': _isDefault,
    };
    try {
      if (widget.model == null) {
        await _api.createModel(fields);
      } else {
        await _api.updateModel(widget.model!.id, fields);
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  Future<void> _delete() async {
    final sure = await confirm(
      context,
      title: 'Remove ${widget.model!.name}?',
      message: 'Chats on it go back to Auto.',
      action: 'Remove',
    );
    if (!sure) return;
    try {
      await _api.deleteModel(widget.model!.id);
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
      child: Text(text, style: TextStyle(color: p.textDim, fontSize: 13.5)),
    );
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: Text(widget.model == null ? 'Add a model' : 'Edit model'),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            label('Name'),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: fieldDecoration(context, hint: 'Opus 5.5'),
            ),
            label('What it’s for'),
            TextField(
              controller: _description,
              decoration: fieldDecoration(context, hint: 'For complex work and everyday tasks'),
            ),
            label('Provider'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final name in providers)
                  _Pick(
                    label: name,
                    selected: _provider == name,
                    onTap: () => setState(() => _provider = name),
                  ),
              ],
            ),
            label('Model and version, as the provider names it'),
            TextField(
              controller: _model,
              autocorrect: false,
              decoration: fieldDecoration(context, hint: 'deepseek-v4-pro'),
            ),
            label('Efforts people can pick'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in efforts)
                  _Pick(
                    label: effortLabel(e),
                    selected: _efforts.contains(e),
                    onTap: () =>
                        setState(() => _efforts.contains(e) ? _efforts.remove(e) : _efforts.add(e)),
                  ),
              ],
            ),
            label('Effort unless someone picks one'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in efforts)
                  if (_efforts.contains(e))
                    _Pick(
                      label: effortLabel(e),
                      selected: _defaultEffort == e,
                      onTap: () => setState(() => _defaultEffort = e),
                    ),
              ],
            ),
            const SizedBox(height: 18),
            RowGroup(
              children: [
                SwitchListTile.adaptive(
                  value: _isDefault,
                  onChanged: (on) => setState(() => _isDefault = on),
                  title: const Text('Default'),
                  subtitle: Text(
                    'Listed first',
                    style: TextStyle(color: p.textFaint, fontSize: 13),
                  ),
                ),
              ],
            ),
            if (_error != null)
              Padding(padding: const EdgeInsets.only(top: 16), child: Notice(_error!)),
            const SizedBox(height: 22),
            PillButton(label: 'Save', busy: _busy, onPressed: _busy ? null : _save),
            if (widget.model != null) ...[
              const SizedBox(height: 10),
              PillButton(label: 'Remove', kind: ButtonKind.danger, onPressed: _delete),
            ],
          ],
        ),
      ),
    );
  }
}

/// One choice in a row of them: filled when picked.
class _Pick extends StatelessWidget {
  const _Pick({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: () {
          tap();
          onTap();
        },
        borderRadius: BorderRadius.circular(Radii.pill),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? p.accent : p.surface,
            borderRadius: BorderRadius.circular(Radii.pill),
          ),
          child: Text(label, style: TextStyle(color: selected ? p.onAccent : p.text, fontSize: 15)),
        ),
      ),
    );
  }
}
