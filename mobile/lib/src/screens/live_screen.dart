import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../web_views.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import '../widgets/motion.dart';

/// The bot's computer, live, as the web's computer pane is. Watching is free: pinch to
/// look closer. "Take control" pauses the bot and hands you its browser the way a
/// remote desktop does — tap to click (twice quickly for a double click), hold for a
/// right click, drag to drag, two fingers to scroll, the keyboard types as you go —
/// for what only a person can do: a sign-in, a code, a CAPTCHA. Turn the phone, or
/// press full screen, for the whole width. Leaving gives control back.
///
/// The picture is drawn natively from the server's stream of JPEG frames, a frame
/// being decoded replaced by the next rather than queued, so it keeps up. On your own
/// computer you can switch to its whole desktop.
class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key, required this.botId, required this.botName});
  final String botId;
  final String botName;

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

const _amber = Color(0xFFFFB02E);
const _green = Color(0xFF3DFFB0);

class _LiveScreenState extends State<LiveScreen> {
  late final Api _api = SessionScope.read(context).api;
  late final _stream = _FrameStream(_api, widget.botId);
  late final _inputs = _Inputs(_api, widget.botId, onUrl: _urlChanged, onError: _failed);
  Timer? _poll;

  bool _human = false;
  bool _busy = false;
  String? _error;
  String _url = '';
  String? _desktopUrl;
  bool _desktop = false;
  bool _full = false;

