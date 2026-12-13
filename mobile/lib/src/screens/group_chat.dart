import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../bot3d/snapshots.dart';
import '../session.dart';
import '../text.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';
import '../widgets/rich_text.dart';
import 'chat.dart';
import 'new_group.dart';

/// The reactions a message can take, as on the web.
const reactions = ['👍', '👎', '❤️', '🎉', '✅', '👀', '😂', '🙏'];

/// A group's transcript, polled with a cursor like a bot's ([Conversation]): fast
/// while any member works, slow otherwise, paused in the background.
class GroupConversation extends ChangeNotifier with WidgetsBindingObserver {
  GroupConversation(this.api, this.groupId) {
    WidgetsBinding.instance.addObserver(this);
    unawaited(_tick());
  }

  static const _fast = Duration(milliseconds: 1200);
  static const _slow = Duration(seconds: 3);

  final Api api;
  final String groupId;

  final List<GroupMessage> messages = [];
  Set<String> working = {};
  bool loaded = false;
  String? error;

  int _cursor = 0;
  Timer? _timer;
  bool _inflight = false;
  bool _active = true;
  bool _disposed = false;

  List<GroupMessage> get main => [
    for (final m in messages)
      if (m.threadRoot == null) m,
  ];

  List<GroupMessage> replies(String root) => [
    for (final m in messages)
      if (m.threadRoot == root) m,
  ];

  void poke() {
    _timer?.cancel();
    unawaited(_tick());
  }

