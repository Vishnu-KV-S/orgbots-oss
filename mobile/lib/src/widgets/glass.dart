import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FragmentProgram, FragmentShader, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

import '../theme.dart';
import 'common.dart';
import 'icons.dart';
import 'motion.dart';

/// Liquid glass, as iOS draws it: whatever passes behind is bent at the rim, frosted
/// and lifted in the face, with a glint along the edge — the floating buttons, the
/// composer, pills and search fields. It sits *over* content, never under it, so it only ever shows when
/// something scrolls beneath. When the system asks for more contrast (or less
/// transparency), the glass turns solid.
/// The phone's Liquid Glass settings: where the Clear-to-Tinted slider sits (0 to 1;
/// iOS's default, the middle, where the phone has none or won't say) and whether
/// Reduce Transparency is on. Read from iOS (`GlassSetting` in AppDelegate.swift) at
/// start and again whenever either changes, so the app's glass matches the system's.
abstract final class GlassLook {
  static final value = ValueNotifier<({double tint, bool reduce})>((tint: 0.5, reduce: false));
  static const _channel = MethodChannel('orgbots/glass');

  static Future<void> listen() async {
    void take(Object? state) {
      if (state is! Map) return;
      final tint = state['tint'];
      value.value = (
        tint: tint is num ? tint.toDouble().clamp(0.0, 1.0) : 0.5,
        reduce: state['reduce'] == true,
      );
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') take(call.arguments);
    });
    try {
      take(await _channel.invokeMethod<Object?>('read'));
    } on PlatformException {
      // Keep iOS's default.
    } on MissingPluginException {
      // Not iOS, or a test: the default.
    }
  }
}

/// Puts [GlassLook] above the app, so glass rebuilds when the setting changes.
class GlassLookScope extends StatelessWidget {
  const GlassLookScope({super.key, required this.child});
  final Widget child;

  static ({double tint, bool reduce}) of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_GlassLookInherited>()?.look ??
      GlassLook.value.value;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: GlassLook.value,
    builder: (context, look, _) => _GlassLookInherited(look: look, child: child),
  );
}

class _GlassLookInherited extends InheritedWidget {
  const _GlassLookInherited({required this.look, required super.child});
  final ({double tint, bool reduce}) look;

  @override
  bool updateShouldNotify(_GlassLookInherited old) => look != old.look;
}

/// Glass's settings as the phone has them: [GlassLook]'s slider, light or dark.
LiquidGlassSettings glassSettings(BuildContext context) => LiquidGlassSettings.ios27Regular(
  brightness: Palette.of(context).brightness,
  tintAmount: GlassLookScope.of(context).tint,
);

/// Glass turns solid where the system asks for more contrast or less transparency.
bool glassSolid(BuildContext context) =>
    MediaQuery.highContrastOf(context) || GlassLookScope.of(context).reduce;

/// Whether the page a widget is on is moving: its route sliding in or back, a sheet
/// or page coming over it, or the drawer pushing it aside ([EdgeBlurPause]). Effects
/// that read the screen behind them by position — the edge blur, full liquid glass —
/// read the wrong place while it moves, so they ease off until it settles.
mixin PageMotion<T extends StatefulWidget> on State<T> {
  ModalRoute<dynamic>? _motionRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == _motionRoute) return;
    _unwatch();
    _motionRoute = route
      ?..animation?.addStatusListener(_motionChanged)
      ..secondaryAnimation?.addStatusListener(_motionChanged);
  }

  void _motionChanged(AnimationStatus _) {
    if (mounted) setState(() {});
  }

  void _unwatch() {
    _motionRoute?.animation?.removeStatusListener(_motionChanged);
    _motionRoute?.secondaryAnimation?.removeStatusListener(_motionChanged);
  }

  bool get pageMoving {
    final coming = _motionRoute?.animation?.status;
    final covered = _motionRoute?.secondaryAnimation?.status;
    return EdgeBlurPause.of(context) ||
        (coming != null && coming != AnimationStatus.completed) ||
        (covered != null && covered != AnimationStatus.dismissed);
  }

  @override
  void dispose() {
    _unwatch();
    super.dispose();
  }
}

