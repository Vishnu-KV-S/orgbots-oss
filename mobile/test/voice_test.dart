import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orgbots/src/api.dart';
import 'package:orgbots/src/conversation.dart';
import 'package:orgbots/src/screens/voice_call.dart';
import 'package:orgbots/src/session.dart';

import 'layout_test.dart' show checkLayouts;
import 'support.dart';

/// Speech with no microphone: the test says what the person said, and hears what the
/// bot would have spoken.
class FakeSpeech implements Speech {
  void Function(String words, bool isFinal)? heard;
  final spoken = <String>[];
  int stops = 0;
  Completer<void>? _speaking;

  void say(String words, {bool done = true}) => heard!(words, done);

  @override
  Future<String?> start({
    required ValueChanged<String> onError,
    required VoidCallback onEnd,
  }) async => null;

  @override
  Future<void> listen(void Function(String words, bool isFinal) onWords) async => heard = onWords;

  int listenStops = 0;

  @override
  Future<void> stopListening() async => listenStops++;

  @override
  Future<void> speak(String text, {Voice? voice}) {
    spoken.add(text);
    return (_speaking = Completer<void>()).future;
  }

  /// The words being spoken come to an end.
  void finishSpeaking() => _speaking?.complete();

  @override
  Future<void> stopSpeaking() async {
    stops++;
    if (!(_speaking?.isCompleted ?? true)) _speaking!.complete();
  }

  @override
  Future<List<Voice>> voices() async => [
    (id: 'com.apple.voice.Samantha', name: 'Samantha', locale: 'en-US'),
  ];

  @override
  void dispose() {}
}

/// The call over a conversation of its own, as the chat would hand it one; opened
/// from a first screen so hanging up has somewhere to go back to.
class _Call extends StatefulWidget {
  const _Call(this.speech, {this.pushed = false});
  final Speech speech;
  final bool pushed;

  @override
  State<_Call> createState() => _CallState();
}

class _CallState extends State<_Call> {
  final _bot = Bot.fromJson(bots.first);
  late final _convo = Conversation(SessionScope.read(context).api, _bot.id);

  @override
  void dispose() {
    _convo.dispose();
    super.dispose();
  }

  Widget get _screen => VoiceCallScreen(bot: _bot, conversation: _convo, speech: widget.speech);

  @override
  Widget build(BuildContext context) => !widget.pushed
      ? _screen
      : Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _screen)),
              child: const Text('Call'),
            ),
          ),
        );
}

void main() {
  testWidgets('what you say is sent as a spoken message', (tester) async {
    final speech = FakeSpeech();
    final (_, server) = await pump(tester, _Call(speech));
    await settle(tester);
    speech.say('find me a cheaper', done: false);
    await tester.pump();
    expect(find.text('find me a cheaper'), findsOneWidget);
    // The server puts the message in the conversation as it takes it.
    final said = message(21, 'user', 'find me a cheaper copy', {'voice': true});
    transcript.add(said);
    addTearDown(() => transcript.remove(said));
    speech.say('find me a cheaper copy');
    await tester.pump(const Duration(milliseconds: 100));
    final sent = server.writes.firstWhere((w) => w.$2 == '/bots/b1/messages');
    expect((sent.$3! as Map)['text'], 'find me a cheaper copy');
    expect((sent.$3! as Map)['voice'], true);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Thinking…'), findsOneWidget);
  });

  testWidgets('a new reply is read aloud with the microphone resting, and a tap interrupts it', (
    tester,
  ) async {
    final speech = FakeSpeech();
    await pump(tester, _Call(speech));
    await settle(tester);
    // What was there before the call is not read out.
    expect(speech.spoken, isEmpty);

    final reply = message(20, 'bot', 'The **cheapest** is £18, see https://books.example/x');
    transcript.add(reply);
    addTearDown(() => transcript.remove(reply));
    await tester.pump(const Duration(seconds: 4));
    expect(speech.spoken, ['The cheapest is £18, see (a link)']);
    expect(find.text('Price Tracker is speaking'), findsOneWidget);
    expect(speech.listenStops, greaterThan(0), reason: 'the microphone rests while it speaks');

    // Its own voice through the speaker is not the person talking.
    speech.say('the cheapest is', done: false);
    await tester.pump();
    expect(speech.stops, 0);

    await tester.tap(find.text('Interrupt'));
    await tester.pump();
    expect(speech.stops, 1);
    expect(find.text('Listening…'), findsOneWidget);
  });

  testWidgets('a reply that arrives while another is read is read next', (tester) async {
    final speech = FakeSpeech();
    await pump(tester, _Call(speech));
    await settle(tester);
    final first = message(20, 'bot', 'The cheapest is £18.');
    transcript.add(first);
    addTearDown(() => transcript.remove(first));
    await tester.pump(const Duration(seconds: 4));
    final second = message(21, 'bot', 'It ships tomorrow.');
    transcript.add(second);
    addTearDown(() => transcript.remove(second));
    await tester.pump(const Duration(seconds: 4));
    expect(speech.spoken, ['The cheapest is £18.'], reason: 'one at a time');

    speech.finishSpeaking();
    await tester.pump();
    expect(speech.spoken, ['The cheapest is £18.', 'It ships tomorrow.']);
    expect(find.text('Price Tracker is speaking'), findsOneWidget);
    speech.finishSpeaking();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Listening…'), findsOneWidget);
  });

  testWidgets('hanging up records the call and goes back', (tester) async {
    final speech = FakeSpeech();
    final (_, server) = await pump(tester, _Call(speech, pushed: true));
    await tester.tap(find.text('Call'));
    await settle(tester);
    speech.say('hello');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Hang up'));
    await settle(tester);
    await settle(tester);
    final card = server.writes.firstWhere((w) => w.$2 == '/bots/b1/voice-calls');
    expect((card.$3! as Map)['turns'], 1);
    expect(find.byType(VoiceCallScreen), findsNothing);
  });

  testWidgets('muting stops listening for words', (tester) async {
    final speech = FakeSpeech();
    final (_, server) = await pump(tester, _Call(speech));
    await settle(tester);
    await tester.tap(find.text('Mute'));
    await tester.pump();
    speech.say('this is not for the bot');
    await tester.pump(const Duration(milliseconds: 100));
    expect(server.writes.where((w) => w.$2 == '/bots/b1/messages'), isEmpty);
    expect(find.text('Unmute'), findsOneWidget);
  });

  test('replies are read without markdown or URLs', () {
    expect(
      forSpeech('# Done\n- **one** `two`\n[three](https://x.y) https://z.w'),
      'Done one two three (a link)',
    );
  });

  checkLayouts({'voice call': () => _Call(FakeSpeech())});
}
