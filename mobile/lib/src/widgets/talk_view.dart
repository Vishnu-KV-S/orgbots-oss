import 'package:flutter/material.dart';

import '../api.dart';
import '../bot3d/snapshots.dart';
import '../conversation.dart';
import '../roster.dart';
import '../screens/chat.dart';
import '../session.dart';
import '../theme.dart';
import 'common.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';
import 'rich_text.dart';
import 'work_block.dart';

/// Turns with other bots as one quiet line, as the work line is: their faces, small
/// and overlapping, and what happened — "Asked Researcher · 1m 12s ›", or "Asked
/// Researcher, Writer" for several back to back. Shimmering while one still works.
/// Tapped, one turn opens to its question and answer; several open to a list of them.
class TalksView extends StatelessWidget {
  const TalksView({super.key, required this.item, required this.bot, required this.conversation});
  final TalksItem item;

  /// The bot whose conversation this is: the one that asked.
  final Bot bot;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final roster = Roster.of(SessionScope.of(context).api);
    return ListenableBuilder(
      listenable: roster,
      builder: (context, _) {
        final talks = item.talks;
        final live = item.open && conversation.working;
        final others = _distinct(talks, roster);
        final String summary;
        if (talks.length == 1) {
          final t = talks.single;
          final name = others.single.name;
          final took = t.answer?.createdAt.difference(t.ask.createdAt);
          summary = [
            live ? 'Asking $name' : _lines(t, name).$1,
            if (!live && took != null && !took.isNegative) formatSpan(took),
          ].join(' · ');
        } else {
          final names = others.map((o) => o.name).toList();
          final who = names.length <= 2
              ? names.join(' and ')
              : '${names.take(2).join(', ')} and ${names.length - 2} more';
          summary = '${live ? 'Working with' : 'Worked with'} $who';
        }
        final failed = talks.any((t) => t.ask.ok == false || t.answer?.ok == false);

        return Semantics(
          button: true,
          label: summary,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: () {
              tap();
              if (talks.length == 1) {
                showTalkSheet(context, conversation, talks.single, bot);
              } else {
                _showTalks(context, conversation, item, bot);
              }
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Faces(bots: [for (final o in others) o.bot], working: live),
                  const SizedBox(width: 9),
                  Flexible(
                    child: Shimmer(
                      active: live,
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textFaint, fontSize: 14.5),
                      ),
                    ),
                  ),
                  if (live) ...[
                    const SizedBox(width: 8),
                    Elapsed(
                      since: talks.first.ask.createdAt,
                      style: TextStyle(color: p.textFaint, fontSize: 13),
                    ),
                  ] else if (failed) ...[
                    const SizedBox(width: 6),
                    Icon(Ic.errorOutline, size: 15, color: p.textFaint),
                  ],
                  const SizedBox(width: 2),
                  Icon(Ic.chevronRightRounded, size: 18, color: p.textFaint),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The bots in these turns, each once, in the order they came: known, or by name.
List<({Bot? bot, String name})> _distinct(List<TalkItem> talks, Roster roster) {
  final seen = <String>{};
  return [
    for (final t in talks)
      if (seen.add(t.botName.toLowerCase()))
        () {
          final b = roster.find(id: t.botId, name: t.botName);
          return (bot: b, name: b?.name ?? (t.botName.isEmpty ? 'a helper' : t.botName));
        }(),
  ];
}

/// Small faces overlapping, as a group's avatars: up to three, then "+2".
class _Faces extends StatelessWidget {
  const _Faces({required this.bots, required this.working});
  final List<Bot?> bots;
  final bool working;

  static const _size = 22.0;
  static const _step = 14.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final shown = bots.take(3).toList();
    final more = bots.length - shown.length;
    return SizedBox(
      width: _size + _step * (shown.length - 1) + (more > 0 ? _step + 4 : 0),
      height: _size,
      child: Stack(
        children: [
          for (final (i, b) in shown.indexed)
            Positioned(
              left: i * _step,
              child: Container(
                // A ring in the page's colour, so overlapping faces stay apart.
                decoration: BoxDecoration(color: p.bg, shape: BoxShape.circle),
                padding: const EdgeInsets.all(1),
                child: TalkFace(bot: b, size: _size - 2, working: working),
              ),
            ),
          if (more > 0)
            Positioned(
              left: shown.length * _step,
              child: Container(
                width: _size,
                height: _size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.raised,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.bg),
                ),
                child: Text('+$more', style: TextStyle(color: p.textDim, fontSize: 9.5)),
              ),
            ),
        ],
      ),
    );
  }
}

