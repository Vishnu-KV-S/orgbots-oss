import 'dart:async';

import 'package:flutter/widgets.dart';

import 'api.dart';

/// One bot's transcript, kept current by polling with a cursor — the web app's
/// contract: `seq` only grows, so each poll asks for what follows the last row it
/// has. Fast while the bot works, slow when idle, and paused while the app is in the
/// background so a pocketed phone does not keep the radio awake.
///
/// It follows the person's current chat with the bot — starting over when that changes,
/// here or on another device — or, with [conversationId], one conversation for good.
class Conversation extends ChangeNotifier with WidgetsBindingObserver {
  Conversation(this.api, this.botId, {this.conversationId}) {
    WidgetsBinding.instance.addObserver(this);
    unawaited(_tick());
  }

  static const _fast = Duration(seconds: 1);
  static const _slow = Duration(seconds: 3);

  final Api api;
  final String botId;
  final String? conversationId;

  /// The conversation on screen, as the server last said.
  String? shown;

  final List<BotMessage> messages = [];
  Set<String> pending = {};
  Set<String> asking = {};
  bool working = false;
  bool loaded = false;

  /// Every card the bot waits on, in any conversation (its work for another agent too).
  List<PendingCard> cards = const [];

  /// The person's messages waiting behind a turn for another agent.
  List<String> queued = const [];

  /// The agent whose request the bot is working on now.
  String? workingFor;

  /// The reply the bot is writing right now, as it grows; null when it is not writing
  /// one. Followed over `Api.draftStream` while the bot works, as the web app does.
  String? draft;

  /// Replies that took a draft's place on screen: drawn where the draft was, at once,
  /// not risen in as a new message — the words were already there.
  final Set<String> landed = {};
  String? error;

  int _cursor = 0;
  Timer? _timer;
  StreamSubscription<Json>? _draft;
  Timer? _letGo;
  bool _inflight = false;
  bool _active = true;
  bool _disposed = false;

  int get waiting => pending.length + asking.length;

  /// Fetch now, outside the timer — after sending, so the message appears at once.
  void poke() {
    _timer?.cancel();
    unawaited(_tick());
  }

  /// Start over, after a new chat or an earlier one was opened.
  void restart() {
    messages.clear();
    _cursor = 0;
    shown = null;
    loaded = false;
    notifyListeners();
    poke();
  }

  Future<void> _tick() async {
    if (_inflight || !_active || _disposed) return;
    _inflight = true;
    var next = _slow;
    try {
      final page = await api.fetchMessages(botId, _cursor, conversation: conversationId);
      if (_disposed) return;
      if (shown != null && page.conversationId != null && page.conversationId != shown) {
        // The current chat changed elsewhere: read the new one from its start, now.
        messages.clear();
        _cursor = 0;
        shown = page.conversationId;
        loaded = false;
        next = Duration.zero;
        notifyListeners();
        return;
      }
      shown ??= page.conversationId;
      if (page.messages.isNotEmpty) {
        _cursor = page.messages.last.seq;
        final seen = {for (final m in messages) m.id};
        final fresh = page.messages.where((m) => !seen.contains(m.id)).toList();
        messages.addAll(fresh);
        // The reply has landed: it takes the draft's place, where the draft was.
        final replies = fresh.where((m) => m.role == 'bot');
        if (draft != null && replies.isNotEmpty) {
          landed.add(replies.last.id);
          draft = null;
          _letGo?.cancel();
        }
      }
      pending = page.pending;
      asking = page.asking;
      working = page.working;
      cards = page.cards;
      queued = page.queued;
      workingFor = page.workingFor;
      _follow(working);
      error = null;
      loaded = true;
      next = page.working ? _fast : _slow;
      notifyListeners();
    } on ApiError catch (e) {
      if (_disposed) return;
      error = e.message;
      notifyListeners();
    } finally {
      _inflight = false;
      if (!_disposed && _active) {
        _timer?.cancel();
        _timer = Timer(next, () => unawaited(_tick()));
      }
    }
  }

