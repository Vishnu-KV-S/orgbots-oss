import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import 'common.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';

/// What a chat runs on: a model from the organisation's catalog and how hard it thinks.
/// Both null is the automatic choice, made step by step.
typedef ModelChoice = ({String? modelId, String? effort});

/// The catalog, read once and shared by every chat: it changes only when an admin
/// changes it, and a chat should not wait on it to open.
abstract final class ModelCatalog {
  static Api? _api;
  static Future<({List<AiModel> models, bool canManage})>? _pending;

  static Future<({List<AiModel> models, bool canManage})> load(Api api, {bool fresh = false}) {
    if (fresh || _pending == null || !identical(api, _api)) {
      _api = api;
      _pending = api.listModels()
        ..catchError((Object _) {
          _pending = null;
          return (models: <AiModel>[], canManage: false);
        });
    }
    return _pending!;
  }
}

/// "Pro 5" and "High", or "Auto" alone: what the composer's chip says of a choice.
({String name, String? effort}) describeChoice(List<AiModel> models, ModelChoice choice) {
  final model = models.where((m) => m.id == choice.modelId).firstOrNull;
  if (model == null) return (name: 'Auto', effort: null);
  return (name: model.name, effort: effortLabel(choice.effort ?? model.defaultEffort));
}

String effortLabel(String effort) =>
    effort.isEmpty ? '' : '${effort[0].toUpperCase()}${effort.substring(1)}';

/// The model sheet, as Claude's: the catalog with what each is for and its version,
/// the one in use ticked, and below it how hard the model thinks. Returns the new
/// choice, or null when closed without one.
Future<ModelChoice?> showModelPicker(
  BuildContext context, {
  required List<AiModel> models,
  required ModelChoice current,
}) => showGlassSheet<ModelChoice>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _ModelSheet(models: models, current: current),
);

class _ModelSheet extends StatefulWidget {
  const _ModelSheet({required this.models, required this.current});
  final List<AiModel> models;
  final ModelChoice current;

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  /// Showing the efforts instead of the models.
  bool _efforts = false;

  AiModel? get _model => widget.models.where((m) => m.id == widget.current.modelId).firstOrNull;

  void _pick(ModelChoice choice) {
    tap();
    Navigator.pop(context, choice);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final model = _model;
    final effort = widget.current.effort ?? model?.defaultEffort;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 56,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: GlassButton(
                      icon: _efforts ? Ic.arrowBack : Ic.close,
                      tooltip: _efforts ? 'Back' : 'Close',
                      onPressed: () =>
                          _efforts ? setState(() => _efforts = false) : Navigator.pop(context),
                    ),
                  ),
                  Text(
                    _efforts ? 'Effort' : 'Model',
                    style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Flexible(
              child: AnimatedSwitcher(
                duration: Motion.base,
                switchInCurve: Motion.ease,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(
                      begin: Offset(_efforts ? 0.08 : -0.08, 0),
                      end: Offset.zero,
                    ).animate(a),
                    child: child,
                  ),
                ),
                child: _efforts && model != null
                    ? SingleChildScrollView(
                        key: const ValueKey('efforts'),
                        child: _Group(
                          children: [
                            for (final e in model.efforts)
                              _Option(
                                title: effortLabel(e),
                                subtitle: _effortHint(e),
                                selected: e == effort,
                                onTap: () => _pick((modelId: model.id, effort: e)),
                              ),
                          ],
                        ),
                      )
                    : SingleChildScrollView(
                        key: const ValueKey('models'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 14,
                          children: [
                            _Group(
                              children: [
                                _Option(
                                  title: 'Auto',
                                  subtitle:
                                      'Picks a model for each step: quick ones for '
                                      'small steps, thinking when it’s stuck',
                                  selected: model == null,
                                  onTap: () => _pick((modelId: null, effort: null)),
                                ),
                                for (final m in widget.models)
                                  _Option(
                                    title: m.name,
                                    subtitle: m.description,
                                    version: m.model,
                                    selected: m.id == model?.id,
                                    onTap: () => _pick((modelId: m.id, effort: null)),
                                  ),
                              ],
                            ),
                            if (model != null && model.efforts.length > 1)
                              _Group(
                                children: [
                                  _Option(
                                    title: 'Effort',
                                    trailing: effortLabel(effort ?? ''),
                                    onTap: () {
                                      tap();
                                      setState(() => _efforts = true);
                                    },
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _effortHint(String effort) => switch (effort) {
    'low' => 'Fastest, for simple asks',
    'medium' => 'Balanced for everyday work',
    'high' => 'More care on harder work',
    'max' => 'Thinks longest, for the toughest problems',
    _ => '',
  };
}

/// Rows on one rounded card, with hairlines between them.
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GlassCard(
      child: Column(
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0)
              Divider(height: 0.5, thickness: 0.5, indent: 20, endIndent: 20, color: p.line),
            child,
          ],
        ],
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    required this.title,
    required this.onTap,
    this.subtitle = '',
    this.version,
    this.trailing,
    this.selected = false,
  });

  final String title;
  final String subtitle;
  final String? version;

  /// A value and a chevron, for a row that opens more.
  final String? trailing;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 16, 12),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      Text.rich(
                        TextSpan(
                          text: title,
                          children: [
                            if (version != null && version!.isNotEmpty)
                              TextSpan(
                                text: '  $version',
                                style: TextStyle(color: p.textFaint, fontSize: 13),
                              ),
                          ],
                        ),
                        style: TextStyle(color: p.text, fontSize: 16.5, letterSpacing: -0.2),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: TextStyle(color: p.textDim, fontSize: 13.5, height: 1.3),
                        ),
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  Text(trailing!, style: TextStyle(color: p.textDim, fontSize: 16)),
                  Icon(Ic.chevronRight, size: 18, color: p.textFaint),
                ] else if (selected)
                  Icon(Ic.check, size: 20, color: p.text),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
