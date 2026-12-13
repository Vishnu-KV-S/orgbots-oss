import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/bot_view.dart';
import '../bot3d/snapshots.dart';
import '../conversation.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/composer.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/message_view.dart';
import '../widgets/model_picker.dart';
import '../widgets/motion.dart';
import '../widgets/rich_text.dart';
import 'bot_details.dart';
import 'live_screen.dart';
import 'voice_call.dart';

/// Talking to one bot. Its robot head sits in the header and acts out what it is doing —
/// browsing, typing, thinking, waiting on you — exactly as on the web. Replies read
/// full-width, your messages sit in bubbles, steps fold into a live "Working" line,
/// and anything the bot needs from you appears as a card in the conversation.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.bot,
    this.onMenu,
    this.bottomInset = 0,
    this.conversationId,
  });
  final Bot bot;

  /// One conversation to read — the bot's inner one, with other agents — rather than
  /// the person's current chat. Read only: nobody writes in it but agents.
  final String? conversationId;

  bool get readOnly => conversationId != null;

  /// In the app's frame (the main chat, a tab): opens the drawer instead of going back.
  final VoidCallback? onMenu;

  /// Room left under the composer for what floats below it (the tab bar).
  final double bottomInset;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver, KeyboardWatch {
  late Bot _bot = widget.bot;

  /// The organisation's models, for the composer's chip; empty until read, or when the
  /// server has none to offer (then there's no chip).
  List<AiModel> _models = const [];
  ModelChoice get _choice => (modelId: _bot.modelId, effort: _bot.effort);
  late final Conversation _convo;
  final _draft = TextEditingController();
  final _scroll = ScrollController();

  /// When your sent message was pinned: its room glides open for a moment after, and
  /// from then on follows exactly what is under it.
  DateTime? _pinnedAt;
  String? _sendError;
  int _seen = -1;
  bool _awayFromLatest = false;

  /// The height of what floats over the conversation's foot — the composer and
  /// anything above it — so the newest message can scroll clear of it.
  double _foot = 80;

  /// What was on screen when the conversation first loaded arrives without motion;
  /// everything after rises in, once — not again each time it scrolls back into view.
  Set<String>? _initial;
  final _arrived = <String>{};

  bool _animates(String id) =>
      !(_initial?.contains(id) ?? true) && !_convo.landed.contains(id) && _arrived.add(id);

  /// Your message just sent, held at the top of the screen while the answer comes in
  /// under it, as ChatGPT's and Claude's are: the room under it glides open as you
  /// send, and fills as the bot works. Your messages before the send, to tell it apart.
  String? _pin;
  Set<String>? _pinAfter;

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    final api = SessionScope.read(context).api;
    _convo = Conversation(api, widget.bot.id, conversationId: widget.conversationId)
      ..addListener(_changed);
    unawaited(
      ModelCatalog.load(api).then((c) {
        if (mounted) setState(() => _models = c.models);
      }, onError: (_) {}),
    );
    _scroll.addListener(() {
      // The list is reversed: offset 0 is the newest message.
      final away = _scroll.offset > 400;
      if (away != _awayFromLatest) setState(() => _awayFromLatest = away);
    });
    unawaited(
      api
          .getBot(widget.bot.id)
          .then((b) => mounted ? setState(() => _bot = b) : null, onError: (_) {}),
    );
  }

  void _changed() {
    // Reading the conversation is reading it: clear the unread dot as messages land.
    if (_convo.loaded && _convo.messages.length != _seen) {
      _seen = _convo.messages.length;
      unawaited(_api.markRead(_bot.id).catchError((_) {}));
    }
    if (_convo.loaded) _initial ??= {for (final i in group(_convo.messages)) i.id};
    final before = _pinAfter;
    if (before != null) {
      final sent = _convo.messages
          .where((m) => m.role == 'user' && m.fromBotName.isEmpty && !before.contains(m.id))
          .lastOrNull;
      if (sent != null) {
        _pin = sent.id;
        _pinnedAt = DateTime.now();
        _pinAfter = null;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _convo
      ..removeListener(_changed)
      ..dispose();
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<bool> _send(String text, List<Attachment> attachments) async {
    setState(() => _sendError = null);
    try {
      _pinAfter = {
        for (final m in _convo.messages)
          if (m.role == 'user') m.id,
      };
      final sent = await _api.sendMessage(_bot.id, text, [for (final a in attachments) a.id]);
      if (!sent.admitted && sent.refusalReason != null) {
        setState(() => _sendError = sent.refusalReason);
      }
      _convo.poke();
      _toLatest();
      return true;
    } on ApiError catch (e) {
      setState(() => _sendError = e.message);
      return false;
    }
  }

  Future<void> _stop() async {
    try {
      await _api.stopBot(_bot.id);
      _convo.poke();
    } on ApiError catch (e) {
      setState(() => _sendError = e.message);
    }
  }

  Future<void> _details() async {
    tap();
    final mood = moodOfConversation(
      _convo.messages,
      working: _convo.working,
      waiting: _convo.waiting,
    );
    await openDetails(context, _bot, mood);
    if (!mounted) return;
    try {
      final b = await _api.getBot(_bot.id);
      if (mounted) setState(() => _bot = b);
    } on ApiError {
      // The bot may have been deleted; the details screen already went home.
    }
  }

  /// The bot's history: a new chat, its chats with the person to go back to, and —
  /// apart from them — what other agents said to it, to read.
  Future<void> _history() async {
    tap();
    ChatHistory history;
    try {
      history = await _api.conversations(_bot.id);
    } on ApiError catch (e) {
      setState(() => _sendError = e.message);
      return;
    }
    if (!mounted) return;
    final threads = history.threads;
    final choice = await showActions<String>(
      context,
      title: 'Chats with ${_bot.name}',
      actions: [
        const SheetAction('new', 'New chat', Ic.newChat),
        for (final c in history.chats)
          SheetAction(
            c.id,
            '${c.title} · ${timeAgo(c.updatedAt)}',
            c.current ? Ic.check : Ic.chatBubbleOutline,
          ),
        // One thread per agent it works with, by name, instead of one "Between agents".
        for (final t in threads)
          SheetAction('peer:${t.id}', '${t.title} · ${t.messages} messages', Ic.bots),
      ],
    );
    if (choice == null || !mounted) return;
    try {
      if (choice.startsWith('peer:')) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(bot: _bot, conversationId: choice.substring(5)),
          ),
        );
        return;
      }
      if (choice == 'new') {
        await _api.newConversation(_bot.id);
      } else if (!history.chats.any((c) => c.id == choice && c.current)) {
        await _api.openConversation(_bot.id, choice);
      } else {
        return;
      }
      _initial = null;
      _pin = null;
      _draft.clear();
      _convo.restart();
    } on ApiError catch (e) {
      setState(() => _sendError = e.message);
    }
  }

  void _voice() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => VoiceCallScreen(bot: _bot, conversation: _convo),
    ),
  );

  void _toLatest() {
    if (!_scroll.hasClients) return;
    if (Motion.reduced(context)) {
      _scroll.jumpTo(0);
    } else {
      unawaited(_scroll.animateTo(0, duration: Motion.slow, curve: Motion.ease));
    }
  }

  Future<void> _chooseModel() async {
    final picked = await showModelPicker(context, models: _models, current: _choice);
    if (picked == null || picked == _choice || !mounted) return;
    final before = _bot;
    setState(() => _bot = _bot.copyWith(model: picked));
    try {
      await SessionScope.read(context).api
          .chooseModel(_bot.id, modelId: picked.modelId, effort: picked.effort);
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _bot = before);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final convo = _convo;
    final items = group(convo.messages);
    final waiting = convo.waiting > 0;
    final mood = moodOfConversation(convo.messages, working: convo.working, waiting: convo.waiting);
    final status = waiting
        ? 'Needs you'
        : convo.working
        ? (convo.workingFor != null ? 'Working for ${convo.workingFor}' : 'Working…')
        : (_bot.statusLine ?? (_bot.label.isNotEmpty ? _bot.label : 'Online'));
    final empty = convo.loaded && items.isEmpty;
    // The dots — or, while the bot writes its reply, the reply as it grows.
    // Not under a reply that has just taken the draft's place: the bot is only
    // finishing up, and dots popping back under its answer read as a flicker.
    final last = items.isEmpty ? null : items.last;
    final justLanded = last is MessageItem && convo.landed.contains(last.id);
    final thinking =
        convo.draft != null ||
        (convo.working && !waiting && !justLanded && (last == null || last is! WorkItem));

    final top = headerTop(context) + 56;

    // The header floats over the conversation's faded top edge: back (or the menu),
    // the bot's live head and name — which open who it is — and its voice and screen.
    final header = HeaderGlass(
      child: Row(
        children: [
          if (widget.onMenu != null)
            GlassButton(icon: Ic.menu, tooltip: 'Menu', onPressed: widget.onMenu)
          else
            GlassButton(
              icon: Ic.arrowBack,
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          Expanded(
            // A header keeps its height at the largest text sizes, as iOS's own bars
            // do: its text grows only so far.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: Center(
                child: Semantics(
                  button: true,
                  label: 'About ${_bot.name}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.lg),
                    onTap: _details,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // The recorded head, moving as the live one does: a live one is a
                          // web view, and one on screen makes iOS compose every frame
                          // of the chat the slow way.
                          BotAvatar(
                            botId: _bot.id,
                            appearance: _bot.appearance,
                            mood: mood,
                            size: 40,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _bot.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: p.text,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                AnimatedSwitcher(
                                  duration: Motion.base,
                                  child: Shimmer(
                                    key: ValueKey(status),
                                    active: convo.working && !waiting,
                                    child: Text(
                                      status,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: waiting ? p.text : p.textFaint,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!widget.readOnly)
            GlassButton(icon: Ic.history, tooltip: 'Chats and history', onPressed: _history),
          GlassButton(
            icon: Ic.desktopWindowsOutlined,
            tooltip: 'Watch ${_bot.name}’s screen',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LiveScreen(botId: _bot.id, botName: _bot.name),
              ),
            ),
          ),
        ],
      ),
    );
    // The room left for the tab bar, which the shell shrinks as the keyboard covers it.
    final under = widget.bottomInset;
    final pinAt = _pin == null ? -1 : items.indexWhere((x) => x.id == _pin);

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Readable(
        child: Stack(
          children: [
            // The conversation goes out of focus under the header and the composer.
            Positioned.fill(
              child: SoftEdges(
                topClear: headerTop(context),
                topFade: 54,
                bottomClear: under + _foot,
                bottomFade: 0,
                child: !convo.loaded
                    ? Center(
                        child: convo.error != null
                            ? Padding(
                                padding: const EdgeInsets.all(24),
                                child: Notice(convo.error!),
                              )
                            : const CircularProgressIndicator.adaptive(),
                      )
                    : empty
                    ? _Welcome(bot: _bot, mood: mood, top: top, bottom: _foot + under)
                    : LayoutBuilder(
                        builder: (context, box) {
                          Widget itemView(int index) {
                            final item = items[index];
                            return RiseIn(
                              key: ValueKey(item.id),
                              enabled: _animates(item.id),
                              child: ItemView(
                                item: item,
                                bot: _bot,
                                live: index == items.length - 1 && convo.working,
                                conversation: convo,
                              ),
                            );
                          }

                          final tail = thinking
                              ? RiseIn(
                                  key: const ValueKey('thinking'),
                                  child: convo.draft == null
                                      ? const _Thinking()
                                      : _Draft(text: convo.draft!),
                                )
                              : null;
                          // Your sent message held at the top, the answer coming in
                          // under it: it and everything after it are one block at
                          // least as tall as the list's view, laid out together. The
                          // room under them is worked out in the same layout as the
                          // reply that fills it — never from last frame's heights — so
                          // the reply growing a line never jolts the chat.
                          final pinned = pinAt >= 0;
                          final older = pinned ? pinAt : items.length;
                          final view = box.maxHeight - (top + 16) - (_foot + under + 16);
                          return ListView.separated(
                            controller: _scroll,
                            reverse: true,
                            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: EdgeInsets.fromLTRB(18, top + 16, 18, _foot + under + 16),
                            itemCount: pinned ? older + 1 : items.length + (tail == null ? 0 : 1),
                            separatorBuilder: (_, _) => const SizedBox(height: 18),
                            itemBuilder: (context, i) {
                              if (pinned) {
                                if (i > 0) return itemView(older - i);
                                // It glides open once, as you send; from then on it is
                                // exactly the view — the reply growing, the keyboard
                                // sliding — so your message stays still at the top.
                                final opening =
                                    _pinnedAt != null &&
                                    DateTime.now().difference(_pinnedAt!) <
                                        const Duration(milliseconds: 420);
                                return TweenAnimationBuilder<double>(
                                  key: ValueKey('room:$_pin'),
                                  tween: Tween(begin: 0, end: math.max(0.0, view)),
                                  duration: Motion.reduced(context) || !opening
                                      ? Duration.zero
                                      : const Duration(milliseconds: 380),
                                  curve: Curves.easeOutCubic,
                                  builder: (_, h, child) => ConstrainedBox(
                                    constraints: BoxConstraints(minHeight: h),
                                    child: child,
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    mainAxisSize: MainAxisSize.min,
                                    spacing: 18,
                                    children: [
                                      for (var k = pinAt; k < items.length; k++) itemView(k),
                                      ?tail,
                                    ],
                                  ),
                                );
                              }
                              if (tail != null) {
                                if (i == 0) return tail;
                                i -= 1;
                              }
                              return itemView(items.length - 1 - i);
                            },
                          );
                        },
                      ),
              ),
            ),
            Positioned(left: 10, right: 10, top: headerTop(context), height: 54, child: header),
            // The conversation stays on screen when the server stops answering; this
            // says so, under the header, and goes away by itself on the next answer.
            Positioned(
              left: 0,
              right: 0,
              top: top + 8,
              child: Center(
                child: AnimatedSwitcher(
                  duration: Motion.base,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position: Tween(begin: const Offset(0, -0.4), end: Offset.zero).animate(a),
                      child: child,
                    ),
                  ),
                  child: convo.loaded && convo.error != null
                      ? Padding(
                          key: const ValueKey('offline'),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Glass(
                            refract: false,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 10,
                              children: [
                                SizedBox.square(
                                  dimension: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.5,
                                    color: p.textDim,
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    'Can’t reach the server — reconnecting…',
                                    style: TextStyle(color: p.textDim, fontSize: 13),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
            // The foot: whatever floats over the newest messages, glass all of it.
            Positioned(
              left: 0,
              right: 0,
              bottom: under,
              child: MeasureHeight(
                onChange: (h) => setState(() => _foot = h),
                child: SafeArea(
                  top: false,
                  bottom: under == 0,
                  minimum: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        // "Scroll to latest": floats up once you have scrolled well
                        // back, sinks away when you return.
                        IgnorePointer(
                          ignoring: !_awayFromLatest,
                          child: AnimatedSlide(
                            offset: _awayFromLatest ? Offset.zero : const Offset(0, 0.5),
                            duration: Motion.base,
                            curve: Motion.ease,
                            child: AnimatedOpacity(
                              opacity: _awayFromLatest ? 1 : 0,
                              duration: Motion.base,
                              child: GlassButton(
                                icon: Ic.arrowDownwardRounded,
                                tooltip: 'Scroll to latest',
                                size: 40,
                                onPressed: _toLatest,
                              ),
                            ),
                          ),
                        ),
                        if (_sendError != null)
                          GestureDetector(
                            onTap: () => setState(() => _sendError = null),
                            child: Notice(_sendError!),
                          ),
                        if (empty)
                          SizedBox(
                            height: 48,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              clipBehavior: Clip.none,
                              children: [
                                for (final (i, (title, text))
                                    in (_bot.kind == 'main'
                                            ? mainStarters
                                            : [
                                                for (final d in _bot.duties.take(3)) (d, '$d: '),
                                                ...starters,
                                              ])
                                        .take(5)
                                        .indexed)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: RiseIn(
                                      delay: Duration(milliseconds: 60 * i),
                                      child: Pressable(
                                        scale: 0.95,
                                        child: GestureDetector(
                                          onTap: () {
                                            tap();
                                            _draft
                                              ..text = text
                                              ..selection = TextSelection.collapsed(
                                                offset: text.length,
                                              );
                                          },
                                          child: Glass(
                                            refract: false,
                                            padding: const EdgeInsets.symmetric(horizontal: 16),
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(minHeight: 48),
                                              child: Center(
                                                widthFactor: 1,
                                                child: Text(
                                                  title,
                                                  style: TextStyle(
                                                    color: p.text,
                                                    fontSize: 14.5,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        // Cards from the bot's other conversations (its work for another
                        // agent) — or, in a thread, its own — answerable here (D2).
                        for (final card in convo.cards.where((c) => widget.readOnly || !c.here))
                          _ElsewhereCard(
                            card: card,
                            botName: _bot.name,
                            onDecide: (decision) async {
                              try {
                                await _api.decide(_bot.id, card.id, decision);
                                convo.poke();
                              } on ApiError catch (e) {
                                setState(() => _sendError = e.message);
                              }
                            },
                          ),
                        if (!widget.readOnly && convo.queued.isNotEmpty)
                          _QueuedBanner(
                            text:
                                '${_bot.name} is finishing a task for '
                                '${convo.workingFor ?? 'another agent'}. Your message is next.',
                            onInterrupt: () async {
                              try {
                                await _api.interrupt(_bot.id);
                                convo.poke();
                              } on ApiError catch (e) {
                                setState(() => _sendError = e.message);
                              }
                            },
                          ),
                        if (widget.readOnly)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                            child: Text(
                              '${_bot.name}\'s thread with another agent. Only agents write '
                              'here; you can still answer its cards.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.textFaint, fontSize: 13.5),
                            ),
                          )
                        else
                          Composer(
                            controller: _draft,
                            botId: _bot.id,
                            botName: _bot.name,
                            working: convo.working,
                            onSend: _send,
                            onStop: _stop,
                            onVoice: _voice,
                            hint: _bot.kind == 'main' ? 'Ask about anything you run' : null,
                            model: _models.isEmpty ? null : describeChoice(_models, _choice),
                            onModel: _models.isEmpty ? null : _chooseModel,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A card the bot asked for in another conversation, answerable from here.
class _ElsewhereCard extends StatelessWidget {
  const _ElsewhereCard({required this.card, required this.botName, required this.onDecide});
  final PendingCard card;
  final String botName;
  final Future<void> Function(String decision) onDecide;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final approval = card.kind == 'approval';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        refract: false,
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (card.origin != null)
                    Text(card.origin!, style: TextStyle(color: p.textFaint, fontSize: 12)),
                  Text(
                    approval ? '$botName needs your approval' : '$botName needs you to sign in',
                    style: TextStyle(color: p.text, fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            if (approval) ...[
              TextButton(onPressed: () => onDecide('deny'), child: const Text('Deny')),
              FilledButton(onPressed: () => onDecide('once'), child: const Text('Approve')),
            ],
          ],
        ),
      ),
    );
  }
}

/// The person's message is waiting for a turn the bot is doing for another agent.
class _QueuedBanner extends StatelessWidget {
  const _QueuedBanner({required this.text, required this.onInterrupt});
  final String text;
  final VoidCallback onInterrupt;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        refract: false,
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: TextStyle(color: p.text, fontSize: 13.5)),
            ),
            TextButton(onPressed: onInterrupt, child: const Text('Stop it and answer me')),
          ],
        ),
      ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.bot, required this.mood, required this.top, required this.bottom});
  final Bot bot;
  final String mood;

  /// What the glass covers above and below.
  final double top;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final main = bot.kind == 'main';
    final lead = main
        ? 'I know every project, agent and file you run.'
        : (bot.mission.isNotEmpty ? bot.mission : bot.description);
    // Centred in the room between the header and the composer, as Claude's is.
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(32, top, 32, bottom + 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (box.maxHeight - top - bottom - 16).clamp(0, double.infinity),
          ),
          child: Center(
            child: RiseIn(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Bot3D(
                    botId: bot.id,
                    appearance: bot.appearance,
                    mood: mood,
                    size: 150,
                    interactive: true,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    main ? 'What shall we work on?' : 'What can I do for you?',
                    textAlign: TextAlign.center,
                    style: display(p, size: 34),
                  ),
                  if (lead.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      lead,
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textFaint, fontSize: 15.5, height: 1.45),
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

/// The reply as the bot writes it, growing in place of the dots, until the message
/// itself arrives and takes its place.
class _Draft extends StatelessWidget {
  const _Draft({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(liveRegion: true, child: StreamingText(text));
  }
}

class _Thinking extends StatelessWidget {
  const _Thinking();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      liveRegion: true,
      label: 'Thinking',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          spacing: 10,
          children: [
            const ThinkingDots(),
            Shimmer(
              child: Text('Thinking', style: TextStyle(color: p.textFaint, fontSize: 14.5)),
            ),
          ],
        ),
      ),
    );
  }
}