class Glass extends StatefulWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = Radii.pill,
    this.tint,
    this.padding,
    this.refract = true,
    this.clear = false,
  });

  final Widget child;

  /// Apple's clear glass rather than its regular: more of what is behind shows
  /// through, for a surface that should sit lightly over the page (the composer).
  final bool clear;

  /// Corner radius; [Radii.pill] for a capsule or circle, 0 for a full-width bar.
  final double radius;

  /// The colour the glass leans towards; the theme's glass when null.
  final Color? tint;
  final EdgeInsetsGeometry? padding;

  /// The bending lens at the rim, for a small control. A wide surface (a sheet, the
  /// composer, a field) is frosted glass without it: refraction across a large shape
  /// draws only part of it on some iPhones, the rest flat grey.
  final bool refract;

  @override
  State<Glass> createState() => _GlassState();
}

class _GlassState extends State<Glass> with PageMotion {
  Widget get child => widget.child;
  double get radius => widget.radius;
  Color? get tint => widget.tint;
  EdgeInsetsGeometry? get padding => widget.padding;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final solid = glassSolid(context);
    final held = padding == null ? child : Padding(padding: padding!, child: child);
    // While its page slides or is held aside, glass does not read what is behind it:
    // that read is not clipped to the page's rounded corners, and shows past them as a
    // pale square. For that moment it is frosted and near opaque; the glass returns as
    // the page settles.
    // Aside for the drawer the page keeps its glass (frosted, below): its corners are
    // covered there, so nothing shows past them.
    final aside = EdgeBlurPause.cornerOf(context) > 0;
    if (!solid && pageMoving && !aside) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: sheetCardColor(p).withValues(alpha: 0.94),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(radius),
            side: BorderSide(color: p.lineStrong, width: 0.5),
          ),
        ),
        child: held,
      );
    }
    if (solid) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: p.raised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
            side: BorderSide(color: p.lineStrong),
          ),
        ),
        child: held,
      );
    }
    // Apple's Liquid Glass, as iOS draws its buttons and bars: the backdrop bent through
    // a rounded bevel at the rim, frosted and lifted in the face, a glint along the edge
    // where the light falls. Glass under a [LiquidGlassLayer] (a header's buttons)
    // shares that layer's one look at what is behind; alone, it takes its own, from the
    // app's backdrop group.
    return LiquidGlass.auto(
      shape: LiquidRoundedSuperellipse(borderRadius: radius),
      settings: glassSettings(context),
      // While its page moves, the full glass would bend the screen where the page was
      // (a grey half mid swipe); the simpler glass draws where it is.
      fake: pageMoving || aside || !widget.refract || FrostedGlass.of(context),
      useBackdropGroup: true,
      // The app's light or dark, not the system's, so text on the glass reads.
      appearance: widget.clear
          ? (tint == null
                ? const LiquidGlassAppearance.ios27Clear()
                : LiquidGlassAppearance.ios27Clear(tint: tint!))
          : tint == null
          ? LiquidGlassAppearance.ios27Regular(brightness: p.brightness)
          : LiquidGlassAppearance.ios27Regular(brightness: p.brightness, tint: tint!),
      // Apple's glass lifts off the page with its rim and glint, not a drop shadow.
      shadows: const [],
      child: held,
    );
  }
}

/// Saturation ×1.6, the vibrancy behind Apple's materials.
const _saturate = <double>[
  1.4256, -0.3576, -0.0360, 0, 0, //
  -0.1072, 1.1384, -0.0360, 0, 0, //
  -0.1072, -0.3576, 1.4688, 0, 0, //
  0, 0, 0, 1, 0, //
];

