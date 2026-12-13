import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import 'disk_cache.dart';
import 'flat_face.dart';
import 'host.dart';

/// Pictures of the robot heads, for lists.
///
/// A web view per row would be too heavy (and browsers cap live WebGL contexts), so
/// one hidden renderer — [SnapshotRenderer], mounted once under the whole app — draws
/// each bot's head in its mood with the web app's own 3D code and hands back a PNG. Pictures are
/// cached in memory and on disk, keyed by look and mood, so each is drawn once.
class BotSnapshots {
  BotSnapshots._();
  static final instance = BotSnapshots._();

  static const size = 192;
  static const _timeout = Duration(seconds: 12);

  final _memory = <String, Uint8List>{};
  final _waiting = <String, Completer<Uint8List?>>{};
  final _queue = <({String key, String method, Json request})>[];

  /// Clips decoded and ready to play, newest last: a few dozen bots' worth at most,
  /// as each sheet is a few megabytes on the GPU.
  final _clips = <String, BotClip>{};
  final _clipsWaiting = <String, Completer<BotClip?>>{};
  static const _keepClips = 24;
  static const _clipTimeout = Duration(seconds: 90);
  final changes = ValueNotifier<int>(0);

  /// Off: every bot is drawn as its flat face and no web view is created. Tests turn
  /// it off; so could a device that cannot run WebGL.
  bool enabled = true;

  BotHost? _host;
  bool _ready = false;
  bool _webgl = true;

  static String keyFor(String botId, Json appearance, String mood) {
    final look = appearanceFor(botId, appearance);
    final parts = [for (final k in look.keys.toList()..sort()) '$k=${look[k]}', mood, 'v2'];
    return base64Url.encode(utf8.encode(parts.join('|'))).replaceAll('=', '');
  }

  Uint8List? cached(String key) => _memory[key];

  /// The picture for this bot in this mood, drawing it if need be; null where WebGL is
  /// unavailable or the draw failed (callers show the flat face).
  Future<Uint8List?> get(String botId, Json appearance, String mood, {int pixels = size}) async {
    final key = keyFor(botId, appearance, mood) + (pixels == size ? '' : '@$pixels');
    final hit = _memory[key] ?? await _fromDisk(key);
    if (hit != null) return _memory[key] = hit;
    if (!enabled || !_webgl) return null;
    final pending = _waiting[key];
    if (pending != null) return pending.future;
    final completer = _waiting[key] = Completer<Uint8List?>();
    _queue.add((
      key: key,
      method: 'snapshot',
      request: {
        'id': key,
        'appearance': appearanceFor(botId, appearance),
        'seed': botId,
        'mood': mood,
        'framing': 'head',
        'size': pixels,
      },
    ));
    _pump();
    return completer.future.timeout(
      _timeout,
      onTimeout: () {
        _waiting.remove(key);
        _done(key);
        return null;
      },
    );
  }

  static String clipKeyFor(String botId, Json appearance, String mood) =>
      '${keyFor(botId, appearance, mood)}-clip${BotClip.version}';

  BotClip? cachedClip(String key) {
    final hit = _clips.remove(key);
    if (hit != null) _clips[key] = hit;
    return hit;
  }

  /// This bot's head in this mood, moving: its real animation recorded once by the
  /// renderer — the same rig, faces and timing as the web — and kept on disk. Null
  /// where WebGL is unavailable or recording failed (callers keep the picture).
  Future<BotClip?> clip(String botId, Json appearance, String mood) async {
    final key = clipKeyFor(botId, appearance, mood);
    final hit = cachedClip(key);
    if (hit != null) return hit;
    final pending = _clipsWaiting[key];
    if (pending != null) return pending.future;
    final completer = _clipsWaiting[key] = Completer<BotClip?>();
    final stored = await _fromDisk(key);
    if (stored != null) {
      unawaited(_decodeClip(key, stored));
    } else if (!enabled || !_webgl) {
      _clipsWaiting.remove(key);
      completer.complete(null);
    } else {
      _queue.add((
        key: key,
        method: 'clip',
        request: {
          'id': key,
          'appearance': appearanceFor(botId, appearance),
          'seed': botId,
          'mood': mood,
          'size': BotClip.size,
          'frames': BotClip.frames,
          'fps': BotClip.fps,
          'cols': BotClip.cols,
        },
      ));
      _pump();
    }
    return completer.future.timeout(
      _clipTimeout,
      onTimeout: () {
        _clipsWaiting.remove(key);
        _done(key);
        return null;
      },
    );
  }

