import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../api.dart';
import '../appearance.dart';
import '../bot3d/bot_view.dart';
import '../conversation.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';

/// The phone's own speech, recognition and synthesis both, as the web uses the
/// browser's: nothing goes through the server but the words. Behind an interface so
/// the call can be tested without a microphone.
abstract class Speech {
  /// Get ready to listen and speak. An error to show, or null when ready.
  Future<String?> start({required ValueChanged<String> onError, required VoidCallback onEnd});

  /// One listening session; [onWords] hears partial results, then the final one.
  /// It ends by itself on silence, and [start]'s `onEnd` is told.
  Future<void> listen(void Function(String words, bool isFinal) onWords);
  Future<void> stopListening();

  /// Completes when [text] has been spoken, or was stopped.
  Future<void> speak(String text, {Voice? voice});
  Future<void> stopSpeaking();
  Future<List<Voice>> voices();
  void dispose();
}

/// One of the phone's voices; [id] is what the phone knows it by.
typedef Voice = ({String id, String name, String locale});

/// The phone's own: `speech_to_text` listens, and the app's `orgbots/speech` channel
/// (`AppDelegate.swift`, `MainActivity.kt`) speaks.
class PhoneSpeech implements Speech {
  final _stt = SpeechToText();
  static const _tts = MethodChannel('orgbots/speech');

  @override
  Future<String?> start({
    required ValueChanged<String> onError,
    required VoidCallback onEnd,
  }) async {
    bool ok;
    try {
      ok = await _stt.initialize(
        onError: (e) {
          // No match and a timeout are silence, not failures: listening just restarts.
          if (e.permanent && e.errorMsg.contains('permission')) {
            onError('Microphone access was refused. Allow it in Settings to talk.');
          }
        },
        onStatus: (status) {
          if (status == SpeechToText.doneStatus || status == SpeechToText.notListeningStatus) {
            onEnd();
          }
        },
      );
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      return 'This phone can’t listen right now: speech recognition is off or the microphone was refused.';
    }
    return null;
  }

  @override
  Future<void> listen(void Function(String words, bool isFinal) onWords) async {
    if (_stt.isListening) return;
    await _stt.listen(
      onResult: (r) => onWords(r.recognizedWords, r.finalResult),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        listenMode: ListenMode.dictation,
        listenFor: const Duration(minutes: 1),
        pauseFor: const Duration(seconds: 3),
        localeId: _localeId,
      ),
    );
  }

  static String get _localeId =>
      PlatformDispatcher.instance.locale.toLanguageTag().replaceAll('-', '_');

  @override
  Future<void> stopListening() => _stt.stop();

  @override
  Future<void> speak(String text, {Voice? voice}) async {
    try {
      // Answers once the words have been said, or cut short.
      await _tts.invokeMethod<void>('speak', {'text': text, 'voice': voice?.id});
    } catch (_) {
      // A reply that cannot be read aloud is still in the conversation.
    }
  }

  @override
  Future<void> stopSpeaking() async {
    try {
      await _tts.invokeMethod<void>('stop');
    } catch (_) {}
  }

  @override
  Future<List<Voice>> voices() async {
    try {
      final all = await _tts.invokeMethod<List<Object?>>('voices');
      final language = PlatformDispatcher.instance.locale.languageCode.toLowerCase();
      return [
        for (final v in all ?? const [])
          if (v is Map &&
              v['id'] is String &&
              v['name'] is String &&
              v['locale'] is String &&
              (v['locale'] as String).toLowerCase().startsWith(language))
            (id: v['id'] as String, name: v['name'] as String, locale: v['locale'] as String),
      ]..sort((a, b) => a.name.compareTo(b.name));
    } catch (_) {
      return const [];
    }
  }

  @override
  void dispose() {
    unawaited(_stt.cancel().catchError((_) {}));
    unawaited(stopSpeaking());
  }
}

