import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../conversation.dart';
import '../roster.dart';
import '../session.dart';
import '../theme.dart';
import 'cards.dart';
import 'common.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';
import 'rich_text.dart';
import 'talk_view.dart';
import 'work_block.dart';

const _quickReactions = ['👍', '👎', '❤️', '🎉'];

/// One row of the conversation: your message in a bubble, the bot's reply full-width
/// like a document, steps folded into a work block, a turn with another bot under its
/// face, and the cards that need you.
class ItemView extends StatefulWidget {
  const ItemView({
    super.key,
    required this.item,
    required this.bot,
    required this.live,
    required this.conversation,
  });

  final Item item;
  final Bot bot;

  /// This is the last item and the bot is still working on it.
  final bool live;
  final Conversation conversation;

  @override
  State<ItemView> createState() => _ItemViewState();
}

class _ItemViewState extends State<ItemView> {
  List<String>? _reactions;

  Future<void> _react(BotMessage m, String emoji) async {
    final mine = _reactions ?? m.reactions;
    try {
      final result = await SessionScope.read(context).api
          .react(widget.bot.id, m.id, emoji, !mine.contains(emoji));
      if (mounted) setState(() => _reactions = result);
    } on ApiError {
      // A reaction that did not save just does not show.
    }
  }

  void _menu(BotMessage m) {
    HapticFeedback.mediumImpact();
    showGlassSheet<void>(
      context: context,
      builder: (context) {
        final p = Palette.of(context);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final e in _quickReactions)
                    InkWell(
                      borderRadius: BorderRadius.circular(Radii.pill),
                      onTap: () {
                        Navigator.pop(context);
                        _react(m, e);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
                        child: Text(e, style: const TextStyle(fontSize: 24)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Ic.copyRounded),
                title: const Text('Copy text'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: m.content));
                  Navigator.pop(context);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final item = widget.item;
    final convo = widget.conversation;
    final bot = widget.bot;
    if (item is WorkItem) {
      return WorkBlock(item: item, live: widget.live, conversation: convo);
    }
    if (item is TalksItem) {
      return TalksView(item: item, bot: bot, conversation: convo);
    }
    final m = (item as MessageItem).message;

    switch (m.role) {
      // From another bot: on the bot's side, under its face and name, not in your
      // bubble — you did not write it.
      case 'user' when m.fromBotName.isNotEmpty:
        return _FromBot(message: m, bot: bot, conversation: convo);
      case 'user':
        final label = m.fromName.isNotEmpty
            ? m.fromName
            : m.routine.isNotEmpty
            ? 'Routine · ${m.routine}'
            : m.payload['voice'] == true
            ? 'Said in a voice chat'
            : null;
        return Padding(
          padding: const EdgeInsets.only(left: 56),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 6,
            children: [
              if (label != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(label, style: TextStyle(color: p.textFaint, fontSize: 11.5)),
                ),
              if (m.attachments.isNotEmpty)
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final a in m.attachments)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        constraints: const BoxConstraints(maxWidth: 220),
                        decoration: BoxDecoration(
                          color: p.bubble,
                          borderRadius: BorderRadius.circular(Radii.md),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 6,
                          children: [
                            Icon(
                              a.mediaType.startsWith('image/')
                                  ? Ic.imageOutlined
                                  : Ic.descriptionOutlined,
                              size: 15,
                              color: p.textDim,
                            ),
                            Flexible(
                              child: Text(
                                a.name,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.text, fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              if (m.content.isNotEmpty)
                GestureDetector(
                  onLongPress: () => _menu(m),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
                    decoration: BoxDecoration(
                      color: p.bubble,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Text(
                      m.content,
                      style: TextStyle(
                        color: p.text,
                        fontSize: 16.5,
                        height: 1.45,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      case 'bot':
        final reactions = _reactions ?? m.reactions;
        return GestureDetector(
          onLongPress: () => _menu(m),
          behavior: HitTestBehavior.opaque,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              // Full-width text with no name over it, as Claude's replies read: the
              // header already says who is talking.
              BotText(m.content),
              if (m.screenshotId.isNotEmpty)
                ScreenshotThumb(botId: bot.id, screenshotId: m.screenshotId),
              if (reactions.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final e in reactions)
                      Semantics(
                        button: true,
                        label: 'Remove reaction $e',
                        excludeSemantics: true,
                        child: GestureDetector(
                          onTap: () => _react(m, e),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: p.raised,
                              borderRadius: BorderRadius.circular(Radii.pill),
                            ),
                            child: Text(e),
                          ),
                        ),
                      ),
                  ],
                ),
              // The reply's own toolbar, under it, as in a chat app.
              Transform.translate(
                offset: const Offset(-12, -6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ToolButton(
                      icon: Ic.copyRounded,
                      tooltip: 'Copy',
                      done: Ic.checkRounded,
                      onTap: () => Clipboard.setData(ClipboardData(text: m.content)),
                    ),
                    _ToolButton(
                      icon: reactions.contains('👍') ? Ic.thumbUpAltRounded : Ic.thumbUpAltOutlined,
                      tooltip: 'Good response',
                      onTap: () => _react(m, '👍'),
                    ),
                    _ToolButton(
                      icon: reactions.contains('👎')
                          ? Ic.thumbDownAltRounded
                          : Ic.thumbDownAltOutlined,
                      tooltip: 'Bad response',
                      onTap: () => _react(m, '👎'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      case 'approval':
        return ApprovalCard(
          botId: bot.id,
          message: m,
          live: convo.pending.contains(m.pendingId),
          onDecided: convo.poke,
        );
      case 'credentials':
        return CredentialCard(
          botId: bot.id,
          botName: bot.name,
          message: m,
          live: convo.asking.contains(m.credentialRequestId),
          onDone: convo.poke,
        );
      case 'error':
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.surface,
            border: Border.all(color: p.lineStrong),
            borderRadius: BorderRadius.circular(Radii.md),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Icon(Ic.errorOutline, size: 19, color: p.text),
              Expanded(
                child: Text(
                  m.content,
                  style: TextStyle(color: p.text, fontSize: 13.5, height: 1.4),
                ),
              ),
              // Retry with one press instead of typing "continue" (F1).
              if (m.payload['resume'] is Map && m.payload['resolved'] == null)
                _ResumeButton(botId: bot.id, message: m, onDone: convo.poke),
            ],
          ),
        );
      default:
        if (m.content.isEmpty) return const SizedBox.shrink();
        // A voice chat ended: its turns are the messages above; this frames them.
        if (m.payload['voice_call'] is Map) {
          return Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: p.surface,
                border: Border.all(color: p.line),
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(Ic.graphicEq, size: 17, color: p.textDim),
                  Flexible(
                    child: Text(m.content, style: TextStyle(color: p.textDim, fontSize: 13.5)),
                  ),
                ],
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            m.content,
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 13.5),
          ),
        );
    }
  }
}

/// One of a reply's toolbar icons: small and faint, a 40-point target, and — for
/// copy — a tick for a moment so the tap visibly landed.
class _ToolButton extends StatefulWidget {
  const _ToolButton({required this.icon, required this.tooltip, required this.onTap, this.done});
  final IconData icon;
  final IconData? done;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<_ToolButton> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Pressable(
      scale: 0.85,
      child: IconButton(
        tooltip: widget.tooltip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 40, height: 40),
        padding: EdgeInsets.zero,
        iconSize: 17,
        color: p.textFaint,
        onPressed: () {
          HapticFeedback.selectionClick();
          widget.onTap();
          if (widget.done == null) return;
          setState(() => _done = true);
          Future<void>.delayed(const Duration(milliseconds: 1500), () {
            if (mounted) setState(() => _done = false);
          });
        },
        icon: AnimatedSwitcher(
          duration: Motion.fast,
          transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
          child: Icon(_done ? widget.done : widget.icon, key: ValueKey(_done)),
        ),
      ),
    );
  }
}

/// A message another bot sent this one — a question, a task handed over, or its
/// answer — on the bots' side, under that bot's small face and name.
class _FromBot extends StatelessWidget {
  const _FromBot({required this.message, required this.bot, required this.conversation});
  final BotMessage message;
  final Bot bot;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = message;
    final roster = Roster.of(SessionScope.of(context).api);
    return ListenableBuilder(
      listenable: roster,
      builder: (context, _) {
        final other = roster.find(id: m.fromBotId, name: m.fromBotName);
        final what = m.payload['handoff'] == true
            ? 'handed this over'
            : m.payload['in_reply_to'] != null
            ? 'replied'
            : 'wrote';
        // Tapped, the whole conversation between the two bots opens.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            tap();
            showThread(context, conversation, bot, botId: m.fromBotId, botName: m.fromBotName);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Row(
                spacing: 8,
                children: [
                  TalkFace(bot: other, size: 22),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: other?.name ?? m.fromBotName,
                            style: TextStyle(color: p.textDim, fontWeight: FontWeight.w600),
                          ),
                          TextSpan(text: ' $what'),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textFaint, fontSize: 13.5),
                    ),
                  ),
                  Icon(Ic.chevronRightRounded, size: 17, color: p.textFaint),
                ],
              ),
              Padding(padding: const EdgeInsets.only(left: 30), child: BotText(m.content)),
            ],
          ),
        );
      },
    );
  }
}

/// Continue or Retry on a message that ended a turn; gone once used.
class _ResumeButton extends StatefulWidget {
  const _ResumeButton({required this.botId, required this.message, required this.onDone});
  final String botId;
  final BotMessage message;
  final VoidCallback onDone;

  @override
  State<_ResumeButton> createState() => _ResumeButtonState();
}

class _ResumeButtonState extends State<_ResumeButton> {
  bool _done = false;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    if (_done) return const SizedBox.shrink();
    final kind = (widget.message.payload['resume'] as Map)['kind'];
    return TextButton(
      onPressed: _busy
          ? null
          : () async {
              setState(() => _busy = true);
              try {
                await SessionScope.read(context).api.resume(widget.botId, widget.message.id);
                if (mounted) setState(() => _done = true);
                widget.onDone();
              } on ApiError {
                if (mounted) setState(() => _busy = false);
              }
            },
      child: Text(kind == 'budget' || kind == 'blocked' ? 'Continue' : 'Retry'),
    );
  }
}