/// A round glass button for a floating toolbar, as on iOS: an icon in a glass bead
/// that squashes a little under the finger.
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 44,
    this.child,
    this.outlined = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;

  /// Shown instead of [icon] (an initial, an avatar).
  final Widget? child;

  /// A hairline round the bead, for one on a plain sheet where glass alone is faint.
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: Pressable(
          enabled: onPressed != null,
          scale: 0.88,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed == null
                ? null
                : () {
                    tap();
                    onPressed!();
                  },
            // A 48-point target around the bead.
            child: SizedBox.square(
              dimension: size < 48 ? 48 : size,
              child: Center(
                // In a [GlassGroup] the group is the glass; the button is its icon.
                child: _wrapGlass(
                  context,
                  Container(
                    width: size,
                    height: size,
                    decoration: outlined
                        ? ShapeDecoration(
                            shape: CircleBorder(side: BorderSide(color: p.lineStrong)),
                          )
                        : null,
                    child: Center(
                      child: child ?? Icon(icon, size: size * 0.47, color: p.text),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Widget _wrapGlass(BuildContext context, Widget bead) =>
      context.dependOnInheritedWidgetOfExactType<_InGlassGroup>() != null
      ? bead
      : Glass(child: bead);
}

/// Buttons side by side sharing one capsule of glass, as iOS groups a toolbar's
/// buttons: one shape, not a row of separate beads.
class GlassGroup extends StatelessWidget {
  const GlassGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Glass(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: _InGlassGroup(
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

class _InGlassGroup extends InheritedWidget {
  const _InGlassGroup({required super.child});

  @override
  bool updateShouldNotify(_InGlassGroup old) => false;
}

/// A bar of glass across the top of a screen, under the status bar: clear until
/// something scrolls beneath it, then frosted with a hairline under it.
class GlassHeader extends StatelessWidget {
  const GlassHeader({super.key, required this.child, required this.frosted});
  final Widget child;
  final bool frosted;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final solid = MediaQuery.highContrastOf(context);
    return AnimatedContainer(
      duration: Motion.base,
      curve: Motion.ease,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: frosted ? p.line : p.line.withValues(alpha: 0))),
      ),
      child: ClipRect(
        child: BackdropFilter.grouped(
          enabled: frosted && !solid,
          filter: ImageFilter.compose(
            outer: ImageFilter.blur(sigmaX: 30, sigmaY: 30, tileMode: TileMode.mirror),
            inner: const ColorFilter.matrix(_saturate),
          ),
          child: AnimatedContainer(
            duration: Motion.base,
            curve: Motion.ease,
            color: frosted ? (solid ? p.bg : p.bar) : p.bg.withValues(alpha: 0),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A sheet of glass that rises from the bottom, inset from the screen's edges with
/// rounded corners, as on iOS. Takes the same arguments as [showModalBottomSheet].
Future<T?> showGlassSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
}) {
  final p = Palette.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    backgroundColor: Colors.transparent,
    elevation: 0,
    showDragHandle: false,
    barrierColor: Colors.black.withValues(alpha: p.brightness == Brightness.dark ? 0.32 : 0.12),
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 420),
      curve: Motion.sheet,
      reverseDuration: Duration(milliseconds: 260),
      reverseCurve: Curves.easeInCubic,
    ),
    builder: (context) {
      // Coloured from the theme now, so a change of light and dark shows on it too.
      final p = Palette.of(context);
      final bottom = MediaQuery.paddingOf(context).bottom;
      return Padding(
        // Floats clear of the edges; on a phone with a home bar, clear of that too.
        padding: EdgeInsets.fromLTRB(8, 0, 8, bottom > 0 ? 6 : 8),
        // A solid card with a hairline round it: reading and forms sit on it, so it is
        // not see-through; the controls on it are the glass.
        child: Material(
          color: sheetColor(p),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(Radii.sheet),
            side: BorderSide(color: p.lineStrong, width: 0.5),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _Grabber(),
                Flexible(
                  // Content laid out for the bottom edge already keeps clear of the
                  // home bar; inside the inset sheet that would double it.
                  child: MediaQuery.removePadding(
                    context: context,
                    removeBottom: bottom > 0,
                    // Its cards and fields white on the sheet's grey, as a page sheet's.
                    // Its own shared copy of what is behind its glass ([BackdropGroup]).
                    child: InSheet(
                      child: BackdropGroup(child: Builder(builder: builder)),
                    ),
                  ),
                ),
                if (bottom > 0) SizedBox(height: bottom - 14 > 8 ? bottom - 14 : 8),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      margin: const EdgeInsets.only(top: 8, bottom: 10),
      width: 36,
      height: 5,
      decoration: BoxDecoration(
        color: Palette.of(context).textFaint.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
    ),
  );
}

/// A dialog over a blurred, dimmed screen that springs in from a little smaller, as
/// an iOS alert does. Takes the same arguments as [showDialog].
Future<T?> showGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final p = Palette.of(context);
  final reduced = Motion.reduced(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: reduced ? Duration.zero : const Duration(milliseconds: 380),
    pageBuilder: (context, _, _) => Builder(builder: builder),
    transitionBuilder: (context, a, _, child) {
      final t = CurvedAnimation(parent: a, curve: Motion.spring, reverseCurve: Curves.easeIn);
      final fade = CurvedAnimation(parent: a, curve: Curves.easeOut);
      return Stack(
        children: [
          // The screen behind goes soft and dim as the alert arrives.
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: fade,
                builder: (context, _) => BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 8 * fade.value, sigmaY: 8 * fade.value),
                  child: ColoredBox(
                    color: Colors.black.withValues(
                      alpha: (p.brightness == Brightness.dark ? 0.5 : 0.25) * fade.value,
                    ),
                  ),
                ),
              ),
            ),
          ),
          FadeTransition(
            opacity: fade,
            child: ScaleTransition(scale: Tween(begin: 1.12, end: 1.0).animate(t), child: child),
          ),
        ],
      );
    },
  );
}

/// One choice in an [showActions] sheet.
class SheetAction<T> {
  const SheetAction(this.value, this.label, this.icon, {this.danger = false});
  final T value;
  final String label;
  final IconData icon;
  final bool danger;
}

/// A short menu of choices about one thing — pin, rename, delete — in a glass sheet,
/// headed by what it is about.
Future<T?> showActions<T>(
  BuildContext context, {
  required String title,
  required List<SheetAction<T>> actions,
}) => showGlassSheet<T>(
  context: context,
  builder: (context) {
    final p = Palette.of(context);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
            child: Text(
              title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textDim, fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
          for (final a in actions)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              minTileHeight: 54,
              leading: Icon(a.icon, color: a.danger ? p.danger : p.text),
              title: Text(
                a.label,
                style: TextStyle(
                  color: a.danger ? p.danger : p.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w500,
                ),
              ),
              onTap: () {
                tap();
                Navigator.pop(context, a.value);
              },
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  },
);

/// Asks before something that cannot be undone. True when the person agreed.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  String? message,
  required String action,
  bool danger = true,
}) async {
  final sure = await showGlassDialog<bool>(
    context: context,
    builder: (context) {
      final p = Palette.of(context);
      return AlertDialog(
        title: Text(title),
        content: message == null ? null : Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              action,
              style: TextStyle(color: danger ? p.danger : p.text, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      );
    },
  );
  return sure ?? false;
}

/// Reports its child's height as it changes — so a list can leave room for the glass
/// that floats over its end.
class MeasureHeight extends StatefulWidget {
  const MeasureHeight({super.key, required this.child, required this.onChange});
  final Widget child;
  final ValueChanged<double> onChange;

  @override
  State<MeasureHeight> createState() => _MeasureHeightState();
}

class _MeasureHeightState extends State<MeasureHeight> {
  double? _last;

  @override
  Widget build(BuildContext context) => NotificationListener<SizeChangedLayoutNotification>(
    onNotification: (_) {
      _report();
      return true;
    },
    child: SizeChangedLayoutNotifier(child: widget.child),
  );

  @override
  void initState() {
    super.initState();
    _report();
  }

  void _report() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final h = context.size?.height;
      if (h != null && h != _last) {
        _last = h;
        widget.onChange(h);
      }
    });
  }
}