/// Several turns with bots, one row each; a row opens that turn.
Future<void> _showTalks(
  BuildContext context,
  Conversation conversation,
  TalksItem item,
  Bot asker,
) {
  return showGlassSheet<void>(
    context: context,
    builder: (sheet) {
      final p = Palette.of(sheet);
      final roster = Roster.of(SessionScope.of(sheet).api);
      return SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: conversation,
          builder: (sheet, _) {
            final talks = [
              for (final i in group(conversation.messages))
                if (i is TalksItem && i.id == item.id) ...i.talks,
            ];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 2, 22, 8),
                  child: Text(
                    '${talks.length} turns with other agents',
                    style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                for (final t in talks)
                  () {
                    final other = roster.find(id: t.botId, name: t.botName);
                    final name = other?.name ?? (t.botName.isEmpty ? 'a helper' : t.botName);
                    final (title, subtitle) = _lines(t, name);
                    return ListTile(
                      leading: TalkFace(
                        bot: other,
                        size: 34,
                        working: t.open && conversation.working,
                      ),
                      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: subtitle.isEmpty
                          ? null
                          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Icon(Ic.chevronRightRounded, color: p.textFaint),
                      onTap: () {
                        tap();
                        Navigator.pop(sheet);
                        showTalkSheet(context, conversation, t, asker);
                      },
                    );
                  }(),
                const SizedBox(height: 8),
              ],
            );
          },
        ),
      );
    },
  );
}

String _task(TalkItem item) =>
    item.ask.action['text'] is String ? (item.ask.action['text'] as String).trim() : '';

/// The row's two lines: who, and what about.
(String, String) _lines(TalkItem item, String name) {
  final task = _task(item);
  final failed = item.ask.ok == false || item.answer?.ok == false;
  return switch (item.kind) {
    'ask_bot' when failed => ('Couldn’t reach $name', (item.answer ?? item.ask).error),
    'ask_bot' when item.answer != null => ('$name answered', task),
    'ask_bot' => ('Asked $name', task),
    'message_bot' when failed => ('Couldn’t message $name', item.ask.error),
    'message_bot' when item.ask.action['handoff'] == true => ('Handed off to $name', task),
    'message_bot' => ('Messaged $name', task),
    'create_bot' when failed => ('Couldn’t make $name', item.ask.error),
    'create_bot' when item.ask.action['project'] is String => (
      'Hired $name into “${item.ask.action['project']}”',
      item.ask.action['label'] is String ? item.ask.action['label'] as String : '',
    ),
    'create_bot' => (
      'Made a helper: $name',
      item.ask.action['label'] is String ? item.ask.action['label'] as String : '',
    ),
    _ => ('$name answered', item.ask.content.replaceAll(RegExp(r'\s+'), ' ').trim()),
  };
}

/// Another bot's face, small: its moving head when the roster knows it, a plain robot
/// otherwise.
class TalkFace extends StatelessWidget {
  const TalkFace({super.key, required this.bot, required this.size, this.working = false});
  final Bot? bot;
  final double size;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final b = bot;
    if (b != null) {
      return BotAvatar(botId: b.id, appearance: b.appearance, size: size, working: working);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
      child: Icon(Ic.smartToyOutlined, size: size * 0.52, color: p.textDim),
    );
  }
}

/// The turn with the other bot, as the whole conversation between the two of them.
Future<void> showTalkSheet(
  BuildContext context,
  Conversation conversation,
  TalkItem item,
  Bot asker,
) => showThread(context, conversation, asker, botId: item.botId, botName: item.botName);

/// Everything this bot and another said to each other, as a chat between the two:
/// the other bot on the left under its face, this one on the right, the newest at the
/// foot, and over it where things stand — waiting, answered, handed over.
Future<void> showThread(
  BuildContext context,
  Conversation conversation,
  Bot asker, {
  String botId = '',
  String botName = '',
}) {
  return showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) =>
        _ThreadSheet(conversation: conversation, asker: asker, botId: botId, botName: botName),
  );
}

/// One line of a thread between two bots.
class _Said {
  _Said({required this.mine, required this.text, required this.at, this.why = '', this.note = ''});

  /// Said by the bot whose conversation this is, not the other one.
  final bool mine;
  final String text;
  final DateTime at;

  /// Why it reached out, from its own reasoning: behind a "Why?".
  final String why;

  /// A line in place of a message: "Couldn't reach Assistant", "Made Assistant".
  final String note;
}