  final _poses = <String, Completer<Uint8List?>>{};

  /// One picture of the head in motion, caught after it has settled into [mood]
  /// looking toward [gaze] (px from its centre, y down) — a pose no still picture has.
  /// Not cached: for pictures made once, such as the app's icon and bundled heads.
  Future<Uint8List?> pose(
    String botId,
    Json appearance, {
    String mood = 'idle',
    Offset gaze = Offset.zero,
    int pixels = size,
  }) {
    final key = 'pose-${_poses.length}-${DateTime.now().microsecondsSinceEpoch}';
    final completer = _poses[key] = Completer<Uint8List?>();
    _queue.add((
      key: key,
      method: 'clip',
      request: {
        'id': key,
        'appearance': appearanceFor(botId, appearance),
        'seed': botId,
        'mood': mood,
        'size': pixels,
        'frames': 1,
        'fps': 30,
        'cols': 1,
        'gaze': {'x': gaze.dx, 'y': gaze.dy},
      },
    ));
    _pump();
    return completer.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        _poses.remove(key);
        _done(key);
        return null;
      },
    );
  }

  Future<void> _decodeClip(String key, Uint8List bytes) async {
    BotClip? clip;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      clip = BotClip._((await codec.getNextFrame()).image);
      _clips[key] = clip;
      // Dropped, not disposed: a head on screen may still be playing it, and a disposed
      // sheet draws nothing — a blank avatar. It goes once the last head lets go.
      while (_clips.length > _keepClips) {
        _clips.remove(_clips.keys.first);
      }
      changes.value++;
    } catch (_) {
      // A sheet that won't decode is as good as none: the picture stays.
    }
    _clipsWaiting.remove(key)?.complete(clip);
  }

  void _attach(BotHost host) => _host = host;

  void _onMessage(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'ready':
        _ready = true;
        _webgl = m['webgl'] == true;
        if (!_webgl) {
          for (final c in [..._waiting.values, ..._clipsWaiting.values]) {
            c.complete(null);
          }
          _waiting.clear();
          _clipsWaiting.clear();
          _queue.clear();
        }
        _pump();
      case 'snapshot':
        final key = m['id'] as String;
        _done(key);
        final data = (m['data'] as String).split(',').last;
        final bytes = base64Decode(data);
        _memory[key] = bytes;
        unawaited(_toDisk(key, bytes));
        _waiting.remove(key)?.complete(bytes);
        changes.value++;
      case 'clip':
        final key = m['id'] as String;
        _done(key);
        final bytes = base64Decode((m['data'] as String).split(',').last);
        final pose = _poses.remove(key);
        if (pose != null) {
          pose.complete(bytes);
          return;
        }
        unawaited(_toDisk(key, bytes));
        unawaited(_decodeClip(key, bytes));
      case 'error':
        final id = m['id'];
        if (id is String) {
          _done(id);
          _poses.remove(id)?.complete(null);
          _waiting.remove(id)?.complete(null);
          _clipsWaiting.remove(id)?.complete(null);
        }
    }
  }

  void _pump() {
    _updateBusy();
    final host = _host;
    if (host == null || !_ready) return;
    while (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      _sent.add(next.key);
      host.call(next.method, next.request);
    }
  }

  /// Whether the renderer is wanted on screen: while something waits to be drawn.
  ///
  /// A web view on screen makes iOS compose every frame of the app the slow way —
  /// every scroll, page slide and sheet — so the renderer is there only while it has
  /// work, and goes a few seconds after its last picture. Nearly every head is on
  /// disk already, so most of the time it is not there at all.
  final busy = ValueNotifier<bool>(false);
  final _sent = <String>{};
  Timer? _idle;

  void _updateBusy() {
    if (_queue.isNotEmpty || _sent.isNotEmpty) {
      _idle?.cancel();
      _idle = null;
      busy.value = true;
    } else if (busy.value && _idle == null) {
      _idle = Timer(const Duration(seconds: 4), () {
        _idle = null;
        if (_queue.isEmpty && _sent.isEmpty) busy.value = false;
      });
    }
  }

  void _done(String key) {
    _sent.remove(key);
    _updateBusy();
  }

  void _detach() {
    _host = null;
    _ready = false;
    // Whatever it was drawing is asked again of the next one.
    _sent.clear();
  }

  Future<Uint8List?> _fromDisk(String key) => readCached(key);

  Future<void> _toDisk(String key, Uint8List bytes) => writeCached(key, bytes);
}