/// Where content meets a screen's edge it goes out of focus under the header and the
/// foot, as Claude's does: the blur deepens towards the edge, with only a light veil of
/// the page's colour over it, so there's no hard line and no dark band. [topClear] and
/// [bottomClear] are the room the header and foot take; the blur runs [topFade] and
/// [bottomFade] beyond them. Touches pass straight through.
class SoftEdges extends StatelessWidget {
  const SoftEdges({
    super.key,
    required this.child,
    this.topClear = 0,
    this.bottomClear = 0,
    this.topFade = 28,
    this.bottomFade = 28,
    this.top = true,
    this.bottom = true,
    this.color,
    this.overSheet = false,
  });

  /// Under a floating sheet header: the real blur, as at a page's top, rather than a
  /// sheet's thin fade.
  final bool overSheet;

  final Widget child;
  final double topClear;
  final double bottomClear;
  final double topFade;
  final double bottomFade;
  final bool top;
  final bool bottom;

  /// The veil's colour; the page's background when null.
  final Color? color;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(child: child),
      if (top)
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: _EdgeBlur(
            height: topClear + topFade,
            top: true,
            color: color,
            veil: topClear == 0 && !overSheet ? 1 : 0.8,
            overSheet: overSheet,
          ),
        ),
      if (bottom)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _EdgeBlur(height: bottomClear + bottomFade, top: false, color: color),
        ),
    ],
  );
}