  final _address = TextEditingController();
  final _addressFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _stream.start();
    _refresh();
    _poll = Timer.periodic(const Duration(milliseconds: 2500), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _stream.dispose();
    // Give the screen back however this view closes.
    if (_human) unawaited(_api.setController(widget.botId, 'bot').catchError((_) {}));
    if (_full) _leaveFull();
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final status = await _api.computerStatus(widget.botId);
      final screens = (status['screens'] as List? ?? const []).cast<Json>();
      final mine = screens.where((s) => s['screen_id'] == widget.botId).firstOrNull;
      if (!mounted) return;
      setState(() {
        _desktopUrl = status['desktop_url'] as String?;
        if (mine != null) {
          _human = mine['controller'] == 'human';
          _urlChanged(mine['url'] as String? ?? '');
        }
      });
    } on ApiError {
      // The stream says whether the computer is there; this only adds detail.
    }
  }

  void _urlChanged(String url) {
    if (url.isEmpty || url == _url) return;
    _url = url;
    if (!_addressFocus.hasFocus) _address.text = url;
    if (mounted) setState(() {});
  }

  void _failed(String message) {
    if (mounted) setState(() => _error = message);
  }

  Future<void> _toggle() async {
    tap();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = _human ? 'bot' : 'human';
      await _api.setController(widget.botId, next);
      if (mounted) setState(() => _human = next == 'human');
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _send(List<Json> events) {
    if (_human) _inputs.push(events);
  }

  void _key(String key) {
    HapticFeedback.selectionClick();
    _send([
      {'kind': 'key', 'key': key},
    ]);
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (text.isEmpty) return;
    tap();
    _send([
      {'kind': 'paste', 'text': text},
    ]);
  }

  void _navigate(String text) {
    final url = text.trim();
    if (url.isEmpty) return;
    _send([
      {'kind': 'navigate', 'url': url},
    ]);
  }

  // --- full screen ----------------------------------------------------------------------

  Future<void> _enterFull() async {
    tap();
    setState(() => _full = true);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  void _leaveFull() {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(SystemChrome.setPreferredOrientations(const []));
  }

  void _exitFull() {
    tap();
    _leaveFull();
    setState(() => _full = false);
  }

  void _toDesktop(bool on) {
    tap();
    setState(() => _desktop = on);
    if (on) unawaited(_api.showScreen(widget.botId).catchError((_) {}));
  }

  // --- view -------------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final screen = _desktop && _desktopUrl != null
        ? _Desktop(server: SessionScope.read(context).server, path: _desktopUrl!)
        : _Screen(stream: _stream, human: _human, onInput: _send);

    // Full screen, or the phone turned: the screen edge to edge, the controls floating.
    if (_full || landscape) {
      return PopScope(
        canPop: !_full,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _exitFull();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              Positioned.fill(
                child: SafeArea(child: Center(child: screen)),
              ),
              Positioned(
                left: 12,
                top: 12,
                child: SafeArea(
                  child: GlassButton(
                    icon: _full ? Ic.close : Ic.arrowBack,
                    tooltip: _full ? 'Leave full screen' : 'Back',
                    onPressed: _full ? _exitFull : () => Navigator.maybePop(context),
                  ),
                ),
              ),
              Positioned(
                right: 12,
                top: 12,
                child: SafeArea(
                  child: _StatusPill(human: _human, live: _stream.live),
                ),
              ),
              Positioned(
                right: 12,
                bottom: 12,
                child: SafeArea(
                  child: _human
                      ? _KeysBar(onKey: _key, onPaste: _paste, onType: _send, compact: true)
                      : const SizedBox.shrink(),
                ),
              ),
              Positioned(
                left: 12,
                bottom: 12,
                child: SafeArea(
                  child: _ControlButton(human: _human, busy: _busy, onPressed: _toggle),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        leadingWidth: 64,
        leading: Padding(
          padding: const EdgeInsets.only(left: 10),
          child: GlassButton(
            icon: Ic.arrowBack,
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
          ),
        ),
        title: Text('${widget.botName}’s computer', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: GlassButton(icon: Ic.openInFull, tooltip: 'Full screen', onPressed: _enterFull),
          ),
        ],
      ),
      body: Readable(
        maxWidth: 900,
        child: ListView(
          padding: EdgeInsets.fromLTRB(14, 4, 14, MediaQuery.paddingOf(context).bottom + 20),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            Row(
              children: [
                _StatusPill(human: _human, live: _stream.live),
                const Spacer(),
                if (_desktopUrl != null)
                  _Choice(
                    options: const ['Page', 'Desktop'],
                    selected: _desktop ? 1 : 0,
                    onSelect: (i) => _toDesktop(i == 1),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            // The bot's screen, in a frame of its own.
            DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.lg),
                border: Border.all(
                  color: _human ? _amber.withValues(alpha: 0.9) : p.lineStrong,
                  width: _human ? 2 : 0.5,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Radii.lg),
                child: ColoredBox(color: Colors.black, child: screen),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _human
                  ? 'Tap to click, twice for a double click, hold for a right click. Drag to '
                        'drag, two fingers to scroll, pinch to zoom.'
                  : 'Pinch to look closer. Take control to use it yourself; the agent waits '
                        'until you give it back.',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textFaint, fontSize: 12.5, height: 1.4),
            ),
            if (!_desktop) ...[
              const SizedBox(height: 14),
              _AddressBar(
                controller: _address,
                focus: _addressFocus,
                enabled: _human,
                onBack: () => _send([
                  {'kind': 'back'},
                ]),
                onForward: () => _send([
                  {'kind': 'forward'},
                ]),
                onReload: () => _send([
                  {'kind': 'reload'},
                ]),
                onGo: _navigate,
              ),
            ],
            if (_human && !_desktop) ...[
              const SizedBox(height: 12),
              _KeysBar(onKey: _key, onPaste: _paste, onType: _send),
            ],
            const SizedBox(height: 16),
            if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
            PillButton(
              label: _human ? 'Give control back' : 'Take control',
              kind: _human ? ButtonKind.secondary : ButtonKind.primary,
              busy: _busy,
              onPressed: _toggle,
            ),
          ],
        ),
      ),
    );
  }
}

// --- the picture ------------------------------------------------------------------------

/// The server's live stream: a multipart response of JPEG frames, each decoded as it
/// lands, the newest replacing one still decoding. Reconnects with backoff when the
/// computer restarts or the network drops.
class _FrameStream {
  _FrameStream(this.api, this.botId);
  final Api api;
  final String botId;