/// The thread with one bot, read out of the conversation. A bot is told apart by its
/// id where the step has one — two bots can share a name — and by name otherwise.
List<_Said> _threadWith(List<BotMessage> messages, {required String id, required String name}) {
  final lower = name.trim().toLowerCase();
  bool isThem(String otherId, String otherName) =>
      id.isNotEmpty && otherId.isNotEmpty ? otherId == id : otherName.trim().toLowerCase() == lower;
  String idOf(BotMessage m) {
    for (final k in ['helper_id', 'recipient_id']) {
      final v = m.payload[k];
      if (v is String && v.isNotEmpty) return v;
    }
    return '';
  }

  final said = <_Said>[];
  for (final m in messages) {
    if (m.role == 'user' && m.fromBotName.isNotEmpty) {
      if (isThem(m.fromBotId, m.fromBotName)) {
        said.add(_Said(mine: false, text: m.content, at: m.createdAt));
      }
      continue;
    }
    if (m.role != 'activity' || !talkActions.contains(m.actionType)) continue;
    final bot = m.action['bot'] is String ? m.action['bot'] as String : '';
    if (!isThem(idOf(m), bot)) continue;
    final text = m.action['text'] is String ? (m.action['text'] as String).trim() : '';
    switch (m.actionType) {
      case 'ask_bot' || 'message_bot' when m.ok == false:
        said.add(_Said(mine: true, text: '', at: m.createdAt, note: _plain(m.error)));
      case 'ask_bot' || 'message_bot':
        said.add(
          _Said(
            mine: true,
            text: text,
            at: m.createdAt,
            why: _plain(m.content),
            note: m.action['handoff'] == true ? 'Handed the task over' : '',
          ),
        );
      case 'bot_answer':
        said.add(_Said(mine: false, text: m.content, at: m.createdAt));
      case 'create_bot':
        said.add(_Said(mine: true, text: '', at: m.createdAt, note: 'Made $name a helper'));
    }
  }
  return said;
}

/// A bot's reasoning, for a person: without the ids it uses to tell bots apart.
String _plain(String s) => s.replaceAll(RegExp(r'\s*\[[0-9a-f]{6,}\]'), '').trim();