class _EdgeBlur extends StatefulWidget {
  const _EdgeBlur({
    required this.height,
    required this.top,
    this.color,
    this.veil = 0.8,
    this.overSheet = false,
  });
  final bool overSheet;
  final double height;
  final bool top;
  final Color? color;

  /// How much of the page's colour lies over the very edge.
  final double veil;

  @override
  State<_EdgeBlur> createState() => _EdgeBlurState();
}

/// The progressive blur (`shaders/edge_blur.frag`), loaded once for every edge.
final Future<FragmentProgram?> _edgeProgram = ImageFilter.isShaderFilterSupported
    ? FragmentProgram.fromAsset('shaders/edge_blur.frag')
          .then<FragmentProgram?>((p) => p, onError: (Object _) => null)
    : Future.value();

class _EdgeBlurState extends State<_EdgeBlur> {
  FragmentShader? _shader;

  /// Where the band is on the screen, in pixels: the shader reads the whole screen
  /// behind it, so it needs to know which part of it is the band.
  Rect? _onScreen;

  @override
  void initState() {
    super.initState();
    _edgeProgram.then((program) {
      if (program != null && mounted) setState(() => _shader = program.fragmentShader());
    });
  }

  // The page's route, watched so the blur steps aside while the page moves.
  ModalRoute<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == _route) return;
    _route?.animation?.removeStatusListener(_moved);
    _route?.secondaryAnimation?.removeStatusListener(_moved);
    _route = route
      ?..animation?.addStatusListener(_moved)
      ..secondaryAnimation?.addStatusListener(_moved);
  }

  void _moved(AnimationStatus _) {
    if (mounted) setState(() {});
  }

  /// The keyboard's height when last built, and whether it is still moving: while it
  /// slides the page re-lays out every frame, and re-measuring and rebuilding the blur
  /// each time too is what made opening it stutter.
  double? _inset;
  bool _keyboard = false;
  Timer? _keyboardStill;

  void _watchKeyboard() {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset == _inset) return;
    final first = _inset == null;
    _inset = inset;
    if (first) return;
    _keyboard = true;
    _keyboardStill?.cancel();
    _keyboardStill = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _keyboard = false);
    });
  }

  /// The shader reads the screen where the band was last measured; while the page is
  /// moving — sliding in or back, under a sheet, aside for the drawer — that is not
  /// where it is, so the band keeps its tint and drops the blur until it settles.
  bool get _moving {
    final route = _route;
    final coming = route?.animation?.status;
    final covered = route?.secondaryAnimation?.status;
    return _keyboard ||
        EdgeBlurPause.of(context) ||
        (coming != null && coming != AnimationStatus.completed) ||
        (covered != null && covered != AnimationStatus.dismissed);
  }

  @override
  void dispose() {
    _route?.animation?.removeStatusListener(_moved);
    _route?.secondaryAnimation?.removeStatusListener(_moved);
    _keyboardStill?.cancel();
    _shader?.dispose();
    super.dispose();
  }

  void _measure() {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final at = box.localToGlobal(Offset.zero) * ratio;
    final rect = at & (box.size * ratio);
    if (rect != _onScreen) setState(() => _onScreen = rect);
  }

  @override
  Widget build(BuildContext context) {
    // On a sheet, a thin fade of the sheet's own colour and no blur: a blur there reads
    // past its band, into the dimmed page outside the sheet, and smears it dark.
    final sheet = InSheet.of(context) && !widget.overSheet;
    if (sheet) {
      final sheet = sheetColor(Palette.of(context));
      return IgnorePointer(
        child: SizedBox(
          // Under a bar, only a hairline of fade: deeper, it would wash out the top of
          // the first card at rest.
          height: math.min(widget.height, 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: widget.top ? Alignment.topCenter : Alignment.bottomCenter,
                end: widget.top ? Alignment.bottomCenter : Alignment.topCenter,
                colors: [sheet, sheet.withValues(alpha: 0.85), sheet.withValues(alpha: 0)],
                stops: const [0, 0.45, 1],
              ),
            ),
          ),
        ),
      );
    }
    final p = Palette.of(context);
    // On a sheet's glass a band of the page's colour would show: no veil there.
    final tint = widget.overSheet
        ? sheetColor(p)
        : (InSheet.of(context) ? Colors.transparent : (widget.color ?? p.bg));
    final from = widget.top ? Alignment.topCenter : Alignment.bottomCenter;
    final to = widget.top ? Alignment.bottomCenter : Alignment.topCenter;
    final solid = MediaQuery.highContrastOf(context);
    _watchKeyboard();
    // Re-measured once things are still; it changes only when the page moves.
    final moving = _moving;
    if (!moving) WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final shader = _shader;
    final band = _onScreen;
    final veil = solid ? 0.97 : widget.veil;
    return IgnorePointer(
      child: SizedBox(
        height: widget.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!solid && shader != null && band != null && !moving && !sheet)
              // Its own copy of the screen, not the page's shared one: the shader finds its
              // band by where it is on the whole screen.
              ClipRect(
                child: BackdropFilter(
                  filter: ImageFilter.shader(
                    shader
                      ..setFloat(2, band.top)
                      ..setFloat(3, band.bottom)
                      ..setFloat(4, 14 * MediaQuery.devicePixelRatioOf(context))
                      ..setFloat(5, widget.top ? 1 : 0),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: from,
                  end: to,
                  colors: [
                    tint.withValues(alpha: veil),
                    tint.withValues(alpha: veil * (solid ? 0.9 : 0.7)),
                    tint.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.55, 1],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where a screen's floating header starts. Under the Dynamic Island the status bar's
/// area is taller than what the island takes, so the header rises into the slack, just
/// clear of the island, and the page gets the room; elsewhere it sits under the bar.
double headerTop(BuildContext context) {
  final top = MediaQuery.paddingOf(context).top;
  return top >= 50 ? top - 10 : top;
}

/// The colour of a pop-up card, as iOS's grouped sheets are: grey with white cards on it
/// in light, dark grey with lighter cards in dark ([sheetCardColor]).
Color sheetColor(Palette p) =>
    p.brightness == Brightness.dark ? const Color(0xFF1C1C1E) : const Color(0xFFF2F2F7);

/// A card's face on a sheet.
Color sheetCardColor(Palette p) =>
    p.brightness == Brightness.dark ? const Color(0xFF2C2C2E) : const Color(0xFFFFFFFF);

/// Closes the pop-up page [context] is in — the whole sheet, from however deep in it —
/// with [result] for whoever opened it.
void closeSheet<T>(BuildContext context, [T? result]) =>
    Navigator.of(context, rootNavigator: true).pop(result);

/// A page that rises from the bottom as a card: solid, rounded as iOS's sheets are, a
/// hairline along its top, dragged down to close, the page under it dimmed and still.
/// Pages it opens come up over it, and back returns to it; popping its page returns a
/// value to the caller.
Future<T?> showPageSheet<T>(
  BuildContext context,
  Widget Function(BuildContext context, ScrollController controller) builder,
) {
  final p = Palette.of(context);
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    elevation: 0,
    // A light dim, as iOS's sheets have: the page behind stays readable.
    barrierColor: Colors.black.withValues(alpha: p.brightness == Brightness.dark ? 0.32 : 0.12),
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 420),
      curve: Motion.sheet,
      reverseDuration: Duration(milliseconds: 260),
      reverseCurve: Curves.easeInCubic,
    ),
    builder: (context) {
      final theme = Theme.of(context);
      // Coloured here, not when shown, so it follows a change of light and dark made
      // on it (Settings → Appearance).
      final p = Palette.of(context);
      return Padding(
        // Room above the card, as iOS leaves, so it reads as one.
        padding: const EdgeInsets.only(top: 10),
        child: Material(
          color: sheetColor(p),
          shape: RoundedSuperellipseBorder(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
            side: BorderSide(color: p.lineStrong, width: 0.5),
          ),
          clipBehavior: Clip.antiAlias,
          // The handle on the card itself, over its header.
          child: Stack(
            children: [
              InSheet(
                child: Theme(
                  data: theme.copyWith(
                    scaffoldBackgroundColor: Colors.transparent,
                    appBarTheme: theme.appBarTheme.copyWith(backgroundColor: Colors.transparent),
                  ),
                  // Its own navigator: pages it opens stay inside it ([closeSheet]).
                  child: BackdropGroup(
                    child: Navigator(
                      onGenerateRoute: (_) =>
                          MaterialPageRoute<void>(builder: (_) => _SheetPage(builder: builder)),
                    ),
                  ),
                ),
              ),
              const Positioned(top: 0, left: 0, right: 0, child: IgnorePointer(child: _Grabber())),
            ],
          ),
        ),
      );
    },
  );
}

/// Owns the scroll controller a sheet's page is given.
class _SheetPage extends StatefulWidget {
  const _SheetPage({required this.builder});
  final Widget Function(BuildContext context, ScrollController controller) builder;

  @override
  State<_SheetPage> createState() => _SheetPageState();
}

class _SheetPageState extends State<_SheetPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _scroll);
}

