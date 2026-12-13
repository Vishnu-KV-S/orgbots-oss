import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import 'widgets/glass.dart';
import 'widgets/motion.dart';

/// Design tokens, mirroring `ui/styles/tokens.css`: minimal, cool and quiet. Neutrals
/// with a faint blue undertone, ranked by brightness, and one hue in the chrome,
/// [signal], an ice blue spent sparingly (the text cursor, a live state); everything
/// else that has colour is an agent. The dark theme is all but black, the way an OLED
/// phone wants it; light is the same ranking inverted. Bars, sheets and floating controls are glass ([glass], [bar],
/// [sheet]): translucent tints that `Glass` blurs what is behind through.
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.bg,
    required this.surface,
    required this.raised,
    required this.pressed,
    required this.line,
    required this.lineStrong,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.accent,
    required this.onAccent,
    required this.signal,
    required this.bubble,
    required this.danger,
    required this.glass,
    required this.bar,
    required this.sheet,
    required this.drawer,
    required this.brightness,
  });

  final Color bg;
  final Color surface;
  final Color raised;
  final Color pressed;
  final Color line;
  final Color lineStrong;
  final Color text;
  final Color textDim;
  final Color textFaint;

  /// Emphasis — the send button, a live card's border: near-white on dark.
  final Color accent;
  final Color onAccent;

  /// The one hue in the chrome, as the web's `--signal`: the text cursor and selection,
  /// a live state. Spent sparingly.
  final Color signal;
  final Color bubble;
  final Color danger;

  /// Floating glass — the composer, tab bar, toolbar buttons.
  final Color glass;

  /// A frosted bar across the screen's top, once something scrolls under it.
  final Color bar;

  /// A sheet's glass: denser, so what is written on it reads first.
  final Color sheet;

  /// Under the page, where the drawer is uncovered as the page slides aside.
  final Color drawer;
  final Brightness brightness;

  static const dark = Palette(
    bg: Color(0xFF050608),
    surface: Color(0xFF191C24),
    raised: Color(0xFF20242D),
    pressed: Color(0xFF323744),
    line: Color(0xFF232731),
    lineStrong: Color(0xFF373D4A),
    text: Color(0xFFE9ECF2),
    textDim: Color(0xFFA9B0BE),
    // At least 4.5:1 (WCAG AA) on every dark surface, even the faintest text.
    textFaint: Color(0xFF8D95A5),
    accent: Color(0xFFE9ECF2),
    onAccent: Color(0xFF050608),
    signal: Color(0xFF8EC5FF),
    bubble: Color(0xFF232731),
    danger: Color(0xFFFF6B5E),
    glass: Color(0x7A272B35),
    bar: Color(0xD9050608),
    sheet: Color(0xD9191C24),
    drawer: Color(0xFF0C0E13),
    brightness: Brightness.dark,
  );

  static const light = Palette(
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFF1F3F7),
    raised: Color(0xFFECEFF4),
    pressed: Color(0xFFE1E5EC),
    line: Color(0xFFE3E7EE),
    lineStrong: Color(0xFFCBD2DD),
    text: Color(0xFF080B10),
    textDim: Color(0xFF475161),
    // At least 4.5:1 (WCAG AA) on every light surface.
    textFaint: Color(0xFF555D6C),
    accent: Color(0xFF161B24),
    onAccent: Color(0xFFFFFFFF),
    signal: Color(0xFF2F7FE0),
    bubble: Color(0xFFEEF1F5),
    danger: Color(0xFFB42318),
    glass: Color(0x99FFFFFF),
    bar: Color(0xE0FFFFFF),
    sheet: Color(0xE6F7F8FA),
    drawer: Color(0xFFF3F5F8),
    brightness: Brightness.light,
  );

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < 0.5 ? this : (other ?? this);
}