  /// Follow the reply as it is written while the bot works; stop when it does not.
  void _follow(bool on) {
    if (on && _active && _draft == null) {
      _draft = api
          .draftStream(botId)
          .listen(
            (event) {
              final text = event['text'] is String ? event['text'] as String : '';
              if (text.isNotEmpty) {
                _letGo?.cancel();
                draft = text;
                notifyListeners();
              } else if (draft != null) {
                // The draft went away: the message has landed — fetch it now. The draft
                // stays on screen until the message is here to take its place, so
                // nothing blinks between them; if none comes (the bot moved on to other
                // work), it goes after a moment.
                poke();
                _letGo?.cancel();
                _letGo = Timer(const Duration(milliseconds: 2500), () {
                  if (_disposed || draft == null) return;
                  draft = null;
                  notifyListeners();
                });
              }
            },
            onDone: () => _draft = null,
            onError: (Object _) => _draft = null,
            cancelOnError: true,
          );
    } else if (!on && _draft != null) {
      unawaited(_draft!.cancel());
      _draft = null;
      if (draft != null && (_letGo == null || !_letGo!.isActive)) {
        _letGo = Timer(const Duration(milliseconds: 2500), () {
          if (_disposed || draft == null) return;
          draft = null;
          notifyListeners();
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final now = state == AppLifecycleState.resumed;
    if (now == _active) return;
    _active = now;
    _timer?.cancel();
    if (now) {
      unawaited(_tick());
    } else {
      // A pocketed phone holds no stream open.
      unawaited(_draft?.cancel());
      _draft = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_draft?.cancel());
    _letGo?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Consecutive activity rows fold into one "worked" block, as on the web; a turn
/// with another bot — asking a helper, messaging a bot, making one — keeps its question
/// and answer together, and turns with bots back to back share one line of their faces.
sealed class Item {
  const Item(this.id);
  final String id;
}

class MessageItem extends Item {
  MessageItem(this.message) : super(message.id);
  final BotMessage message;
}

class WorkItem extends Item {
  WorkItem(super.id, this.steps);
  final List<BotMessage> steps;

  /// When the work began: the end of what came before it — your message, or a
  /// helper's answer. Each step is logged as it finishes, so a step took from the one
  /// before it to its own time.
  DateTime? startedAt;

  /// When what followed the block began: the end of its last step. Null while it is
  /// the last thing in the conversation.
  DateTime? endedAt;
}

/// Turns with other bots, back to back.
class TalksItem extends Item {
  TalksItem(TalkItem first) : talks = [first], super(first.id);
  final List<TalkItem> talks;

  bool get open => talks.any((t) => t.open);
}

/// One turn with another bot: what was asked, and what came back.
class TalkItem {
  TalkItem(this.ask);

  String get id => ask.id;

  /// `ask_bot`, `message_bot`, `create_bot` — or a `bot_answer` with no ask before it.
  final BotMessage ask;

  /// The helper's answer, or the note that it could not take the task.
  BotMessage? answer;

  String get kind => ask.actionType;
  String get botName => ask.action['bot'] is String ? ask.action['bot'] as String : '';
  String get botId {
    for (final k in ['helper_id', 'recipient_id', 'bot_id']) {
      final v = ask.payload[k] ?? answer?.payload[k];
      if (v is String && v.isNotEmpty) return v;
    }
    return '';
  }

  /// Still waiting on the helper: asked, accepted, and not yet answered.
  bool get open => kind == 'ask_bot' && ask.ok != false && answer == null;
}

const talkActions = {'ask_bot', 'message_bot', 'create_bot', 'bot_answer'};

List<Item> group(List<BotMessage> messages) {
  final items = <Item>[];
  for (final m in messages) {
    if (m.role == 'activity' && talkActions.contains(m.actionType)) {
      // An answer — or a refusal, which comes as a failed ask — closes the open ask
      // to the same bot.
      final closes = m.actionType == 'bot_answer' || (m.actionType == 'ask_bot' && m.ok == false);
      final asked = closes
          ? items.reversed
                .whereType<TalksItem>()
                .expand((g) => g.talks.reversed)
                .where((t) => t.open && t.botName.toLowerCase() == _bot(m).toLowerCase())
                .firstOrNull
          : null;
      final last = items.isEmpty ? null : items.last;
      if (asked != null) {
        asked.answer = m;
      } else if (last is TalksItem) {
        last.talks.add(TalkItem(m));
      } else {
        items.add(TalksItem(TalkItem(m)));
      }
    } else if (m.role == 'activity') {
      final last = items.isEmpty ? null : items.last;
      if (last is WorkItem) {
        last.steps.add(m);
      } else {
        items.add(WorkItem(m.id, [m]));
      }
    } else {
      items.add(MessageItem(m));
    }
  }
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item is! WorkItem) continue;
    if (i > 0) item.startedAt = _endOf(items[i - 1]);
    if (i < items.length - 1) item.endedAt = _startOf(items[i + 1]);
  }
  return items;
}

String _bot(BotMessage m) => m.action['bot'] is String ? m.action['bot'] as String : '';

DateTime _startOf(Item item) => switch (item) {
  MessageItem(:final message) => message.createdAt,
  WorkItem(:final steps) => steps.first.createdAt,
  TalksItem(:final talks) => talks.first.ask.createdAt,
};

DateTime _endOf(Item item) => switch (item) {
  MessageItem(:final message) => message.createdAt,
  WorkItem(:final steps) => steps.last.createdAt,
  TalksItem(:final talks) => (talks.last.answer ?? talks.last.ask).createdAt,
};
