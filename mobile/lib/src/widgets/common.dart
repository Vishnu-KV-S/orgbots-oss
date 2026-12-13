import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'glass.dart';
import 'motion.dart';

void tap() => HapticFeedback.selectionClick();

enum ButtonKind { primary, secondary, ghost, danger }

/// The app's one button: a pill with a spinner while [busy]. The primary one is filled,
/// as iOS's prominent buttons are, and so is a danger one; a secondary one is liquid
/// glass.
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = ButtonKind.primary,
    this.icon,
    this.busy = false,
    this.expand = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final ButtonKind kind;
  final IconData? icon;
  final bool busy;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final bg = switch (kind) {
      ButtonKind.primary => p.accent,
      ButtonKind.ghost => Colors.transparent,
      _ => p.raised,
    };
    final fg = switch (kind) {
      ButtonKind.primary => p.onAccent,
      ButtonKind.danger => p.danger,
      _ => p.text,
    };
    final enabled = onPressed != null && !busy;
    final child = busy
        ? SizedBox.square(
            key: const ValueKey('busy'),
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: fg),
          )
        : Row(
            key: const ValueKey('label'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: 19, color: fg), const SizedBox(width: 8)],
              Flexible(
                // Wraps to a second line before it would cut a label short (very
                // large text on a small phone).
                child: Text(
                  label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
            ],
          );
    // Red on glass reads too faintly: a danger button stays solid.
    final glass = kind == ButtonKind.secondary;
    Widget button = Material(
      color: glass ? Colors.transparent : bg,
      shape: StadiumBorder(
        side: kind == ButtonKind.ghost ? BorderSide(color: p.lineStrong) : BorderSide.none,
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: enabled
            ? () {
                tap();
                onPressed!();
              }
            : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: 52, minWidth: expand ? double.infinity : 0),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
            child: Center(
              widthFactor: 1,
              // Label and spinner trade places with a quick cross-fade.
              child: AnimatedSwitcher(duration: Motion.fast, child: child),
            ),
          ),
        ),
      ),
    );
    if (glass) {
      // Denser than a floating button's glass, so its label reads on any card.
      button = Glass(tint: p.raised.withValues(alpha: 0.85), refract: false, child: button);
    }
    return AnimatedOpacity(
      opacity: onPressed == null ? 0.4 : 1,
      duration: Motion.base,
      child: Pressable(enabled: enabled, scale: 0.96, child: button),
    );
  }
}

/// A round icon button, filled when [filled].
class RoundIcon extends StatelessWidget {
  const RoundIcon({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.tooltip,
    this.filled = false,
    this.size = 40,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String tooltip;
  final bool filled;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // The circle is [size]; the target around it is at least 48 points, as both
    // platforms' guidelines ask.
    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: size < 48 ? 48 : size,
        child: Center(
          child: Pressable(
            scale: 0.88,
            child: Material(
              color: filled ? p.raised : Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  tap();
                  onPressed();
                },
                child: SizedBox.square(
                  dimension: size,
                  child: Icon(icon, size: size * 0.55, color: p.text),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.error = true});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.md)),
      child: Text(
        text,
        style: TextStyle(
          color: error ? p.danger : p.textDim,
          fontSize: 14,
          fontWeight: FontWeight.w500,
          height: 1.4,
        ),
      ),
    );
  }
}

/// A small uppercase section heading.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    // Quiet and in sentence case, over its card, as iOS's grouped lists now have them.
    padding: const EdgeInsets.only(top: 22, bottom: 8, left: 6),
    child: Text(text, style: TextStyle(color: Palette.of(context).textDim, fontSize: 14)),
  );
}

InputDecoration fieldDecoration(BuildContext context, {String? hint, bool pill = false}) {
  final p = Palette.of(context);
  // Borderless and filled, as iOS draws its fields; a ring appears while typing. A pill
  // (a search field) has no fill: it sits in liquid glass ([GlassField]).
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(pill ? Radii.pill : Radii.md),
    borderSide: BorderSide(color: p.raised.withValues(alpha: 0)),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: p.textFaint),
    filled: !pill,
    // White on a sheet's grey, as iOS's grouped forms are.
    fillColor: InSheet.of(context) ? sheetCardColor(p) : p.raised,
    contentPadding: EdgeInsets.symmetric(horizontal: pill ? 20 : 16, vertical: 15),
    border: border,
    enabledBorder: border,
    focusedBorder: border.copyWith(borderSide: BorderSide(color: p.lineStrong, width: 1.5)),
  );
}

/// Keeps a column of content at a readable width on tablets and in landscape,
/// centred, the way a chat app does; on a phone it changes nothing.
class Readable extends StatelessWidget {
  const Readable({super.key, required this.child, this.maxWidth = 720});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// Whether the keyboard is up, for a screen that only needs to know that: reading its
/// height from [MediaQuery] rebuilds the screen on every frame of the keyboard sliding
/// in, where this rebuilds once as it starts to show and once as it is gone.
mixin KeyboardWatch<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  bool keyboardUp = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    keyboardUp = View.of(context).viewInsets.bottom > 0;
  }

  @override
  void didChangeMetrics() {
    final up = View.of(context).viewInsets.bottom > 0;
    if (up != keyboardUp) setState(() => keyboardUp = up);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// A search field in a capsule of liquid glass, as iOS 27 draws them. Give the field a
/// `fieldDecoration(..., pill: true)`.
class GlassField extends StatelessWidget {
  const GlassField({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Glass(refract: false, child: child);
}

/// A [glassCard] that answers a touch: its rows' and its own press highlight show on
/// the card, clipped to its corners.
class GlassCard extends StatelessWidget {
  const GlassCard({super.key, required this.child, this.strong = false});
  final Widget child;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // On a sheet, white (or lighter) cards on its grey, as iOS's grouped lists are.
    final card = glassCard(
      p,
      strong: strong,
      face: InSheet.of(context) && !strong ? sheetCardColor(p) : null,
    );
    return Material(
      type: MaterialType.transparency,
      shape: card.shape,
      clipBehavior: Clip.antiAlias,
      child: Ink(decoration: card, child: child),
    );
  }
}
