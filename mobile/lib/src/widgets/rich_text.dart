import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme.dart';

final _inline = RegExp(r'''(https?://[^\s<>()]+[^\s<>().,;:!?'"]|`[^`\n]+`|\*\*[^*\n]+\*\*)''');
final _bullet = RegExp(r'^\s*([-*•]|\d+\.)\s+(.*)$');
final _heading = RegExp(r'^#{1,4}\s+(.*)$');

/// A bot's reply, rendered as text. Replies carry what bots read off web pages, so they
/// are untrusted: the few things a reply uses — links, `code`, **bold**, bullet and
/// numbered lines, headings — become styled text and everything else stays text.
class BotText extends StatefulWidget {
  const BotText(this.text, {super.key, this.fresh = 0, this.freshness});
  final String text;

  /// Of [text], how many characters at the end are still arriving: each is drawn as
  /// [freshness] says — given its distance from the end, how far it has come in, 0 (just
  /// now: clear, soft) to 1 (settled). A reply being written fades in this way.
  final int fresh;
  final double Function(int fromEnd)? freshness;

  @override
  State<BotText> createState() => _BotTextState();
}

class _BotTextState extends State<BotText> {
  final _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  /// Where [_spans] is in [BotText.text]: the offset of the line it is given.
  int _at = 0;

  /// How a word ending at `index` of the text is painted while it arrives, or null
  /// once it has: it comes in faint inside a soft glow of itself, and the glow melts
  /// into the sharp word. (A blur filter on the glyphs would be softer still, but iOS
  /// draws thin letters under one as nothing at all.)
  TextStyle? _arriving(int index, Palette p) {
    final f = widget.freshness;
    final fromEnd = widget.text.length - 1 - index;
    if (f == null || fromEnd >= widget.fresh) return null;
    final t = Curves.easeOut.transform(f(fromEnd).clamp(0.0, 1.0));
    if (t >= 1) return null;
    return TextStyle(
      color: p.text.withValues(alpha: 0.15 + 0.85 * t),
      shadows: [
        Shadow(
          color: p.text.withValues(alpha: 0.55 * (1 - t)),
          blurRadius: 7 * (1 - t),
        ),
      ],
    );
  }

  static final _word = RegExp(r'\S+\s*|\s+');

  /// Plain text from `start` in the line: what has settled as it is, what is arriving a
  /// word at a time — whole words, so the letters inside one keep their spacing, and a
  /// word only half arrived is all of it still arriving.
  void _plain(List<InlineSpan> out, String text, int start, Palette p) {
    final from = _at + start;
    var settled = widget.fresh == 0 ? text.length : widget.text.length - widget.fresh - from;
    if (settled >= text.length) {
      out.add(TextSpan(text: text));
      return;
    }
    if (settled < 0) settled = 0;
    // Back to the start of the word the arriving part begins in.
    while (settled > 0 && text[settled - 1].trim().isNotEmpty) {
      settled--;
    }
    if (settled > 0) out.add(TextSpan(text: text.substring(0, settled)));
    for (final m in _word.allMatches(text, settled)) {
      out.add(TextSpan(text: m[0], style: _arriving(from + m.end - 1, p)));
    }
  }

  List<InlineSpan> _spansAt(String line, int at, Palette p) {
    _at = at;
    return _spans(line, p);
  }

  List<InlineSpan> _spans(String line, Palette p) {
    final out = <InlineSpan>[];
    var last = 0;
    for (final match in _inline.allMatches(line)) {
      if (match.start > last) {
        _plain(out, line.substring(last, match.start), last, p);
      }
      final token = match[0]!;
      // Bold, code and links arrive as the words round them do, not bright among them.
      final arriving = _arriving(_at + match.end - 1, p);
      if (token.startsWith('`')) {
        out.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 14,
              backgroundColor: p.raised,
            ).merge(arriving),
          ),
        );
      } else if (token.startsWith('**')) {
        out.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: const TextStyle(fontWeight: FontWeight.w700).merge(arriving),
          ),
        );
      } else {
        final recognizer = TapGestureRecognizer()
          ..onTap = () => launchUrl(Uri.parse(token), mode: LaunchMode.externalApplication);
        _recognizers.add(recognizer);
        out.add(
          TextSpan(
            text: token,
            recognizer: recognizer,
            style: const TextStyle(decoration: TextDecoration.underline).merge(arriving),
          ),
        );
      }
      last = match.end;
    }
    if (last < line.length) _plain(out, line.substring(last), last, p);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    final p = Palette.of(context);
    final base = TextStyle(color: p.text, fontSize: 16.5, height: 1.55, letterSpacing: -0.2);
    final blocks = <Widget>[];
    final paragraph = <(String, int)>[];

    void flush() {
      if (paragraph.isEmpty) return;
      final lines = List.of(paragraph);
      paragraph.clear();
      blocks.add(
        Text.rich(
          TextSpan(
            style: base,
            children: [
              for (var i = 0; i < lines.length; i++) ...[
                ..._spansAt(lines[i].$1, lines[i].$2, p),
                if (i < lines.length - 1) const TextSpan(text: '\n'),
              ],
            ],
          ),
        ),
      );
    }

    var offset = 0;
    for (final line in widget.text.split('\n')) {
      final at = offset;
      offset += line.length + 1;
      final bullet = _bullet.firstMatch(line);
      final heading = _heading.firstMatch(line);
      if (bullet != null) {
        flush();
        final marker = RegExp(r'\d').hasMatch(bullet[1]!) ? bullet[1]! : '•';
        blocks.add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 22, child: Text(marker, style: base)),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    style: base,
                    children: _spansAt(bullet[2]!, at + line.length - bullet[2]!.length, p),
                  ),
                ),
              ),
            ],
          ),
        );
      } else if (heading != null) {
        flush();
        blocks.add(
          Text.rich(
            TextSpan(
              style: base.copyWith(fontWeight: FontWeight.w700, fontSize: 17),
              children: _spansAt(heading[1]!, at + line.length - heading[1]!.length, p),
            ),
          ),
        );
      } else if (line.trim().isEmpty) {
        flush();
      } else {
        paragraph.add((line, at));
      }
    }
    flush();
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: blocks),
    );
  }
}