  final frame = ValueNotifier<ui.Image?>(null);

  /// True while frames arrive, false while reconnecting, null before the first.
  final live = ValueNotifier<bool?>(null);
  bool _closed = false;
  StreamSubscription<List<int>>? _sub;

  static final _headerEnd = ascii.encode('\r\n\r\n');
  static final _length = RegExp(r'content-length:\s*(\d+)', caseSensitive: false);

  void start() => unawaited(_run());

  Future<void> _run() async {
    var wait = 500;
    while (!_closed) {
      try {
        final response = await api.openStream(botId);
        if (response.statusCode != 200) throw StateError('${response.statusCode}');
        await _read(response.stream, () => wait = 500);
      } catch (_) {
        // Unreachable or cut off: retried below.
      }
      if (_closed) return;
      live.value = false;
      await _sleep(wait);
      wait = (wait * 2).clamp(500, 5000);
    }
  }

  Future<void> _read(Stream<List<int>> body, VoidCallback onLive) {
    final done = Completer<void>();
    var pending = Uint8List(0);
    _sub = body.listen(
      (chunk) {
        pending = (Uint8List(pending.length + chunk.length)
          ..setAll(0, pending)
          ..setAll(pending.length, chunk));
        while (true) {
          final head = _indexOf(pending, _headerEnd);
          if (head < 0) break;
          final match = _length.firstMatch(latin1.decode(pending.sublist(0, head)));
          if (match == null) {
            pending = Uint8List.sublistView(pending, head + 4);
            continue;
          }
          final start = head + 4;
          final end = start + int.parse(match.group(1)!);
          if (pending.length < end) break;
          _decode(Uint8List.sublistView(pending, start, end));
          pending = Uint8List.sublistView(pending, end);
          if (live.value != true) {
            live.value = true;
            onLive();
          }
        }
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    return done.future;
  }

  bool _decoding = false;
  Uint8List? _next;

  Future<void> _decode(Uint8List jpeg) async {
    _next = Uint8List.fromList(jpeg);
    if (_decoding) return;
    _decoding = true;
    try {
      while (_next != null && !_closed) {
        final bytes = _next!;
        _next = null;
        try {
          final codec = await ui.instantiateImageCodec(bytes);
          final image = (await codec.getNextFrame()).image;
          if (_closed) {
            image.dispose();
            return;
          }
          final old = frame.value;
          frame.value = image;
          old?.dispose();
        } catch (_) {
          // A frame that won't decode is skipped; the next replaces it.
        }
      }
    } finally {
      _decoding = false;
    }
  }

  static int _indexOf(Uint8List data, Uint8List needle) {
    outer:
    for (var i = 0; i <= data.length - needle.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (data[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  Timer? _timer;
  Completer<void>? _woken;

  /// A pause before trying again, cut short when the screen closes.
  Future<void> _sleep(int ms) {
    final woken = _woken = Completer<void>();
    _timer = Timer(Duration(milliseconds: ms), woken.complete);
    return woken.future;
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    if (_woken?.isCompleted == false) _woken!.complete();
    unawaited(_sub?.cancel());
    frame.value?.dispose();
    frame.dispose();
    live.dispose();
  }
}

/// Input on its way to the computer: one request in flight at a time, the next
/// carrying everything made meanwhile, so nothing overtakes anything. A backlog of
/// pointer motion is dropped; presses and keys never are.
class _Inputs {
  _Inputs(this.api, this.botId, {required this.onUrl, required this.onError});
  final Api api;
  final String botId;
  final ValueChanged<String> onUrl;
  final ValueChanged<String> onError;

  final _pending = <Json>[];
  bool _sending = false;
  final _clock = Stopwatch()..start();

  void push(List<Json> events) {
    for (final e in events) {
      _pending.add({...e, 't': _clock.elapsedMilliseconds.toDouble()});
    }
    if (_pending.length > 600) {
      _pending.removeWhere((e) => e['kind'] == 'move');
    }
    unawaited(_flush());
  }

  Future<void> _flush() async {
    if (_sending) return;
    _sending = true;
    try {
      while (_pending.isNotEmpty) {
        final batch = _pending.take(400).toList();
        _pending.removeRange(0, batch.length);
        try {
          onUrl(await api.sendInputs(botId, batch));
        } on ApiError catch (e) {
          onError(e.message);
        }
      }
    } finally {
      _sending = false;
    }
  }
}

/// The picture, fitted and zoomable, and what a finger on it does. Watching, it only
/// zooms and pans. In control, a tap clicks, a hold right-clicks, one finger drags,
/// two scroll — or zoom, when they pinch.
class _Screen extends StatefulWidget {
  const _Screen({required this.stream, required this.human, required this.onInput});
  final _FrameStream stream;
  final bool human;
  final void Function(List<Json>) onInput;

  @override
  State<_Screen> createState() => _ScreenState();
}

class _ScreenState extends State<_Screen> {
  final _view = TransformationController();
  Size _box = Size.zero;

  // A gesture in progress.
  Offset? _dragAt;
  bool _dragging = false;
  bool _zooming = false;
  double _startScale = 1;
  Offset _lastFocal = Offset.zero;

  // The last click, to make the next one a double click.
  DateTime _lastClick = DateTime(0);
  Offset _lastClickAt = Offset.zero;
  int _clicks = 0;

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  double get _scale => _view.value.getMaxScaleOnAxis();

  /// Where on the bot's screen a point on this widget is, in its pixels.
  Offset? _onScreen(Offset local) {
    final image = widget.stream.frame.value;
    if (image == null || _box.isEmpty) return null;
    final scene = _view.toScene(local);
    final w = image.width.toDouble(), h = image.height.toDouble();
    final fit = applyBoxFit(BoxFit.contain, Size(w, h), _box).destination;
    final rect = Alignment.center.inscribe(fit, Offset.zero & _box);
    final x = (scene.dx - rect.left) / rect.width * w;
    final y = (scene.dy - rect.top) / rect.height * h;
    if (x < 0 || y < 0 || x > w || y > h) return null;
    return Offset(x.clamp(0, w - 1).roundToDouble(), y.clamp(0, h - 1).roundToDouble());
  }

  Json _at(Offset p) => {'x': p.dx, 'y': p.dy};

  void _click(Offset local, {String button = 'left'}) {
    final p = _onScreen(local);
    if (p == null) return;
    final now = DateTime.now();
    final again =
        button == 'left' &&
        now.difference(_lastClick) < const Duration(milliseconds: 350) &&
        (p - _lastClickAt).distance < 24;
    _clicks = again ? (_clicks % 3) + 1 : 1;
    _lastClick = now;
    _lastClickAt = p;
    HapticFeedback.selectionClick();
    widget.onInput([
      {'kind': 'move', ..._at(p)},
      {'kind': 'down', ..._at(p), 'button': button, 'clicks': _clicks},
      {'kind': 'up', ..._at(p), 'button': button, 'clicks': _clicks},
    ]);
  }

  void _zoomBy(double factor, Offset focal) {
    final next = (_scale * factor).clamp(1.0, 5.0);
    final f = next / _scale;
    final around = Matrix4.identity()
      ..translateByDouble(focal.dx, focal.dy, 0, 1)
      ..scaleByDouble(f, f, 1, 1)
      ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
    _view.value = around.multiplied(_view.value);
    _clamp();
  }

  void _panBy(Offset delta) {
    _view.value = (Matrix4.identity()..translateByDouble(delta.dx, delta.dy, 0, 1)).multiplied(
      _view.value,
    );
    _clamp();
  }

  /// Keeps the zoomed picture covering its box: no panning off into nothing.
  void _clamp() {
    final m = _view.value.clone();
    final s = _scale;
    if (s <= 1.001) {
      _view.value = Matrix4.identity();
      return;
    }
    final tx = m.getTranslation().x.clamp(_box.width * (1 - s), 0.0);
    final ty = m.getTranslation().y.clamp(_box.height * (1 - s), 0.0);
    m.setTranslationRaw(tx, ty, 0);
    _view.value = m;
  }

  void _start(ScaleStartDetails d) {
    _startScale = 1;
    _lastFocal = d.localFocalPoint;
    _zooming = false;
    _dragging = false;
    _dragAt = d.pointerCount == 1 ? d.localFocalPoint : null;
  }

  void _update(ScaleUpdateDetails d) {
    if (d.pointerCount >= 2) {
      // Two fingers: a pinch zooms; otherwise they scroll the page (in control) or pan
      // the zoomed picture (watching).
      final pinch = (d.scale - 1).abs() > 0.06;
      if (pinch || _zooming) {
        _zooming = true;
        _zoomBy(d.scale / _startScale, d.localFocalPoint);
        _startScale = d.scale;
        _panBy(d.localFocalPoint - _lastFocal);
      } else if (widget.human) {
        final p = _onScreen(d.localFocalPoint);
        final delta = d.localFocalPoint - _lastFocal;
        if (p != null && delta.distance > 0) {
          // A finger's travel, as the page would scroll under it.
          widget.onInput([
            {'kind': 'wheel', ..._at(p), 'dx': -delta.dx * 2.5, 'dy': -delta.dy * 2.5},
          ]);
        }
      } else {
        _panBy(d.localFocalPoint - _lastFocal);
      }
      _lastFocal = d.localFocalPoint;
      return;
    }
    if (!widget.human) {
      _panBy(d.localFocalPoint - _lastFocal);
      _lastFocal = d.localFocalPoint;
      return;
    }
    // One finger, in control: press where it started, and drag.
    final from = _dragAt;
    if (from == null) return;
    final p = _onScreen(d.localFocalPoint);
    if (p == null) return;
    if (!_dragging) {
      final start = _onScreen(from);
      if (start == null) return;
      _dragging = true;
      widget.onInput([
        {'kind': 'move', ..._at(start)},
        {'kind': 'down', ..._at(start), 'button': 'left', 'clicks': 1},
      ]);
    }
    widget.onInput([
      {'kind': 'move', ..._at(p)},
    ]);
    _lastFocal = d.localFocalPoint;
  }

  void _end(ScaleEndDetails d) {
    if (_dragging) {
      final p = _onScreen(_lastFocal);
      if (p != null) {
        widget.onInput([
          {'kind': 'up', ..._at(p), 'button': 'left', 'clicks': 1},
        ]);
      }
    }
    _dragging = false;
    _zooming = false;
    _dragAt = null;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: widget.stream.frame,
      builder: (context, image, _) {
        final ratio = image == null ? 16 / 10 : image.width / image.height;
        return AspectRatio(
          aspectRatio: ratio,
          child: LayoutBuilder(
            builder: (context, box) {
              _box = box.biggest;
              return Semantics(
                label: widget.human
                    ? 'The agent’s screen — you have control'
                    : 'The agent’s screen',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: widget.human ? (d) => _click(d.localPosition) : null,
                  onLongPressStart: widget.human
                      ? (d) => _click(d.localPosition, button: 'right')
                      : null,
                  onDoubleTapDown: widget.human ? null : (d) => _lastFocal = d.localPosition,
                  onDoubleTap: widget.human
                      ? null
                      : () => setState(() {
                          // Watching: twice to look closer, twice again to see it all.
                          if (_scale > 1.01) {
                            _view.value = Matrix4.identity();
                          } else {
                            _zoomBy(2.2, _lastFocal);
                          }
                        }),
                  onScaleStart: _start,
                  onScaleUpdate: _update,
                  onScaleEnd: _end,
                  child: ClipRect(
                    child: AnimatedBuilder(
                      animation: _view,
                      builder: (context, child) => Transform(transform: _view.value, child: child),
                      child: image == null
                          ? _Waiting(live: widget.stream.live)
                          : RawImage(
                              image: image,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.medium,
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// Before the first frame: connecting, or the computer isn't answering.
class _Waiting extends StatelessWidget {
  const _Waiting({required this.live});
  final ValueListenable<bool?> live;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: live,
    builder: (context, state, _) => Center(
      child: state == false
          ? const Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                'The screen isn’t available right now. Trying again…',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60, fontSize: 14),
              ),
            )
          : const CircularProgressIndicator.adaptive(),
    ),
  );
}

/// Your computer's whole desktop (noVNC): every one of your bots' windows,
/// this bot's brought to the front. Touch drives its mouse.
class _Desktop extends StatefulWidget {
  const _Desktop({required this.server, required this.path});
  final String server;
  final String path;

  @override
  State<_Desktop> createState() => _DesktopState();
}

class _DesktopState extends State<_Desktop> {
  WebViewController? _web;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!WebViews.enabled || _web != null) return;
    final session = SessionScope.read(context);
    final url = Uri.parse(widget.server).resolve(widget.path);
    _web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black);
    unawaited(session.shareSessionWithWebViews().then((_) => _web!.loadRequest(url)));
  }

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 10,
    child: _web == null
        ? const Center(child: CircularProgressIndicator.adaptive())
        : WebViewWidget(controller: _web!),
  );
}

// --- controls ---------------------------------------------------------------------------

/// Live, reconnecting, or yours.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.human, required this.live});
  final bool human;
  final ValueListenable<bool?> live;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: live,
    builder: (context, state, _) {
      final p = Palette.of(context);
      final (color, label) = human
          ? (_amber, 'You have control')
          : state == false
          ? (p.textFaint, 'Reconnecting')
          : (_green, 'Live');
      return Glass(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 7,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            Text(
              label,
              style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      );
    },
  );
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({required this.human, required this.busy, required this.onPressed});
  final bool human;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => PillButton(
    label: human ? 'Give back' : 'Take control',
    kind: human ? ButtonKind.secondary : ButtonKind.primary,
    expand: false,
    busy: busy,
    onPressed: onPressed,
  );
}

/// Two choices side by side.
class _Choice extends StatelessWidget {
  const _Choice({required this.options, required this.selected, required this.onSelect});
  final List<String> options;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.pill)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, label) in options.indexed)
            Semantics(
              button: true,
              selected: i == selected,
              child: GestureDetector(
                onTap: () => onSelect(i),
                child: AnimatedContainer(
                  duration: Motion.fast,
                  constraints: const BoxConstraints(minHeight: 40),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: i == selected ? p.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: i == selected ? p.onAccent : p.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Back, forward, reload and the address, as the bot's browser has them.
class _AddressBar extends StatelessWidget {
  const _AddressBar({
    required this.controller,
    required this.focus,
    required this.enabled,
    required this.onBack,
    required this.onForward,
    required this.onReload,
    required this.onGo,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final VoidCallback onReload;
  final ValueChanged<String> onGo;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget tool(IconData icon, String tip, VoidCallback onTap) => IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tip,
      color: p.text,
      disabledColor: p.textFaint,
      onPressed: enabled
          ? () {
              tap();
              onTap();
            }
          : null,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.pill)),
      child: Row(
        children: [
          tool(Ic.arrowBack, 'Back', onBack),
          tool(Ic.arrowForward, 'Forward', onForward),
          tool(Ic.refresh, 'Reload', onReload),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focus,
              enabled: enabled,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textInputAction: TextInputAction.go,
              onSubmitted: onGo,
              style: TextStyle(color: p.text, fontSize: 14.5),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'Address',
                hintStyle: TextStyle(color: p.textFaint),
                contentPadding: const EdgeInsets.fromLTRB(4, 14, 12, 14),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The phone's keyboard, typing into the bot's page as you go, and the keys a phone
/// keyboard hasn't: Escape, Tab, arrows, Enter and Backspace, and paste.
class _KeysBar extends StatefulWidget {
  const _KeysBar({
    required this.onKey,
    required this.onPaste,
    required this.onType,
    this.compact = false,
  });
  final ValueChanged<String> onKey;
  final VoidCallback onPaste;
  final void Function(List<Json>) onType;

  /// Over the full-screen picture: the keyboard button and paste only.
  final bool compact;

  @override
  State<_KeysBar> createState() => _KeysBarState();
}

class _KeysBarState extends State<_KeysBar> {
  /// The hidden field the keyboard types into. It holds a marker so a Backspace on
  /// an empty field still arrives, and is reset after every change.
  static const _marker = '​​';
  final _field = TextEditingController(text: _marker);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String value) {
    if (value.length < _marker.length) {
      for (var i = value.length; i < _marker.length; i++) {
        widget.onKey('Backspace');
      }
    } else if (value.startsWith(_marker) && value.length > _marker.length) {
      widget.onType([
        {'kind': 'type', 'text': value.substring(_marker.length)},
      ]);
    }
    _field.value = const TextEditingValue(
      text: _marker,
      selection: TextSelection.collapsed(offset: _marker.length),
    );
  }

  void _toggleKeyboard() {
    tap();
    _focus.hasFocus ? _focus.unfocus() : _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final typing = _focus.hasFocus;
    final hidden = SizedBox(
      width: 1,
      height: 1,
      child: Opacity(
        opacity: 0,
        child: TextField(
          controller: _field,
          focusNode: _focus,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.send,
          onChanged: _changed,
          // Return presses Enter on the page and keeps the keyboard up.
          onEditingComplete: () => widget.onKey('Enter'),
        ),
      ),
    );
    Widget key(String label, String name, {IconData? icon}) =>
        _Key(label: label, icon: icon, iconOnly: icon != null, onTap: () => widget.onKey(name));
    final keyboard = _Key(
      label: typing ? 'Hide keyboard' : 'Keyboard',
      icon: Ic.keyboardOutlined,
      selected: typing,
      onTap: _toggleKeyboard,
    );
    final paste = _Key(label: 'Paste', icon: Ic.contentPaste, onTap: widget.onPaste);
    if (widget.compact) {
      return Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [hidden, paste, keyboard]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          spacing: 8,
          children: [
            hidden,
            Expanded(child: keyboard),
            Expanded(child: paste),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              key('Esc', 'Escape'),
              key('Tab', 'Tab'),
              key('Left', 'ArrowLeft', icon: Ic.arrowBack),
              key('Up', 'ArrowUp', icon: Ic.keyboardArrowUp),
              key('Down', 'ArrowDown', icon: Ic.keyboardArrowDown),
              key('Right', 'ArrowRight', icon: Ic.arrowForward),
              key('Delete', 'Backspace', icon: Ic.backspaceOutlined),
              key('Enter', 'Enter', icon: Ic.keyboardReturn),
            ],
          ),
        ),
        if (typing)
          Text(
            'What you type goes straight to the page.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textFaint, fontSize: 12.5),
          ),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({
    required this.label,
    required this.onTap,
    this.icon,
    this.iconOnly = false,
    this.selected = false,
  });
  final String label;
  final IconData? icon;

  /// Just the icon on the key (its label is still read out).
  final bool iconOnly;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final fg = selected ? p.onAccent : p.text;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        scale: 0.92,
        child: Material(
          color: selected ? p.accent : p.surface,
          borderRadius: BorderRadius.circular(Radii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, minWidth: 52),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  widthFactor: 1,
                  child: iconOnly
                      ? Icon(icon, size: 20, color: fg)
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 6,
                          children: [
                            if (icon != null) Icon(icon, size: 18, color: fg),
                            Text(label, style: TextStyle(color: fg, fontSize: 14.5)),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