class _ThreadSheet extends StatelessWidget {
  const _ThreadSheet({
    required this.conversation,
    required this.asker,
    required this.botId,
    required this.botName,
  });
  final Conversation conversation;
  final Bot asker;
  final String botId;
  final String botName;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final roster = Roster.of(SessionScope.of(context).api);
    final height = MediaQuery.sizeOf(context).height;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height * 0.88),
      child: ListenableBuilder(
        listenable: Listenable.merge([conversation, roster]),
        builder: (context, _) {
          final other = roster.find(id: botId, name: botName);
          final name = other?.name ?? (botName.isEmpty ? 'Helper' : botName);
          final id = other?.id ?? botId;
          final said = _threadWith(conversation.messages, id: id, name: name);
          final waiting = [
            for (final i in group(conversation.messages))
              if (i is TalksItem)
                for (final t in i.talks)
                  if (t.open && (t.botId == id || t.botName.toLowerCase() == name.toLowerCase())) t,
          ].lastOrNull;
          final live = waiting != null && conversation.working;
          final about = other == null
              ? ''
              : (other.label.isNotEmpty ? other.label : other.description);
          final faint = TextStyle(color: p.textFaint, fontSize: 13);

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 6),
                child: Row(
                  spacing: 14,
                  children: [
                    TalkFace(bot: other, size: 52, working: live),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 19,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.3,
                            ),
                          ),
                          if (about.isNotEmpty)
                            Text(about, maxLines: 1, overflow: TextOverflow.ellipsis, style: faint),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Ic.close, size: 20, color: p.textDim),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                child: _Status(
                  said: said,
                  live: live,
                  since: waiting?.ask.createdAt,
                  name: name,
                  asker: asker.name,
                ),
              ),
              Divider(height: 1, color: p.line),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  children: [
                    if (live)
                      Padding(
                        padding: const EdgeInsets.only(top: 10, left: 2),
                        child: Row(
                          spacing: 8,
                          children: [
                            TalkFace(bot: other, size: 24, working: true),
                            const ThinkingDots(),
                          ],
                        ),
                      ),
                    // Newest at the foot, where a chat's is; the list runs upward.
                    for (final (i, s) in said.indexed.toList().reversed)
                      _Bubble(
                        said: s,
                        // Who and when once per run of one side's messages.
                        first: i == 0 || said[i - 1].mine != s.mine,
                        face: s.mine ? asker : other,
                        name: s.mine ? asker.name : name,
                      ),
                  ],
                ),
              ),
              if (other != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: PillButton(
                    label: 'Chat with $name',
                    kind: ButtonKind.secondary,
                    icon: Ic.chatBubbleOutlineRounded,
                    onPressed: () {
                      final nav = Navigator.of(context);
                      nav.pop();
                      nav.push(MaterialPageRoute<void>(builder: (_) => ChatScreen(bot: other)));
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Where the thread stands, in a word and a sign: waiting, answered, handed over.
class _Status extends StatelessWidget {
  const _Status({
    required this.said,
    required this.live,
    required this.since,
    required this.name,
    required this.asker,
  });
  final List<_Said> said;
  final bool live;
  final DateTime? since;
  final String name;
  final String asker;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final last = said.lastOrNull;
    final lastAsk = said.lastIndexWhere((s) => s.mine && s.text.isNotEmpty);
    final answered = lastAsk >= 0 && said.skip(lastAsk + 1).any((s) => !s.mine);
    final took = answered
        ? said.skip(lastAsk + 1).firstWhere((s) => !s.mine).at.difference(said[lastAsk].at)
        : null;
    final (IconData icon, String text) = switch (last) {
      _ when live => (Ic.hourglassEmpty, '$name is working on it'),
      _Said(note: final n) when n.isNotEmpty && n != 'Handed the task over' && !answered => (
        Ic.errorOutline,
        n,
      ),
      _ when answered => (
        Ic.checkCircleOutline,
        took == null || took.isNegative ? 'Replied' : 'Replied in ${formatSpan(took)}',
      ),
      _Said(note: 'Handed the task over') => (Ic.swapHoriz, '$name owns the task now'),
      _Said(mine: true) => (Ic.sendOutlined, 'Sent — the reply comes back to $asker'),
      _ => (Ic.chatBubbleOutline, 'No messages yet'),
    };
    return Row(
      spacing: 7,
      children: [
        Icon(icon, size: 15, color: p.textDim),
        Flexible(
          child: Shimmer(
            active: live,
            child: Text(text, style: TextStyle(color: p.textDim, fontSize: 13.5)),
          ),
        ),
        if (live && since != null) ...[
          const Spacer(),
          Elapsed(
            since: since!,
            style: TextStyle(color: p.textFaint, fontSize: 12.5),
          ),
        ],
      ],
    );
  }
}

/// One message in the thread: a bubble on its sender's side, with the sender's face
/// and name over the first of a run, and the reason it was sent a tap away.
class _Bubble extends StatefulWidget {
  const _Bubble({required this.said, required this.first, required this.face, required this.name});
  final _Said said;
  final bool first;
  final Bot? face;
  final String name;

  @override
  State<_Bubble> createState() => _BubbleState();
}

class _BubbleState extends State<_Bubble> {
  bool _why = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = widget.said;
    final when = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(s.at.toLocal()));
    final faint = TextStyle(color: p.textFaint, fontSize: 12);
    final align = s.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start;

    if (s.text.isEmpty) {
      // A note, not a message: centred and quiet.
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Center(
          child: Text(
            s.note,
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 13),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: widget.first ? 14 : 4),
      child: Column(
        crossAxisAlignment: align,
        spacing: 5,
        children: [
          if (widget.first)
            Row(
              mainAxisAlignment: s.mine ? MainAxisAlignment.end : MainAxisAlignment.start,
              spacing: 6,
              children: [
                TalkFace(bot: widget.face, size: 20),
                Text(
                  widget.name,
                  style: TextStyle(color: p.textDim, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                Text(when, style: faint),
              ],
            ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: s.mine ? p.bubble : p.surface,
                border: s.mine ? null : Border.all(color: p.line),
                borderRadius: BorderRadius.circular(18),
              ),
              child: s.mine
                  ? SelectableText(
                      s.text,
                      style: TextStyle(color: p.text, fontSize: 15, height: 1.45),
                    )
                  : BotText(s.text),
            ),
          ),
          if (s.note.isNotEmpty || s.why.isNotEmpty)
            Row(
              mainAxisAlignment: s.mine ? MainAxisAlignment.end : MainAxisAlignment.start,
              spacing: 10,
              children: [
                if (s.note.isNotEmpty) Text(s.note, style: faint),
                if (s.why.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      tap();
                      setState(() => _why = !_why);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        _why ? 'Hide why' : 'Why?',
                        style: faint.copyWith(
                          color: p.textDim,
                          decoration: TextDecoration.underline,
                          decorationColor: p.textFaint,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          AnimatedSize(
            duration: Motion.base,
            curve: Motion.ease,
            alignment: Alignment.topCenter,
            child: !_why
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      s.why,
                      textAlign: s.mine ? TextAlign.right : TextAlign.left,
                      style: TextStyle(color: p.textFaint, fontSize: 13, height: 1.4),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