/// A reply as the bot writes it, the way ChatGPT's reads: the text flows on at an even
/// pace — faster when it falls behind what has arrived, so it never lags far — and each
/// new character comes in clear and soft and settles sharp over a third of a second.
/// The server sends the draft in bursts a few times a second; this is what makes them
/// read as writing rather than as jumps. With reduce motion on it is the text, as is.
class StreamingText extends StatefulWidget {
  const StreamingText(this.text, {super.key});
  final String text;

  @override
  State<StreamingText> createState() => _StreamingTextState();
}

class _StreamingTextState extends State<StreamingText> with SingleTickerProviderStateMixin {
  static const _settle = Duration(milliseconds: 320);
  static const _minRate = 55.0; // characters a second, at the least
  static const _catchUp = 4.0; // of the backlog, a second: about a quarter-second behind

  /// The most that ever flows in at once: a burst bigger than this from the server is
  /// shown at once but for its end, so a whole paragraph never fades in together.
  static const _flowing = 48;

  late final Ticker _ticker = createTicker(_tick);
  final _revealed = <Duration>[]; // when each character came in
  double _shown = 0;
  Duration _now = Duration.zero;
  Duration? _last;
  bool _still = false;

  /// Came in long ago: shown and settled.
  static const _long = Duration(days: -1);

  @override
  void initState() {
    super.initState();
    // A draft already long when it is first shown (opening a chat mid-reply) is there
    // at once, its last few words flowing in.
    _settleUpTo(widget.text.length - _flowing);
  }

  void _settleUpTo(int n) {
    if (n <= _shown) return;
    while (_revealed.length < n) {
      _revealed.add(_long);
    }
    _shown = n.toDouble();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _ticker.stop();
    } else if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(StreamingText old) {
    super.didUpdateWidget(old);
    // A draft only grows; one rewritten under what is shown (a list renumbered, a
    // mark closed) is not shown again: what is on screen stays, settled.
    final length = widget.text.length;
    if (_shown > length) {
      _shown = length.toDouble();
      _revealed.removeRange(length, _revealed.length);
    }
    if (!_still && !_ticker.isActive) {
      _last = null;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt = _last == null ? 0.0 : (elapsed - _last!).inMicroseconds / 1e6;
    _last = elapsed;
    _now = elapsed;
    final target = widget.text.length.toDouble();
    _settleUpTo(widget.text.length - _flowing);
    if (_shown < target) {
      final rate = (target - _shown) * _catchUp;
      _shown = (_shown + (rate < _minRate ? _minRate : rate) * dt).clamp(0.0, target);
      while (_revealed.length < _shown.floor()) {
        _revealed.add(elapsed);
      }
    } else if (_revealed.isEmpty || elapsed - _revealed.last > _settle) {
      _ticker.stop(); // caught up and settled: nothing moves until more arrives
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_still) return BotText(widget.text);
    final n = _shown.floor().clamp(0, widget.text.length);
    var fresh = 0;
    while (fresh < n && fresh < _flowing && _now - _revealed[n - 1 - fresh] < _settle) {
      fresh++;
    }
    return BotText(
      widget.text.substring(0, n),
      fresh: fresh,
      freshness: (fromEnd) =>
          (_now - _revealed[n - 1 - fromEnd]).inMicroseconds / _settle.inMicroseconds,
    );
  }
}
