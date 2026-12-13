import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/snapshots.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/glass.dart';
import '../widgets/common.dart';
import '../widgets/icons.dart';

/// The most bots one group takes, as on the web.
const maxGroupMembers = 6;

/// Start a group chat: a name, two to six bots, and a lead — the bot that answers a
/// message naming nobody. Closes with the new [Group]. Given a [group], it edits that
/// one's name, members and lead instead, and closes with it as saved.
class NewGroupScreen extends StatefulWidget {
  const NewGroupScreen({super.key, required this.bots, this.group});
  final List<Bot> bots;
  final Group? group;

  @override
  State<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends State<NewGroupScreen> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late final _members = <String>[...?widget.group?.members.map((m) => m.id)];
  late String? _lead = widget.group?.leadBotId;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _toggle(Bot bot) {
    tap();
    setState(() {
      _error = null;
      if (_members.remove(bot.id)) {
        if (_lead == bot.id) _lead = _members.firstOrNull;
      } else if (_members.length < maxGroupMembers) {
        _members.add(bot.id);
        _lead ??= bot.id;
      }
    });
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final names = {for (final b in widget.bots) b.id: b.name};
    final name = _name.text.trim().isNotEmpty
        ? _name.text.trim()
        : _members.map((id) => names[id]).join(', ');
    final api = SessionScope.read(context).api;
    final editing = widget.group;
    try {
      final group = editing == null
          ? await api.createGroup(name, _members, _lead)
          : await api.updateGroup(editing.id, {
              if (name != editing.name) 'name': name,
              'members': _members,
              'lead': _lead,
            });
      if (mounted) Navigator.pop(context, group);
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
    final editing = widget.group != null;
    // A member that is hidden (or not in the list at all) still shows, so it can be
    // taken out.
    final bots = [
      ...widget.bots.where((b) => !b.hidden || _members.contains(b.id)),
      for (final m in widget.group?.members ?? const <GroupMember>[])
        if (!widget.bots.any((b) => b.id == m.id))
          Bot.fromJson({'id': m.id, 'name': m.name, 'label': m.label}),
    ];
    final chosen = [for (final id in _members) bots.firstWhere((b) => b.id == id)];
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: Text(editing ? 'Edit group' : 'New group'),
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    children: [
                      Text(
                        'Talk to several agents at once. Name one with @ to give it the request, or @everyone; a message naming nobody goes to the lead.',
                        style: TextStyle(color: p.textDim, fontSize: 14.5, height: 1.45),
                      ),
                      const SectionLabel('Name'),
                      TextField(
                        controller: _name,
                        textCapitalization: TextCapitalization.sentences,
                        style: TextStyle(color: p.text),
                        decoration: fieldDecoration(context, hint: 'Book buying'),
                      ),
                      SectionLabel('Agents · ${_members.length} of up to $maxGroupMembers'),
                      for (final bot in bots)
                        _BotChoice(
                          bot: bot,
                          selected: _members.contains(bot.id),
                          enabled: _members.contains(bot.id) || _members.length < maxGroupMembers,
                          onTap: () => _toggle(bot),
                        ),
                      if (chosen.length >= 2) ...[
                        const SectionLabel('Lead'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final bot in chosen)
                              ChoiceChip(
                                label: Text(bot.name, overflow: TextOverflow.ellipsis),
                                selected: _lead == bot.id,
                                materialTapTargetSize: MaterialTapTargetSize.padded,
                                onSelected: (_) => setState(() => _lead = bot.id),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  minimum: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Column(
                      spacing: 8,
                      children: [
                        if (_error != null) Notice(_error!),
                        // Never dimmed: a faded label is hard to read, so a tap says what is
                        // missing instead.
                        PillButton(
                          label: editing ? 'Save' : 'Start the group',
                          busy: _busy,
                          onPressed: _members.length < 2
                              ? () => setState(() => _error = 'Pick at least two agents')
                              : _create,
                        ),
                      ],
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
}

class _BotChoice extends StatelessWidget {
  const _BotChoice({
    required this.bot,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });
  final Bot bot;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      checked: selected,
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        onTap: enabled ? onTap : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                BotAvatar(
                  botId: bot.id,
                  appearance: bot.appearance,
                  mood: selected ? 'happy' : moodOfBot(bot),
                  size: 44,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bot.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      if (bot.label.isNotEmpty)
                        Text(
                          bot.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.textFaint, fontSize: 13),
                        ),
                    ],
                  ),
                ),
                Icon(
                  selected ? Icons.check_circle : Ic.radioButtonUnchecked,
                  color: selected ? p.text : p.textFaint,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
