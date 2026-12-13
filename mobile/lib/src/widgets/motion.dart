import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../theme.dart';

/// Short, eased-out motion, as on the web (`--dur`, `--ease-out`): things arrive
/// quickly and settle. What the finger touches answers with a spring, as on iOS —
/// it gives under the press and comes back with the faintest overshoot. Every widget
/// here goes still when the system asks for reduced motion.
class Motion {
  static const fast = Duration(milliseconds: 150);
  static const base = Duration(milliseconds: 240);
  static const slow = Duration(milliseconds: 360);
  static const ease = Curves.easeOutCubic;

  /// A sheet rising: quick off the mark, a long soft landing.
  static const sheet = Cubic(0.16, 1, 0.3, 1);

  /// A gentle spring for things that settle into place — a dialog, the tab
  /// indicator: about 4% overshoot.
  static const spring = _SpringCurve(SpringDescription(mass: 1, stiffness: 260, damping: 26));

  /// The spring under a finger: stiff, lightly damped.
  static const press = SpringDescription(mass: 1, stiffness: 520, damping: 28);

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// Fades its child in with a short rise, once, when it is first built — or shows it
/// at rest when [enabled] is false (a message that was already there when the screen
/// opened should not replay its arrival every time it scrolls back into view).
class RiseIn extends StatefulWidget {
  const RiseIn({super.key, required this.child, this.enabled = true, this.delay = Duration.zero});
  final Widget child;
  final bool enabled;
  final Duration delay;

  @override
  State<RiseIn> createState() => _RiseInState();
}

class _RiseInState extends State<RiseIn> with SingleTickerProviderStateMixin {
  // A delay is the head of the animation, held still, rather than a timer: a list's
  // rows can each wait their turn without leaving timers behind.
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Motion.slow + widget.delay,
  );
  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Interval(
      widget.delay.inMicroseconds / (Motion.slow + widget.delay).inMicroseconds,
      1,
      curve: Motion.ease,
    ),
  );

  @override
  void initState() {
    super.initState();
    if (!widget.enabled) {
      _c.value = 1;
    } else {
      _c.forward();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) _c.value = 1;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _t,
    child: SlideTransition(
      position: Tween(begin: const Offset(0, 0.08), end: Offset.zero).animate(_t),
      child: ScaleTransition(scale: Tween(begin: 0.98, end: 1.0).animate(_t), child: widget.child),
    ),
  );
}

/// A spring as a curve, for the animations that take one (a transition, an
/// AnimatedFoo): the spring's path from 0 to 1, normalised to the animation's length.
class _SpringCurve extends Curve {
  const _SpringCurve(this.spring);
  final SpringDescription spring;

  @override
  double transformInternal(double t) {
    final sim = SpringSimulation(spring, 0, 1, 0);
    // Settled by about 0.9 s for these springs; the curve plays that span.
    return sim.x(t * 0.9);
  }
}

/// A light pass sweeping across text that is still happening — "Working…", the live
/// step — instead of a spinner beside it. Still when [active] is false.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child, this.active = true});
  final Widget child;
  final bool active;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  );

  void _sync() {
    final run = widget.active && !Motion.reduced(context);
    if (run && !_c.isAnimating) _c.repeat();
    if (!run && _c.isAnimating) _c.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(Shimmer old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final p = Palette.of(context);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        // The bright band travels from beyond the right edge to beyond the left.
        final x = 1.6 - _c.value * 3.2;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(x - 0.6, 0),
            end: Alignment(x + 0.6, 0),
            colors: [p.textFaint, p.text, p.textFaint],
          ).createShader(bounds),
          child: child,
        );
      },
    );
  }
}

/// "Thinking": three dots breathing in turn.
class ThinkingDots extends StatefulWidget {
  const ThinkingDots({super.key});

  @override
  State<ThinkingDots> createState() => _ThinkingDotsState();
}

class _ThinkingDotsState extends State<ThinkingDots> with SingleTickerProviderStateMixin {
  /// One turn of every dot's circle per cycle: never still, never in step.
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _c
        ..stop()
        ..value = 0.25;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => SizedBox(
          height: 14,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: 7,
            children: [for (var i = 0; i < 3; i++) _dot(p, i)],
          ),
        ),
      ),
    );
  }

  /// A dot going round a small circle, each a little behind the one before — so the
  /// three roll along together. Only where a dot is changes: it stays the same round dot,
  /// the same size, a touch brighter at the top of its circle.
  Widget _dot(Palette p, int i) {
    final angle = ((_c.value - i * 0.14) % 1.0) * 2 * math.pi;
    const radius = 2.6;
    final top = (1 - math.sin(angle)) / 2; // 1 at the top of the circle
    return Transform.translate(
      offset: Offset(radius * math.cos(angle), radius * math.sin(angle)),
      child: Container(
        width: 6.5,
        height: 6.5,
        decoration: BoxDecoration(
          color: Color.lerp(p.textFaint, p.text, 0.35 + 0.45 * top),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// Gives under the finger and springs back, so a tap is felt as well as seen.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.enabled = true, this.scale = 0.92});
  final Widget child;
  final bool enabled;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(vsync: this, value: 1);
  bool _down = false;

  void _set(bool down) {
    if (!widget.enabled || down == _down) return;
    _down = down;
    final target = down ? widget.scale : 1.0;
    if (Motion.reduced(context)) {
      _c.value = target;
      return;
    }
    _c.animateWith(SpringSimulation(Motion.press, _c.value, target, _c.velocity));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _set(true),
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.scale(scale: _c.value, child: child),
    ),
  );
}

/// A horizontal drag that only begins rightwards: the swipe that goes back a page or
/// opens the side menu from anywhere on the screen. A drag that starts leftwards is
/// left to whatever else wants it, and anything deeper that drags sideways — a row
/// of chips, a text field's cursor — wins over it, as it reaches the hit test first.
class RightwardDragRecognizer extends HorizontalDragGestureRecognizer {
  RightwardDragRecognizer({super.debugOwner});

  double _dx = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _dx = 0;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) _dx += event.delta.dx;
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) => _dx > computeHitSlop(pointerDeviceKind, gestureSettings);
}
