import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/rows.dart';

/// What an approval rule covers, in words, as `ui/features/bots/lib/rules.ts`.
const ruleActions = <String, String>{
  '*': 'Any action',
  'navigate': 'Opening a page',
  'click': 'Clicking',
  'type': 'Typing',
  'select': 'Choosing an option',
  'press': 'Pressing a key',
  'upload': 'Uploading files to a site',
  'paste': 'Pasting',
  'download': 'Downloading files',
  'point': 'Clicking outside the page',
  'sign_in': 'Signing in with a saved login',
  'run_command': 'Running commands in the sandbox',
  'run_local': 'Running commands on this computer',
  'use_connector': 'Using a connected app',
};

/// A rule's decision, in words.
const ruleDecisions = {'allow': 'Allow', 'ask': 'Ask first', 'deny': 'Never'};

/// When a bot asks before acting. By default it asks before anything consequential;
/// rules change that per action and site. Never beats ask, which beats allow.
class RulesScreen extends StatefulWidget {
  const RulesScreen({super.key, required this.bot});
  final Bot bot;

  @override
  State<RulesScreen> createState() => _RulesScreenState();
}

class _RulesScreenState extends State<RulesScreen> {
  List<Rule>? _rules;
  String? _error;
  late bool _review = widget.bot.autoReview;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final rules = await _api.listRules(widget.bot.id);
      if (mounted) {
        setState(() {
          _rules = rules;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
    await _load();
  }

  Future<void> _setReview(bool on) async {
    setState(() => _review = on);
    try {
      await _api.updateBot(widget.bot.id, {'auto_review': on});
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _review = !on);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _add() async {
    final rule = await showGlassSheet<({String action, String host, String decision})>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _RuleSheet(),
    );
    if (rule == null) return;
    await _run(() => _api.putRule(widget.bot.id, rule.action, rule.host, rule.decision));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rules = _rules;
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Approvals'),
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
                padding: EdgeInsets.fromLTRB(20, 4, 20, MediaQuery.paddingOf(context).bottom + 24),
                children: [
                  Text(
                    'By default ${widget.bot.name} asks before anything it judges consequential (orders, sending, posting, deleting). Passwords and codes never go through it. Never beats ask, which beats allow.',
                    style: TextStyle(color: p.textDim, fontSize: 14.5, height: 1.45),
                  ),
                  const SizedBox(height: 14),
                  RowGroup(
                    children: [
                      SwitchListTile.adaptive(
                        value: _review,
                        onChanged: _setReview,
                        title: Text(
                          'Auto Review',
                          style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          'A second model checks risky steps against what you asked. A concern asks you; a clear mismatch is refused.',
                          style: TextStyle(color: p.textFaint, fontSize: 13, height: 1.35),
                        ),
                      ),
                    ],
                  ),
                  const SectionLabel('Rules'),
                  if (rules == null)
                    Padding(
                      padding: const EdgeInsets.only(top: 24),
                      child: Center(
                        child: _error == null
                            ? const CircularProgressIndicator()
                            : Column(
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
                  else ...[
                    if (_error != null)
                      Padding(padding: const EdgeInsets.only(bottom: 8), child: Notice(_error!)),
                    if (rules.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                        child: Text(
                          'No rules yet. “Always allow” on an approval card adds one here.',
                          style: TextStyle(color: p.textFaint, fontSize: 14.5),
                        ),
                      )
                    else
                      RowGroup(
                        children: [
                          for (final r in rules)
                            _RuleRow(
                              rule: r,
                              onDecide: (d) =>
                                  _run(() => _api.putRule(widget.bot.id, r.actionType, r.host, d)),
                              onDelete: () => _run(() => _api.deleteRule(widget.bot.id, r.id)),
                            ),
                        ],
                      ),
                    const SizedBox(height: 16),
                    PillButton(
                      label: 'Add a rule',
                      icon: Ic.add,
                      kind: ButtonKind.secondary,
                      onPressed: _add,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RuleRow extends StatelessWidget {
  const _RuleRow({required this.rule, required this.onDecide, required this.onDelete});
  final Rule rule;
  final ValueChanged<String> onDecide;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final decision = ruleDecisions[rule.decision] ?? rule.decision;
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      title: Text(
        ruleActions[rule.actionType] ?? rule.actionType,
        style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        rule.host.isEmpty ? 'On every site' : 'On ${rule.host}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.textFaint, fontSize: 13),
      ),
      trailing: PopupMenuButton<String>(
        tooltip: 'Change “$decision”',
        onSelected: (v) => v == 'delete' ? onDelete() : onDecide(v),
        itemBuilder: (_) => [
          for (final MapEntry(:key, :value) in ruleDecisions.entries)
            CheckedPopupMenuItem(value: key, checked: key == rule.decision, child: Text(value)),
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'delete',
            child: Text('Remove rule', style: TextStyle(color: p.danger)),
          ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                decision,
                style: TextStyle(
                  color: rule.decision == 'deny' ? p.danger : p.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Icon(Ic.expandMore, size: 20, color: p.textFaint),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// A new rule: which action, on which site, and what to do.
class _RuleSheet extends StatefulWidget {
  const _RuleSheet();

  @override
  State<_RuleSheet> createState() => _RuleSheetState();
}

class _RuleSheetState extends State<_RuleSheet> {
  final _host = TextEditingController();
  String _action = '*';
  String _decision = 'ask';

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Add a rule',
                style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SectionLabel('When it’s'),
              DropdownButtonFormField<String>(
                initialValue: _action,
                isExpanded: true,
                dropdownColor: p.surface,
                decoration: fieldDecoration(context),
                items: [
                  for (final MapEntry(:key, :value) in ruleActions.entries)
                    DropdownMenuItem(
                      value: key,
                      child: Text(value, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setState(() => _action = v ?? _action),
              ),
              const SectionLabel('On site'),
              TextField(
                controller: _host,
                keyboardType: TextInputType.url,
                autocorrect: false,
                style: TextStyle(color: p.text, fontSize: 16),
                decoration: fieldDecoration(context, hint: 'example.com, or empty for every site'),
              ),
              const SectionLabel('Then'),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  for (final MapEntry(:key, :value) in ruleDecisions.entries)
                    ButtonSegment(
                      value: key,
                      label: Text(value, textAlign: TextAlign.center),
                    ),
                ],
                selected: {_decision},
                onSelectionChanged: (s) => setState(() => _decision = s.first),
              ),
              const SizedBox(height: 20),
              PillButton(
                label: 'Add rule',
                onPressed: () => Navigator.pop(context, (
                  action: _action,
                  host: _host.text.trim().toLowerCase(),
                  decision: _decision,
                )),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