ThemeData themeFor(Palette p) {
  final apple = switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => true,
    _ => false,
  };
  final base = ThemeData(
    brightness: p.brightness,
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: p.brightness,
      surface: p.bg,
      primary: p.accent,
      onPrimary: p.onAccent,
      error: p.danger,
    ),
  );
  return base.copyWith(
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    extensions: [p],
    // Every tap answers: on iOS with a soft wash alone, as its own controls do; on
    // Android with a quiet ripple.
    splashFactory: apple ? NoSplash.splashFactory : InkRipple.splashFactory,
    splashColor: p.text.withValues(alpha: 0.05),
    highlightColor: p.text.withValues(alpha: 0.07),
    dividerColor: p.line,
    // The system face (San Francisco on iOS) with its tighter tracking at size.
    textTheme: base.textTheme
        .copyWith(
          headlineLarge: base.textTheme.headlineLarge?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.8,
          ),
          headlineMedium: base.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
          ),
          titleLarge: base.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: -0.4,
          ),
          bodyLarge: base.textTheme.bodyLarge?.copyWith(letterSpacing: -0.2),
        )
        .apply(bodyColor: p.text, displayColor: p.text),
    iconTheme: IconThemeData(color: p.text),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: p.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: base.textTheme.titleMedium!.copyWith(
        color: p.text,
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: p.text,
      titleTextStyle: base.textTheme.bodyLarge!.copyWith(
        color: p.text,
        fontSize: 16.5,
        letterSpacing: -0.2,
      ),
      minLeadingWidth: 28,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.text,
        textStyle: base.textTheme.labelLarge!.copyWith(fontSize: 16, fontWeight: FontWeight.w600),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.text,
        side: BorderSide(color: p.lineStrong),
        shape: const StadiumBorder(),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.raised,
      selectedColor: p.accent,
      side: BorderSide.none,
      shape: const StadiumBorder(),
      labelStyle: base.textTheme.labelLarge!.copyWith(
        color: p.text,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
      secondaryLabelStyle: base.textTheme.labelLarge!.copyWith(
        color: p.onAccent,
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      checkmarkColor: p.onAccent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: Colors.black.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.lg),
        side: BorderSide(color: p.line),
      ),
      textStyle: base.textTheme.bodyLarge!.copyWith(color: p.text, fontSize: 16),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(p.textFaint.withValues(alpha: 0.5)),
      radius: const Radius.circular(Radii.pill),
      thickness: const WidgetStatePropertyAll(3),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: p.lineStrong,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
      ),
    ),
    // An alert is a rounded card over a blurred screen (`showGlassDialog`).
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sheet)),
      titleTextStyle: base.textTheme.titleLarge!.copyWith(
        color: p.text,
        fontSize: 19,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
      contentTextStyle: base.textTheme.bodyMedium!.copyWith(
        color: p.textDim,
        fontSize: 15.5,
        height: 1.4,
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
    ),
    // A dark pill on light, a light pill on dark — as on the web.
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.text,
      contentTextStyle: base.textTheme.bodyMedium!.copyWith(
        color: p.bg,
        fontSize: 14.5,
        fontWeight: FontWeight.w500,
      ),
      actionTextColor: p.bg,
      behavior: SnackBarBehavior.floating,
      shape: const StadiumBorder(),
      elevation: 10,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
    ),
    // Each platform's own way of moving between screens: the iOS slide (with its
    // edge swipe back) on Apple devices, the forward fade-and-slide on Android.
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: RoundedPageTransitionsBuilder(),
        TargetPlatform.macOS: RoundedPageTransitionsBuilder(),
      },
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.signal,
      selectionColor: p.signal.withValues(alpha: 0.3),
      selectionHandleColor: p.signal,
    ),
    // Monochrome switches, iOS-shaped on iOS (`Switch.adaptive`): ink on light, light
    // on dark, a white thumb when off.
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? p.onAccent : Colors.white,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? p.accent
            : (p.brightness == Brightness.dark ? const Color(0xFF363B47) : const Color(0xFFDFE3EA)),
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    adaptations: const [_KeepSwitchTheme()],
    // Something under way is a live state: the signal's.
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.signal),
  );
}

/// Keeps the app's own switch colours on iOS, where an adaptive switch would
/// otherwise swap them for the system green.
class _KeepSwitchTheme extends Adaptation<SwitchThemeData> {
  const _KeepSwitchTheme();
}

/// The serif for greetings and other large display lines, as Claude sets its own; the
/// rest of the app stays in the system face.
TextStyle display(Palette p, {double size = 30}) => TextStyle(
  fontFamily: 'InstrumentSerif',
  color: p.text,
  fontSize: size,
  height: 1.15,
  letterSpacing: -0.2,
);

/// Radii, as on the web: small, standard, large, sheets, and pills. Corners are
/// continuous on iOS, so the larger ones run a little rounder than the web's.
class Radii {
  static const sm = 10.0;
  static const md = 14.0;
  static const lg = 26.0;
  static const sheet = 38.0;

  /// A recent iPhone's screen corners: what a page moving across it is rounded to.
  static const screen = 60.0;
  static const pill = 999.0;
}

/// iOS's slide between pages, without its shadow or dimming: the new page comes in
/// from the right over the old one, which drifts a third of the way left. The page in
/// motion is a solid card with the phone's rounded corners and a hairline round it,
/// over the page it covers or uncovers; at rest nothing is rounded or outlined.
class RoundedPageTransitionsBuilder extends PageTransitionsBuilder {
  const RoundedPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // Under a finger the page follows it exactly; let go, it eases.
    final linear = route.popGestureInProgress;
    final coming = linear
        ? animation
        : CurvedAnimation(
            parent: animation,
            curve: Curves.fastEaseInToSlowEaseOut,
            reverseCurve: Curves.fastEaseInToSlowEaseOut.flipped,
          );
    final going = linear
        ? secondaryAnimation
        : CurvedAnimation(
            parent: secondaryAnimation,
            curve: Curves.fastEaseInToSlowEaseOut,
            reverseCurve: Curves.fastEaseInToSlowEaseOut.flipped,
          );
    return SlideTransition(
      position: Tween(
        begin: const Offset(-1 / 3, 0),
        end: Offset.zero,
      ).animate(ReverseAnimation(going)),
      child: SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(coming),
        child: _RoundWhileMoving(
          animation: animation,
          secondary: secondaryAnimation,
          child: route.fullscreenDialog ? child : _SwipeBack(route: route, child: child),
        ),
      ),
    );
  }
}