  Future<void> _tick() async {
    if (_inflight || !_active || _disposed) return;
    _inflight = true;
    var next = _slow;
    try {
      final page = await api.groupMessages(groupId, _cursor);
      if (_disposed) return;
      if (page.messages.isNotEmpty) {
        _cursor = page.messages.last.seq;
        final seen = {for (final m in messages) m.id};
        messages.addAll(page.messages.where((m) => !seen.contains(m.id)));
      }
      working = page.working;
      error = null;
      loaded = true;
      next = working.isEmpty ? _slow : _fast;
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final now = state == AppLifecycleState.resumed;
    if (now == _active) return;
    _active = now;
    _timer?.cancel();
    if (now) unawaited(_tick());
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// A group chat: the person and two to six bots. `@Name` gives a bot the request,
/// `@everyone` gives it to all of them, and a message naming nobody goes to the lead.
/// The members' heads sit in the header and think while they work; replies hang off
/// a message in a thread.
class GroupChatScreen extends StatefulWidget {
  const GroupChatScreen({super.key, required this.group, required this.bots});
  final Group group;

  /// Every bot, for the members' looks and to open one's own chat.
  final List<Bot> bots;

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  /// The height of the composer floating over the conversation's foot.
  double _foot = 80;

  late final GroupConversation _convo;
  final _reacted = <String, List<String>>{};
  int _seen = -1;
  String? _sendError;

  Api get _api => SessionScope.read(context).api;
  late Group _group = widget.group;

  Bot _botFor(String id, String name) =>
      widget.bots.where((b) => b.id == id).firstOrNull ?? Bot.fromJson({'id': id, 'name': name});

  @override
  void initState() {
    super.initState();
    _convo = GroupConversation(SessionScope.read(context).api, widget.group.id)
      ..addListener(_changed);
  }

  void _changed() {
    if (_convo.loaded && _convo.messages.length != _seen) {
      _seen = _convo.messages.length;
      unawaited(_api.markGroupRead(_group.id).catchError((_) {}));
    }
    setState(() {});
  }

  @override
  void dispose() {
    _convo
      ..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  Future<bool> _post(String text, String? threadRoot) async {
    setState(() => _sendError = null);
    try {
      await _api.postToGroup(_group.id, text, threadRoot: threadRoot);
      _convo.poke();
      return true;
    } on ApiError catch (e) {
      if (mounted) setState(() => _sendError = e.message);
      return false;
    }
  }

  Future<void> _react(GroupMessage m, String emoji) async {
    final mine = _reacted[m.id] ?? m.reactions;
    try {
      final result = await _api.reactInGroup(_group.id, m.id, emoji, !mine.contains(emoji));
      if (mounted) setState(() => _reacted[m.id] = result);
    } on ApiError {
      // A reaction that did not save just does not show.
    }
  }

  void _menu(GroupMessage m, {required bool inThread}) {
    HapticFeedback.mediumImpact();
    showGlassSheet<void>(
      context: context,
      builder: (sheet) {
        final p = Palette.of(sheet);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in reactions)
                    Semantics(
                      button: true,
                      label: 'React $e',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(Radii.pill),
                        onTap: () {
                          Navigator.pop(sheet);
                          _react(m, e);
                        },
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
                          child: Text(e, style: const TextStyle(fontSize: 24)),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (!inThread)
                ListTile(
                  leading: const Icon(Ic.replyRounded),
                  title: const Text('Reply in thread'),
                  onTap: () {
                    Navigator.pop(sheet);
                    _thread(m);
                  },
                ),
              ListTile(
                leading: const Icon(Ic.copyRounded),
                title: const Text('Copy text'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: m.content));
                  Navigator.pop(sheet);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  void _thread(GroupMessage root) {
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(sheet).height * 0.8,
          child: ListenableBuilder(
            listenable: _convo,
            builder: (context, _) {
              final p = Palette.of(context);
              final replies = _convo.replies(root.id);
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: [
                        Icon(Ic.replyRounded, size: 18, color: p.textFaint),
                        const SizedBox(width: 8),
                        Text(
                          'Thread',
                          style: TextStyle(
                            color: p.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                      children: [
                        _row(root, inThread: true),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            replies.isEmpty
                                ? 'No replies yet'
                                : '${replies.length} ${replies.length == 1 ? 'reply' : 'replies'}',
                            style: TextStyle(color: p.textFaint, fontSize: 13),
                          ),
                        ),
                        for (final r in replies)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: _row(r, inThread: true),
                          ),
                      ],
                    ),
                  ),
                  SafeArea(
                    top: false,
                    minimum: const EdgeInsets.only(bottom: 10),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                      child: GroupComposer(
                        members: _group.members,
                        hint: 'Reply in thread',
                        onSend: (text) => _post(text, root.id),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _editMembers() async {
    final saved = await Navigator.of(context).push<Group>(
      MaterialPageRoute(
        builder: (_) => NewGroupScreen(bots: widget.bots, group: _group),
      ),
    );
    if (saved != null && mounted) setState(() => _group = saved);
  }

  void _membersSheet() {
    showGlassSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        final p = Palette.of(sheet);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    _group.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                for (final m in _group.members)
                  ListTile(
                    leading: BotAvatar(
                      botId: m.id,
                      appearance: _botFor(m.id, m.name).appearance,
                      mood: _convo.working.contains(m.id) ? 'thinking' : 'idle',
                      working: _convo.working.contains(m.id),
                      size: 40,
                    ),
                    title: Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        if (m.id == _group.leadBotId) 'Lead',
                        if (_convo.working.contains(m.id)) 'Working…',
                        if (m.label.isNotEmpty) m.label,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textFaint),
                    ),
                    trailing: Icon(Ic.chevronRight, color: p.textFaint),
                    onTap: () {
                      Navigator.pop(sheet);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => ChatScreen(bot: _botFor(m.id, m.name)),
                        ),
                      );
                    },
                  ),
                ListTile(
                  leading: Icon(Ic.groupAddOutlined, color: p.text),
                  title: const Text('Edit members'),
                  subtitle: Text(
                    'Add or remove agents, or change the lead',
                    style: TextStyle(color: p.textFaint),
                  ),
                  onTap: () {
                    Navigator.pop(sheet);
                    _editMembers();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(GroupMessage m, {bool inThread = false}) {
    final p = Palette.of(context);
    final mine = _reacted[m.id] ?? m.reactions;
    if (m.authorKind == 'system') {
      return Center(
        child: Text(
          m.content,
          textAlign: TextAlign.center,
          style: TextStyle(color: p.textFaint, fontSize: 13),
        ),
      );
    }
    final count = inThread ? 0 : _convo.replies(m.id).length;
    final reactionRow = mine.isEmpty
        ? null
        : Wrap(
            spacing: 6,
            children: [
              for (final e in mine)
                Semantics(
                  button: true,
                  label: 'Remove reaction $e',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.pill),
                    onTap: () => _react(m, e),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                      alignment: Alignment.center,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: p.raised,
                          borderRadius: BorderRadius.circular(Radii.pill),
                        ),
                        child: Text(e, style: const TextStyle(fontSize: 15)),
                      ),
                    ),
                  ),
                ),
            ],
          );
    final threadLink = count == 0
        ? null
        : TextButton.icon(
            onPressed: () => _thread(m),
            style: TextButton.styleFrom(
              foregroundColor: p.textDim,
              padding: EdgeInsets.zero,
              minimumSize: const Size(48, 48),
            ),
            icon: const Icon(Ic.forumOutlined, size: 16),
            label: Text('$count ${count == 1 ? 'reply' : 'replies'}'),
          );

    if (m.authorKind == 'person') {
      return GestureDetector(
        onLongPress: () => _menu(m, inThread: inThread),
        child: Padding(
          padding: const EdgeInsets.only(left: 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: p.bubble,
                  borderRadius: BorderRadius.circular(Radii.lg),
                ),
                child: Text(m.content, style: TextStyle(color: p.text, fontSize: 16, height: 1.4)),
              ),
              ?reactionRow,
              ?threadLink,
            ],
          ),
        ),
      );
    }

    final bot = _botFor(m.authorBotId ?? '', m.authorName);
    return GestureDetector(
      onLongPress: () => _menu(m, inThread: inThread),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          BotAvatar(
            botId: bot.id,
            appearance: bot.appearance,
            mood: _convo.working.contains(bot.id) ? 'thinking' : 'idle',
            size: 32,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Flexible(
                      child: Text(
                        m.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(timeAgo(m.createdAt), style: TextStyle(color: p.textFaint, fontSize: 12)),
                  ],
                ),
                BotText(m.content),
                ?reactionRow,
                ?threadLink,
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final convo = _convo;
    final items = convo.main;
    final working = [
      for (final m in _group.members)
        if (convo.working.contains(m.id)) m.name,
    ];
    final status = working.isEmpty
        ? '${_group.members.length} agents'
        : working.length == 1
        ? '${working.first} is working…'
        : '${working.length} are working…';
    final heads = _group.members.take(3).toList();
    final top = headerTop(context) + 64;

    return Scaffold(
      // The conversation runs under the glass header and the floating composer.
      extendBodyBehindAppBar: true,
      // Raised into the slack beside the Dynamic Island, as every header is.
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(64),
        child: Transform.translate(
          offset: Offset(0, headerTop(context) - MediaQuery.paddingOf(context).top),
          child: AppBar(
            titleSpacing: 0,
            toolbarHeight: 64,
            backgroundColor: Colors.transparent,
            title: Semantics(
              button: true,
              label: 'Members of ${_group.name}',
              child: InkWell(
                borderRadius: BorderRadius.circular(Radii.md),
                onTap: _membersSheet,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // The members' live heads, overlapping, each thinking while it works.
                      SizedBox(
                        width: 36 + (heads.length - 1) * 22.0,
                        height: 40,
                        child: Stack(
                          children: [
                            for (final (i, m) in heads.indexed)
                              Positioned(
                                left: i * 22.0,
                                top: 2,
                                // Recorded heads: live ones are web views, which make
                                // iOS compose every frame the slow way.
                                child: BotAvatar(
                                  botId: m.id,
                                  appearance: _botFor(m.id, m.name).appearance,
                                  mood: convo.working.contains(m.id) ? 'thinking' : 'idle',
                                  size: 36,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: ExcludeSemantics(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _group.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Shimmer(
                                active: working.isNotEmpty,
                                child: Text(
                                  status,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: p.textFaint, fontSize: 12),
                                ),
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
            actions: [
              IconButton(
                tooltip: 'Members',
                icon: const Icon(Ic.groupOutlined),
                onPressed: _membersSheet,
              ),
            ],
          ),
        ),
      ),
      body: Readable(
        child: Stack(
          children: [
            // The conversation goes out of focus under the header and the composer.
            Positioned.fill(
              child: SoftEdges(
                // Under the whole header, not just the status bar: its title spans the
                // width, and text half in focus behind it collides with it.
                topClear: headerTop(context) + 48,
                topFade: 32,
                bottomClear: _foot,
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
                    : items.isEmpty
                    ? SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(32, top + 32, 32, _foot + 32),
                        child: Text(
                          'Ask the whole group, or name who owns it: @${_group.members.firstOrNull?.name ?? 'Name'}, @everyone. A message that names nobody goes to the lead.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.textDim, fontSize: 15.5, height: 1.45),
                        ),
                      )
                    : ListView.separated(
                        reverse: true,
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(18, top + 16, 18, _foot + 16),
                        itemCount: items.length + (working.isEmpty ? 0 : 1),
                        separatorBuilder: (_, _) => const SizedBox(height: 18),
                        itemBuilder: (context, i) {
                          if (working.isNotEmpty && i == 0) {
                            return Semantics(
                              liveRegion: true,
                              child: Row(
                                spacing: 10,
                                children: [
                                  const ThinkingDots(),
                                  Flexible(
                                    child: Shimmer(
                                      child: Text(
                                        status,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: p.textFaint, fontSize: 14.5),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }
                          final m = items[items.length - 1 - (i - (working.isEmpty ? 0 : 1))];
                          return KeyedSubtree(key: ValueKey(m.id), child: _row(m));
                        },
                      ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MeasureHeight(
                onChange: (h) => setState(() => _foot = h),
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        if (_sendError != null)
                          GestureDetector(
                            onTap: () => setState(() => _sendError = null),
                            child: Notice(_sendError!),
                          ),
                        GroupComposer(
                          members: _group.members,
                          hint: 'Message · @ to name an agent',
                          onSend: (text) => _post(text, null),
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

/// A message box that offers the members by name after an `@`.
class GroupComposer extends StatefulWidget {
  const GroupComposer({super.key, required this.members, required this.hint, required this.onSend});
  final List<GroupMember> members;
  final String hint;

  /// True when it was sent, so the box can clear.
  final Future<bool> Function(String text) onSend;

  @override
  State<GroupComposer> createState() => _GroupComposerState();
}

class _GroupComposerState extends State<GroupComposer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  static final _mention = RegExp(r'(^|\s)@([\w-]*)$');
  ({String query, int at})? _typing;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(_changed);
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    final caret = _text.selection.baseOffset < 0 ? _text.text.length : _text.selection.baseOffset;
    final match = _mention.firstMatch(_text.text.substring(0, caret));
    final next = match == null ? null : (query: match[2]!, at: match.start + match[1]!.length);
    if (next != _typing) setState(() => _typing = next);
  }

  List<String> get _options {
    final t = _typing;
    if (t == null) return const [];
    final q = t.query.toLowerCase();
    return [
      for (final name in [...widget.members.map((m) => m.name), 'everyone'])
        if (name.toLowerCase().startsWith(q)) name,
    ];
  }

  void _pick(String name) {
    final t = _typing!;
    final text = _text.text;
    final before = '${text.substring(0, t.at)}@$name ';
    _text.value = TextEditingValue(
      text: before + text.substring(t.at + 1 + t.query.length),
      selection: TextSelection.collapsed(offset: before.length),
    );
    _focus.requestFocus();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _busy) return;
    tap();
    setState(() => _busy = true);
    final sent = await widget.onSend(text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (sent) _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final options = _options;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (options.isNotEmpty)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final name in options)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      label: Text('@$name'),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      onPressed: () => _pick(name),
                    ),
                  ),
              ],
            ),
          ),
        // A capsule of glass: the field, and the send button inside its end.
        Glass(
          refract: false,
          radius: 26,
          padding: const EdgeInsets.all(3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  // Return sends and puts the keyboard away; long messages still wrap.
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) {
                    _focus.unfocus();
                    _send();
                  },
                  style: TextStyle(color: p.text, fontSize: 16, height: 1.4),
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.fromLTRB(15, 14, 8, 14),
                    constraints: const BoxConstraints(minHeight: 48),
                    hintText: widget.hint,
                    hintMaxLines: 1,
                    hintStyle: TextStyle(color: p.textFaint, fontSize: 16),
                  ),
                ),
              ),
              Pressable(
                scale: 0.88,
                child: Material(
                  color: p.accent,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: 'Send',
                    color: p.onAccent,
                    onPressed: _send,
                    icon: _busy
                        ? SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: p.onAccent),
                          )
                        : Icon(Ic.arrowUpwardRounded, color: p.onAccent),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