/// Text as it should be read aloud: no markdown, no URLs read letter by letter.
String forSpeech(String text) => text
    .replaceAll(RegExp(r'```[\s\S]*?```'), ' (code) ')
    .replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
    .replaceAll(RegExp(r'https?://\S+'), ' (a link) ')
    .replaceAll(RegExp(r'[*_#>|]+'), ' ')
    .replaceAll(RegExp(r'^\s*[-•]\s+', multiLine: true), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

enum _Phase { listening, waiting, speaking, paused }

/// The voice picked in this session, kept for the next call.
Voice? _chosenVoice;

/// A voice chat with one bot, as on the web. What the person says becomes a message
/// (marked as spoken, so the bot answers in a few spoken sentences) and each new reply
/// is read aloud. Unlike a desktop browser, a phone's recognizer has no echo
/// cancellation: left listening, it would hear the bot through the speaker and cut it
/// off. So the microphone rests while the bot speaks, and a tap interrupts it. Hanging up leaves a card
/// in the conversation; every turn of the call is already there as a message.
///
/// It uses the open conversation's own [Conversation], so nothing polls twice.
class VoiceCallScreen extends StatefulWidget {
  const VoiceCallScreen({super.key, required this.bot, required this.conversation, this.speech});
  final Bot bot;
  final Conversation conversation;

  /// The phone's own speech when null.
  final Speech? speech;

  @override
  State<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends State<VoiceCallScreen> {
  late final Speech _speech = widget.speech ?? PhoneSpeech();
  final _started = DateTime.now();
  _Phase _phase = _Phase.listening;
  String _heard = '';
  int _turns = 0;
  String? _error;
  List<Voice> _voices = const [];
  bool _ready = false;
  bool _ended = false;
  Timer? _restart;

  /// Replies up to this one were there before the call; null until the conversation
  /// has loaded, so a transcript arriving late is not read out.
  int? _spokenUpTo;
  bool _speakingQueue = false;
  final _toSpeak = <BotMessage>[];

  Conversation get _convo => widget.conversation;
  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    _convo.addListener(_changed);
    if (_convo.loaded) _spokenUpTo = _lastSeq;
    unawaited(_begin());
  }

  int get _lastSeq => _convo.messages.isEmpty ? 0 : _convo.messages.last.seq;

  Future<void> _begin() async {
    final error = await _speech.start(
      onError: (e) {
        if (mounted) setState(() => _error = e);
      },
      onEnd: _listenAgain,
    );
    if (!mounted || _ended) return;
    if (error != null) return setState(() => _error = error);
    _ready = true;
    unawaited(_listen());
    final voices = await _speech.voices();
    if (mounted) setState(() => _voices = voices);
  }

  Future<void> _listen() async {
    if (!_ready || _ended || _phase == _Phase.paused || _phase == _Phase.speaking) return;
    try {
      await _speech.listen(_heardWords);
    } catch (_) {
      _listenAgain();
    }
  }

  /// A listening session ends on silence; another starts while the call is on.
  void _listenAgain() {
    if (_ended || !mounted) return;
    _restart?.cancel();
    _restart = Timer(const Duration(milliseconds: 300), () => unawaited(_listen()));
  }

  void _heardWords(String words, bool isFinal) {
    if (_ended || !mounted || _phase == _Phase.paused) return;
    final text = words.trim();
    // While it speaks, what the microphone hears is most likely the bot itself.
    if (text.isEmpty || _phase == _Phase.speaking) return;
    if (!isFinal) return setState(() => _heard = text);
    setState(() {
      _heard = '';
      _phase = _Phase.waiting;
      _turns++;
    });
    unawaited(_send(text));
  }

  Future<void> _send(String text) async {
    try {
      final sent = await _api.sendMessage(widget.bot.id, text, const [], voice: true);
      if (!sent.admitted && mounted) {
        setState(() {
          _error = sent.refusalReason ?? '${widget.bot.name} can’t take that right now.';
          _phase = _Phase.listening;
        });
      }
      _convo.poke();
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _phase = _Phase.listening;
        });
      }
    }
  }

  /// Speaking: each bot reply that arrives during the call, in order.
  void _changed() {
    if (!mounted || _ended) return;
    if (_spokenUpTo == null) {
      if (_convo.loaded) _spokenUpTo = _lastSeq;
      return setState(() {});
    }
    final fresh = [
      for (final m in _convo.messages)
        if (m.seq > _spokenUpTo! && m.role == 'bot') m,
    ];
    if (fresh.isEmpty) {
      // Back to listening once the run is over — not on a poll that lands before it
      // started, while the person's own words are still the last thing said.
      final last = _convo.messages.isEmpty ? null : _convo.messages.last;
      if (!_convo.working && _phase == _Phase.waiting && last?.role != 'user') {
        _phase = _Phase.listening;
      }
      return setState(() {});
    }
    _spokenUpTo = fresh.last.seq;
    if (_phase == _Phase.paused) return setState(() {});
    setState(() {
      _phase = _Phase.speaking;
      _heard = '';
    });
    _restart?.cancel();
    unawaited(_speech.stopListening());
    unawaited(_speakAll(fresh));
  }

  Future<void> _speakAll(List<BotMessage> replies) async {
    _toSpeak.addAll(replies);
    // A queue already running reads these too, before it goes back to listening.
    if (_speakingQueue) return;
    _speakingQueue = true;
    while (_toSpeak.isNotEmpty && !_ended && _phase == _Phase.speaking) {
      final text = forSpeech(_toSpeak.removeAt(0).content);
      if (text.isNotEmpty) await _speech.speak(text, voice: _chosenVoice);
    }
    // Cut short: what was left is in the conversation, not read later.
    _toSpeak.clear();
    _speakingQueue = false;
    if (mounted && !_ended && _phase == _Phase.speaking) {
      setState(() => _phase = _Phase.listening);
      unawaited(_listen());
    }
  }

  /// Cut the bot short and listen: the phone's version of talking over it.
  void _interrupt() {
    if (_phase != _Phase.speaking) return;
    unawaited(_speech.stopSpeaking());
    setState(() => _phase = _Phase.listening);
    unawaited(_listen());
  }

  void _togglePause() {
    if (_phase == _Phase.paused) {
      setState(() => _phase = _Phase.listening);
      unawaited(_listen());
    } else {
      unawaited(_speech.stopSpeaking());
      unawaited(_speech.stopListening());
      setState(() {
        _phase = _Phase.paused;
        _heard = '';
      });
    }
  }

  Future<void> _pickVoice() async {
    final p = Palette.of(context);
    final picked = await showGlassSheet<Voice?>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: const Text('Default voice'),
                trailing: _chosenVoice == null ? Icon(Ic.check, color: p.text) : null,
                onTap: () => Navigator.pop(context, (id: '', name: '', locale: '')),
              ),
              for (final v in _voices)
                ListTile(
                  title: Text(v.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(v.locale, style: TextStyle(color: p.textFaint, fontSize: 13)),
                  trailing: _chosenVoice == v ? Icon(Ic.check, color: p.text) : null,
                  onTap: () => Navigator.pop(context, v),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _chosenVoice = picked.id.isEmpty ? null : picked);
  }

  Future<void> _hangUp() async {
    if (_ended) return;
    _ended = true;
    _restart?.cancel();
    unawaited(_speech.stopSpeaking());
    unawaited(_speech.stopListening());
    final seconds = DateTime.now().difference(_started).inSeconds;
    try {
      await _api.recordVoiceCall(widget.bot.id, seconds, _turns);
    } on ApiError {
      // The call happened; the card is a nicety.
    }
    _convo.poke();
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _ended = true;
    _restart?.cancel();
    _convo.removeListener(_changed);
    _speech.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final bot = widget.bot;
    final working = _convo.working;
    final mood = switch (_phase) {
      _Phase.speaking => 'speaking',
      _Phase.listening => 'listening',
      _Phase.paused => 'idle',
      _Phase.waiting =>
        working
            ? moodOfConversation(_convo.messages, working: true, waiting: _convo.waiting)
            : 'thinking',
    };
    final status = switch (_phase) {
      _Phase.listening => _heard.isNotEmpty ? _heard : 'Listening…',
      _Phase.waiting => working ? '${bot.name} is working…' : 'Thinking…',
      _Phase.speaking => '${bot.name} is speaking',
      _Phase.paused => 'Muted',
    };

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_hangUp());
      },
      child: Scaffold(
        body: SafeArea(
          child: Readable(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
              child: Column(
                children: [
                  Text(
                    'Voice chat with ${bot.name}',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => Center(
                        child: Bot3D(
                          botId: bot.id,
                          appearance: bot.appearance,
                          mood: mood,
                          size: (box.biggest.shortestSide * 0.9).clamp(80.0, 280.0),
                          interactive: true,
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    liveRegion: true,
                    child: AnimatedSwitcher(
                      duration: Motion.base,
                      child: Shimmer(
                        key: ValueKey(_phase),
                        active: _phase == _Phase.waiting,
                        child: Text(
                          status,
                          textAlign: TextAlign.center,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _phase == _Phase.listening && _heard.isNotEmpty
                                ? p.text
                                : p.textDim,
                            fontSize: 17,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    GestureDetector(
                      onTap: () => setState(() => _error = null),
                      child: Notice(_error!),
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (_phase == _Phase.speaking) ...[
                    PillButton(
                      label: 'Interrupt',
                      icon: Ic.frontHandOutlined,
                      kind: ButtonKind.secondary,
                      onPressed: _interrupt,
                    ),
                    const SizedBox(height: 10),
                  ] else if (_voices.isNotEmpty) ...[
                    PillButton(
                      label: _chosenVoice?.name ?? 'Default voice',
                      icon: Ic.recordVoiceOverOutlined,
                      kind: ButtonKind.ghost,
                      onPressed: _pickVoice,
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    spacing: 10,
                    children: [
                      Expanded(
                        child: PillButton(
                          label: _phase == _Phase.paused ? 'Unmute' : 'Mute',
                          icon: _phase == _Phase.paused ? Ic.mic : Ic.micOff,
                          kind: ButtonKind.secondary,
                          onPressed: _error != null && !_ready ? null : _togglePause,
                        ),
                      ),
                      Expanded(
                        child: PillButton(
                          label: 'Hang up',
                          icon: Ic.callEnd,
                          kind: ButtonKind.danger,
                          onPressed: _hangUp,
                        ),
                      ),
                    ],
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