/// Keeps a web view off the screen while the app is away and for a moment after it
/// comes back. iOS shows the app's last frame on return, before Flutter has drawn, and a
/// WebGL view composited over it shows for that moment as a black box where it sits.
mixin HiddenWhileAway<T extends StatefulWidget> on State<T> {
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onStateChange: _changed);
  Timer? _settle;

  /// True while the web view should not be shown.
  bool away = false;

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  void _changed(AppLifecycleState state) {
    _settle?.cancel();
    if (state != AppLifecycleState.resumed) {
      if (!away) setState(() => away = true);
      return;
    }
    _settle = Timer(const Duration(milliseconds: 450), () {
      if (mounted) setState(() => away = false);
    });
  }

  @override
  void dispose() {
    _settle?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }
}

/// One clock for every moving head on screen, at the clips' own rate. A ticker a head
/// would ask for a frame at the screen's rate — 120 a second on a ProMotion iPhone —
/// redrawing the whole screen, glass and blur and all, for pictures that change 30
/// times a second. This beats at 30 while any head listens, and stops when none do.
abstract final class ClipClock {
  static final beat = _Beat();
  static final _since = Stopwatch()..start();
  static int _holds = 0;

  /// Holds every head still while something moves — a scroll, a page sliding, a sheet
  /// rising, the drawer — so a moving frame draws only what moves. Each [hold] is
  /// matched by a [release]; the heads go on once the last is released.
  static void hold() {
    _holds++;
    beat.paused = true;
    moving.value = true;
  }

  static void release() {
    if (_holds > 0) _holds--;
    if (_holds == 0) {
      beat.paused = false;
      moving.value = false;
    }
  }

  /// Whether something on screen is moving, or held aside: the hidden renderer steps
  /// off screen for it too ([SnapshotRenderer]).
  static final moving = ValueNotifier<bool>(false);

  /// Seconds on the clock: where every head is in its loop.
  static double get seconds => _since.elapsedMicroseconds / 1e6;
}

class _Beat extends ChangeNotifier {
  Timer? _timer;
  int _listeners = 0;

  /// While true the heads hold their frame ([ClipClock.hold]).
  bool paused = false;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_listeners++ == 0) {
      _timer = Timer.periodic(const Duration(microseconds: 1000000 ~/ BotClip.fps), (_) {
        if (!paused) notifyListeners();
      });
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (--_listeners == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }
}

/// A head's animation as the renderer recorded it: [frames] frames at [fps], [size]
/// pixels on a side, laid [cols] across one sheet. The last [overlap] frames run on
/// past the loop, and fade into its first ones, so it plays round with no jump.
class BotClip {
  BotClip._(this.sheet);
  final ui.Image sheet;

  /// Bumped when the recording changes, so old clips on disk are not used.
  static const version = 1;
  static const size = 144;
  static const fps = 30;
  static const frames = 100;
  static const overlap = 10;
  static const cols = 10;