/// Marks a page shown as a sheet: it sits on glass, so its edges keep no colour band.
class InSheet extends InheritedWidget {
  const InSheet({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InSheet>() != null;

  @override
  bool updateShouldNotify(InSheet old) => false;
}

/// Over a page that is being moved by something other than its route — the drawer
/// sliding it aside — so its edges keep their tint and drop the blur until it settles.
class EdgeBlurPause extends InheritedWidget {
  const EdgeBlurPause({super.key, required this.paused, this.corner = 0, required super.child});
  final bool paused;

  /// How round the page's corners are while it is aside: the blur at its edges rounds
  /// its own to match, as iOS does not clip a blur this deep in to the page's shape.
  final double corner;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EdgeBlurPause>()?.paused ?? false;

  static double cornerOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EdgeBlurPause>()?.corner ?? 0;

  @override
  bool updateShouldNotify(EdgeBlurPause old) => paused != old.paused || corner != old.corner;
}

/// The glass buttons of one header share one look at what is behind them, as iOS's
/// toolbar glass does, instead of each taking its own: one copy of the screen a frame
/// rather than one a button.
class HeaderGlass extends StatefulWidget {
  const HeaderGlass({super.key, required this.child});
  final Widget child;

  @override
  State<HeaderGlass> createState() => _HeaderGlassState();
}

class _HeaderGlassState extends State<HeaderGlass> with PageMotion {
  Widget get child => widget.child;

  @override
  Widget build(BuildContext context) {
    // While the page moves its glass reads nothing behind it ([Glass]), nor does this.
    final aside = EdgeBlurPause.cornerOf(context) > 0;
    if (glassSolid(context) || (pageMoving && !aside)) return child;
    return LiquidGlassLayer(
      settings: glassSettings(context),
      fake: pageMoving || aside || FrostedGlass.of(context),
      defaultAppearance: LiquidGlassAppearance.ios27Regular(
        brightness: Palette.of(context).brightness,
      ),
      useBackdropGroup: true,
      child: child,
    );
  }
}

/// The way back from a page, as a round button of liquid glass: what every page's bar
/// leads with, as the main pages' floating headers do. Nothing where there is nowhere
/// to go back to.
class GlassBack extends StatelessWidget {
  const GlassBack({super.key});

  @override
  Widget build(BuildContext context) {
    if (!(ModalRoute.of(context)?.canPop ?? false)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 10),
      child: GlassButton(
        icon: Ic.arrowBack,
        tooltip: 'Back',
        onPressed: () => Navigator.of(context).maybePop(),
      ),
    );
  }
}

/// A pop-up page's header, as iOS's sheets have: a round close button, the title in
/// the middle, and an action on the right where there is one.
class SheetHeader extends StatelessWidget implements PreferredSizeWidget {
  const SheetHeader({super.key, required this.title, this.action, this.onClose});
  final String title;