class _RoundWhileMoving extends StatelessWidget {
  const _RoundWhileMoving({required this.animation, required this.secondary, required this.child});
  final Animation<double> animation;
  final Animation<double> secondary;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondary]),
      // The same tree moving or still, so the page keeps its state; only the clip,
      // the fill and the outline change.
      builder: (context, page) {
        // Only the page in motion is a card. The one under it stays the whole screen,
        // square: rounded too, its corners would open onto the black behind both.
        final moving = animation.value < 1;
        final shape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(moving ? Radii.screen : 0),
          side: moving ? BorderSide(color: p.lineStrong, width: 0.5) : BorderSide.none,
        );
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(shape: shape),
          child: ClipPath(
            clipper: ShapeBorderClipper(shape: shape),
            clipBehavior: moving ? Clip.antiAlias : Clip.none,
            // Its glass and blurs share one copy of what is behind them a frame — this
            // page's own, so during a slide neither page reads the other's.
            child: BackdropGroup(
              // Inside a sheet, the sheet's grey: its pages slide on its own colour.
              child: ColoredBox(color: InSheet.of(context) ? sheetColor(p) : p.bg, child: page),
            ),
          ),
        );
      },
      child: child,
    );
  }
}

/// Back by a swipe right from anywhere on the page, not only its left edge, as in
/// Claude and Safari. It drives the route's own transition, so the page follows the
/// finger and the one under it comes back into place.
class _SwipeBack extends StatefulWidget {
  const _SwipeBack({required this.route, required this.child});
  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_SwipeBack> createState() => _SwipeBackState();
}

class _SwipeBackState extends State<_SwipeBack> {
  late final _recognizer = RightwardDragRecognizer(debugOwner: this)
    ..onStart = _start
    ..onUpdate = _update
    ..onEnd = _end
    ..onCancel = _cancel;
  bool _dragging = false;

  // The route's own controller, as Cupertino's edge swipe drives it.
  // ignore: invalid_use_of_protected_member
  AnimationController get _controller => widget.route.controller!;

  @override
  void dispose() {
    _recognizer.dispose();
    super.dispose();
  }

  void _down(PointerDownEvent event) {
    if (widget.route.popGestureEnabled) _recognizer.addPointer(event);
  }

  void _start(DragStartDetails _) {
    _dragging = true;
    widget.route.navigator?.didStartUserGesture();
  }

  void _update(DragUpdateDetails d) {
    if (_dragging) _controller.value -= d.primaryDelta! / context.size!.width;
  }

  void _end(DragEndDetails d) => _settle(d.velocity.pixelsPerSecond.dx / context.size!.width);

  void _cancel() => _settle(0);

  /// Back if flung right or let go past halfway; otherwise the page springs home.
  void _settle(double velocity) {
    if (!_dragging) return;
    _dragging = false;
    final navigator = widget.route.navigator;
    final controller = _controller;
    final back = velocity.abs() >= 1 ? velocity > 0 : controller.value < 0.5;
    const curve = Curves.fastLinearToSlowEaseIn;
    if (back) {
      navigator?.pop();
      if (controller.isAnimating) {
        controller.animateBack(
          0,
          duration: Duration(milliseconds: (300 * controller.value).round().clamp(80, 300)),
          curve: curve,
        );
      }
    } else {
      controller.animateTo(
        1,
        duration: Duration(milliseconds: (300 * (1 - controller.value)).round().clamp(80, 300)),
        curve: curve,
      );
    }
    if (controller.isAnimating) {
      late final AnimationStatusListener done;
      done = (status) {
        navigator?.didStopUserGesture();
        controller.removeStatusListener(done);
      };
      controller.addStatusListener(done);
    } else {
      navigator?.didStopUserGesture();
    }
  }

  @override
  Widget build(BuildContext context) =>
      Listener(onPointerDown: _down, behavior: HitTestBehavior.translucent, child: widget.child);
}

/// A card in the glass style, without sampling what is behind it: the continuous
/// corners iOS draws, a face that is a touch brighter where the light falls (the top),
/// and a hairline rim. Content sits on it, so it is solid; the liquid glass is kept for
/// the controls that float over content. [strong] for one that asks for attention.
ShapeDecoration glassCard(Palette p, {bool strong = false, double radius = Radii.lg, Color? face}) {
  final dark = p.brightness == Brightness.dark;
  face ??= strong ? p.raised : p.surface;
  return ShapeDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color.lerp(face, Colors.white, dark ? 0.035 : 0.55)!, face],
    ),
    shape: RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(
        color: strong
            ? p.lineStrong
            : (dark ? Colors.white.withValues(alpha: 0.09) : Colors.black.withValues(alpha: 0.07)),
        width: 0.5,
      ),
    ),
  );
}