  /// Frames in one round of the loop.
  static const loop = frames - overlap;

  Rect frame(int i) => Rect.fromLTWH(
    (i % cols) * size.toDouble(),
    (i ~/ cols) * size.toDouble(),
    size.toDouble(),
    size.toDouble(),
  );
}

/// The hidden renderer the snapshots come from. Mount once, behind everything: it has
/// to be laid out (a detached web view does not draw), but nothing ever sees it.
class SnapshotRenderer extends StatefulWidget {
  const SnapshotRenderer({super.key});

  @override
  State<SnapshotRenderer> createState() => _SnapshotRendererState();
}

class _SnapshotRendererState extends State<SnapshotRenderer> with HiddenWhileAway {
  BotHost? _host;

  @override
  void initState() {
    super.initState();
    if (!BotSnapshots.instance.enabled) return;
    BotSnapshots.instance.busy.addListener(_sync);
    ClipClock.moving.addListener(_moved);
    _sync();
  }

  void _moved() {
    if (mounted) setState(() {});
  }

  /// A web view while there is drawing to do, none otherwise ([BotSnapshots.busy]).
  void _sync() {
    final want = BotSnapshots.instance.busy.value;
    if (want && _host == null) {
      final host = BotHost(onMessage: BotSnapshots.instance._onMessage);
      BotSnapshots.instance._attach(host);
      setState(() => _host = host);
    } else if (!want && _host != null) {
      BotSnapshots.instance._detach();
      _host!.dispose();
      setState(() => _host = null);
    }
  }

  @override
  void dispose() {
    BotSnapshots.instance.busy.removeListener(_sync);
    ClipClock.moving.removeListener(_moved);
    if (_host != null) BotSnapshots.instance._detach();
    _host?.dispose();
    super.dispose();
  }

  @override
  // One point in the bottom corner, under the home bar: it has to be on screen to draw,
  // and iOS can show a web view as a solid box whatever its opacity — at the top
  // left that hid the back button. The page draws at its own size whatever this is.
  Widget build(BuildContext context) => _host == null
      ? const Positioned(left: 0, top: 0, child: SizedBox.shrink())
      : Positioned(
          right: 0,
          bottom: 0,
          width: 1,
          height: 1,
          child: Offstage(
            // Off screen too while anything moves or the drawer holds a page aside: with
            // a web view on screen iOS draws what lies over it in plain rectangles that
            // ignore a rounded clip, a pale square at the page's corner.
            offstage: away || ClipClock.moving.value,
            child: Opacity(opacity: 0.01, child: _host!.view()),
          ),
        );
}

/// A bot's face in a list: its head moving as it does on the web once its clip is
/// recorded, its picture until then, a bundled 3D head before that, and a soft ring
/// while it works.
class BotAvatar extends StatefulWidget {
  const BotAvatar({
    super.key,
    required this.botId,
    required this.appearance,
    this.mood = 'idle',
    this.size = 48,
    this.working = false,
  });

  final String botId;
  final Json appearance;
  final String mood;
  final double size;
  final bool working;

  @override
  State<BotAvatar> createState() => _BotAvatarState();
}

class _BotAvatarState extends State<BotAvatar> {
  Uint8List? _image;
  BotClip? _clip;

  /// The glow of a working head, 0 to 1 and back, on the shared clock.
  final _pulse = ValueNotifier<double>(0);

  /// The frame of the clip on screen, moved on by [ClipClock] while the head is shown
  /// and moving: a list off screen, or a page under another, leaves it still.
  final _frame = ValueNotifier<double>(0);
  bool _listening = false;

  /// Each bot starts at its own point in the loop, so a list never moves in step.
  late final double _offset = (widget.botId.hashCode % 997) / 997 * BotClip.loop;

  String get _key => BotSnapshots.keyFor(widget.botId, widget.appearance, widget.mood);
  String get _clipKey => BotSnapshots.clipKeyFor(widget.botId, widget.appearance, widget.mood);