  /// A round button on the right ("About", "Create").
  final Widget? action;

  /// Instead of closing the sheet: going back a step inside it.
  final VoidCallback? onClose;

  @override
  Size get preferredSize => const Size.fromHeight(68);

  @override
  Widget build(BuildContext context) => AppBar(
    primary: false,
    toolbarHeight: 68,
    centerTitle: true,
    automaticallyImplyLeading: false,
    // It floats: the page scrolls up under it, into the blur at the sheet's top.
    backgroundColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    scrolledUnderElevation: 0,
    leadingWidth: 68,
    leading: Padding(
      padding: const EdgeInsets.only(left: 12),
      child: GlassButton(
        outlined: true,
        icon: onClose == null ? Ic.close : Ic.arrowBack,
        tooltip: onClose == null ? 'Close' : 'Back',
        onPressed: onClose ?? () => closeSheet<void>(context),
      ),
    ),
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    actions: [
      if (action != null) Padding(padding: const EdgeInsets.only(right: 12), child: action),
    ],
  );
}

/// A page of grouped settings or details, as iOS draws them: a grey page with white
/// cards and fields on it (dark grey and lighter cards in dark), and a thin fade under
/// its bar rather than a blur. The same look as a pop-up page ([InSheet]).
class GroupedPage extends StatelessWidget {
  const GroupedPage({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ground = sheetColor(Palette.of(context));
    return InSheet(
      child: Theme(
        data: theme.copyWith(
          scaffoldBackgroundColor: ground,
          appBarTheme: theme.appBarTheme.copyWith(backgroundColor: ground),
        ),
        child: child,
      ),
    );
  }
}

/// Glass under it draws frosted — blurred, tinted, its rim — without bending the light
/// at the edge: for glass that fades or slides with what it is on (the drawer), where
/// the bending lens draws dark.
class FrostedGlass extends InheritedWidget {
  const FrostedGlass({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FrostedGlass>() != null;

  @override
  bool updateShouldNotify(FrostedGlass old) => false;
}
