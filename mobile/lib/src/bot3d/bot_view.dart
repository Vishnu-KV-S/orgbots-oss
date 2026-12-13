import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../appearance.dart';
import '../widgets/glass.dart';
import 'flat_face.dart';
import 'host.dart';
import 'snapshots.dart';

/// A live, animated 3D robot head — the web app's own, in its studio, doing what its
/// [mood] says. Costs a web view, so it is for the one or two bots on screen that
/// matter (the conversation's header and its welcome); lists use [BotAvatar].
///
/// With [interactive], a tap on the head pokes it: it flinches and looks at you, as
/// on the web. [act] plays a feeling ("joy", "sad", …) over whatever it is doing; give
/// it a new [actCount] to play the same one again.
///
/// The flat face shows until the 3D page has loaded, and stays where WebGL is
/// unavailable.
class Bot3D extends StatefulWidget {
  const Bot3D({
    super.key,
    required this.botId,
    required this.appearance,
    required this.mood,
    required this.size,
    this.framing = 'full',
    this.interactive = false,
    this.act,
    this.actCount = 0,
  });

  final String botId;
  final Json appearance;
  final String mood;
  final double size;

  /// `head` drops the antenna stem and the shadow so the head fills the view, for
  /// small avatars.
  final String framing;
  final bool interactive;
  final String? act;
  final int actCount;

  @override
  State<Bot3D> createState() => _Bot3DState();
}

class _Bot3DState extends State<Bot3D> with HiddenWhileAway, PageMotion {
  BotHost? _host;
  bool _ready = false;
  bool _webgl = true;
  int _pokes = 0;

  @override
  void initState() {
    super.initState();
    if (!BotSnapshots.instance.enabled) return;
    _host = BotHost(
      onMessage: (m) {
        if (m['type'] != 'ready' || !mounted) return;
        setState(() {
          _ready = true;
          _webgl = m['webgl'] == true;
        });
        _show();
      },
    );
  }

  void _show() => _host?.call('show', {
    'appearance': widget.appearance,
    'seed': widget.botId,
    'mood': widget.mood,
    'framing': widget.framing,
    'poke': _pokes,
    'act': widget.act == null ? null : {'expr': widget.act, 'n': widget.actCount},
  });

  @override
  void didUpdateWidget(Bot3D old) {
    super.didUpdateWidget(old);
    if (_ready &&
        (old.mood != widget.mood ||
            old.botId != widget.botId ||
            old.framing != widget.framing ||
            old.act != widget.act ||
            old.actCount != widget.actCount ||
            old.appearance.toString() != widget.appearance.toString())) {
      _show();
    }
  }

  @override
  void dispose() {
    _host?.dispose();
    super.dispose();
  }

  /// The web view steps back — the picture stands in — while the app is away, and
  /// while its page slides or is held aside for the drawer: iOS draws what lies over a
  /// web view in plain rectangles that ignore a rounded clip, a square at the page's
  /// corner.
  bool get _aside => away || pageMoving || EdgeBlurPause.cornerOf(context) > 0;

  @override
  Widget build(BuildContext context) {
    final look = appearanceFor(widget.botId, widget.appearance);
    final head = SizedBox.square(
      dimension: widget.size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedOpacity(
            opacity: _ready && _webgl && !_aside ? 0 : 1,
            duration: const Duration(milliseconds: 250),
            // The live head's room is wider than the head: antenna, hops and shadow.
            child: Center(
              child: BundledHead(
                look: look,
                size: widget.size * (widget.framing == 'head' ? 0.8 : 0.62),
                enabled: BotSnapshots.instance.enabled,
              ),
            ),
          ),
          // The page is transparent until the bot is drawn, so it can sit on top from
          // the start: a platform view that is hidden never loads on the web.
          if (_webgl && _host != null) Offstage(offstage: _aside, child: _host!.view()),
        ],
      ),
    );
    if (!widget.interactive) return head;
    return Semantics(
      button: true,
      label: 'Poke the agent',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.lightImpact();
          _pokes++;
          if (_ready) _show();
        },
        child: head,
      ),
    );
  }
}