  @override
  void initState() {
    super.initState();
    _load();
    // On the clock from didChangeDependencies, once the screen's settings can be read.
    BotSnapshots.instance.changes.addListener(_arrived);
  }

  /// A picture or a clip can land after the wait for it gave up (a slow GPU, a long
  /// queue): take it whenever it comes.
  void _arrived() {
    final hit = BotSnapshots.instance.cached(_key);
    if (hit != null && !identical(hit, _image)) setState(() => _image = hit);
    final clip = BotSnapshots.instance.cachedClip(_clipKey);
    if (clip != null && !identical(clip, _clip)) {
      setState(() => _clip = clip);
      _syncTicker();
    }
  }

  void _tick() {
    final t = ClipClock.seconds;
    if (_clip != null) {
      // Whole frames, as recorded.
      final f = ((t * BotClip.fps + _offset) % BotClip.loop).floorToDouble();
      if (f != _frame.value) _frame.value = f;
    }
    if (widget.working) _pulse.value = 0.5 - 0.5 * math.cos(t * math.pi / 1.3);
  }

  bool get _still => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// On the clock while there is something to move and the head is on screen.
  void _syncTicker() {
    if (!mounted) return;
    final play =
        (_clip != null || widget.working) && !_still && TickerMode.valuesOf(context).enabled;
    if (play && !_listening) {
      ClipClock.beat.addListener(_tick);
      _listening = true;
    } else if (!play && _listening) {
      ClipClock.beat.removeListener(_tick);
      _listening = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(BotAvatar old) {
    super.didUpdateWidget(old);
    // A new mood keeps showing the old head until its own is ready.
    if (BotSnapshots.keyFor(old.botId, old.appearance, old.mood) != _key) _load();
    _syncPulse();
  }

  void _syncPulse() {
    if (!widget.working) _pulse.value = 0;
    _syncTicker();
  }

  void _load() {
    final key = _key;
    final hit = BotSnapshots.instance.cached(key);
    if (hit != null) {
      _image = hit;
    } else {
      unawaited(
        BotSnapshots.instance.get(widget.botId, widget.appearance, widget.mood).then((bytes) {
          if (mounted && bytes != null && key == _key) setState(() => _image = bytes);
        }),
      );
    }
    final clipKey = _clipKey;
    final clip = BotSnapshots.instance.cachedClip(clipKey);
    if (clip != null) {
      _clip = clip;
      return;
    }
    if (!BotSnapshots.instance.enabled) return;
    unawaited(
      BotSnapshots.instance.clip(widget.botId, widget.appearance, widget.mood).then((clip) {
        if (mounted && clip != null && clipKey == _clipKey) {
          setState(() => _clip = clip);
          _syncTicker();
        }
      }),
    );
  }

  @override
  void dispose() {
    BotSnapshots.instance.changes.removeListener(_arrived);
    if (_listening) ClipClock.beat.removeListener(_tick);
    _frame.dispose();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = appearanceFor(widget.botId, widget.appearance);
    final glow = hexColor(look['screen'], const Color(0xFFE8F2FF));
    final clip = _clip;
    final Widget face;
    if (clip != null) {
      face = RepaintBoundary(
        key: const ValueKey('clip'),
        child: CustomPaint(size: Size.square(widget.size), painter: _ClipPainter(clip, _frame)),
      );
    } else if (_image != null) {
      face = Image.memory(
        _image!,
        key: const ValueKey('picture'),
        width: widget.size,
        height: widget.size,
        gaplessPlayback: true,
      );
    } else {
      face = BundledHead(
        key: const ValueKey('bundled'),
        look: look,
        size: widget.size,
        enabled: BotSnapshots.instance.enabled,
      );
    }
    return SizedBox.square(
      dimension: widget.size,
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, child) => DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: widget.working
                ? [
                    BoxShadow(
                      color: glow.withValues(alpha: 0.18 + 0.32 * _pulse.value),
                      blurRadius: widget.size * 0.35,
                      spreadRadius: -widget.size * 0.1,
                    ),
                  ]
                : null,
          ),
          child: child,
        ),
        child: Center(
          child: AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: face),
        ),
      ),
    );
  }
}

/// One frame of a clip, from its sheet, filling the avatar. At the loop's seam the run
/// past its end fades into its start.
class _ClipPainter extends CustomPainter {
  _ClipPainter(this.clip, this.frame) : super(repaint: frame);
  final BotClip clip;
  final ValueListenable<double> frame;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame.value;
    final i = f.floor();
    final dst = Offset.zero & size;
    final paint = Paint()..filterQuality = FilterQuality.medium;
    canvas.drawImageRect(clip.sheet, clip.frame(i), dst, paint);
    if (i < BotClip.overlap) {
      final fade = 1 - f / BotClip.overlap;
      canvas.drawImageRect(
        clip.sheet,
        clip.frame(BotClip.loop + i),
        dst,
        paint..color = Color.fromRGBO(0, 0, 0, fade),
      );
    }
  }

  @override
  bool shouldRepaint(_ClipPainter old) => old.clip != clip;
}

/// Holds the bots' heads still while a page moves: one pushed or popped, swiped back,
/// a sheet rising or going ([ClipClock.hold]).
class MotionObserver extends NavigatorObserver {
  /// Each moving route's way to let go.
  final _held = <Route<dynamic>, VoidCallback>{};

  void _watch(Route<dynamic> route) {
    final animation = route is TransitionRoute ? route.animation : null;
    if (animation == null || !animation.isAnimating) return;
    _letGo(route);
    ClipClock.hold();
    late final AnimationStatusListener settled;
    void release() {
      if (_held.remove(route) == null) return;
      animation.removeStatusListener(settled);
      ClipClock.release();
    }

    settled = (status) {
      if (!status.isAnimating) release();
    };
    _held[route] = release;
    animation.addStatusListener(settled);
  }

  /// A route removed mid-move disposes its animation without it settling.
  void _letGo(Route<dynamic>? route) => _held[route]?.call();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _watch(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _watch(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _letGo(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _letGo(oldRoute);

  @override
  void didStartUserGesture(Route<dynamic> route, Route<dynamic>? previousRoute) => ClipClock.hold();

  @override
  void didStopUserGesture() => ClipClock.release();
}

/// Holds the bots' heads still while anything under it scrolls.
///
/// Each scroll holds by its scrollable, not by a count: one that goes mid-scroll — a
/// sheet swiped away by its list — never says it ended, and a count would hold every
/// head, and the renderer, off for good.
class HoldWhileScrolling extends StatefulWidget {
  const HoldWhileScrolling({super.key, required this.child});
  final Widget child;

  @override
  State<HoldWhileScrolling> createState() => _HoldWhileScrollingState();
}

class _HoldWhileScrollingState extends State<HoldWhileScrolling> {
  final _scrolling = <BuildContext>{};
  Timer? _sweep;

  bool _onScroll(ScrollNotification n) {
    final scrollable = n.context;
    if (scrollable == null) return false;
    if (n is ScrollStartNotification && _scrolling.add(scrollable)) {
      ClipClock.hold();
      _sweep ??= Timer.periodic(const Duration(milliseconds: 500), (_) => _forgetGone());
    }
    if (n is ScrollEndNotification && _scrolling.remove(scrollable)) ClipClock.release();
    _forgetGone();
    return false;
  }

  /// Lets go for scrollables that went without ending their scroll.
  void _forgetGone() {
    final gone = _scrolling.where((c) => !c.mounted).toList();
    for (final c in gone) {
      _scrolling.remove(c);
      ClipClock.release();
    }
    if (_scrolling.isEmpty) {
      _sweep?.cancel();
      _sweep = null;
    }
  }

  @override
  void dispose() {
    _sweep?.cancel();
    for (final _ in _scrolling) {
      ClipClock.release();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(onNotification: _onScroll, child: widget.child);
}
