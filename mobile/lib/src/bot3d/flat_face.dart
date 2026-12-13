import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';

Color hexColor(Object? hex, [Color fallback = const Color(0xFF2B49A3)]) {
  if (hex is! String) return fallback;
  final v = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
  return v == null ? fallback : Color(0xFF000000 | v);
}

/// A flat robot head in the bot's colours: shown while the 3D head loads, and in its
/// place where WebGL is unavailable. The outline, knob ears, a dark screen and two
/// block eyes in the screen's colour — the idle face, as the head itself draws it.
class FlatFace extends StatelessWidget {
  const FlatFace({super.key, required this.look, required this.size});

  final Json look;
  final double size;

  @override
  Widget build(BuildContext context) {
    final shape = look['shape'];
    final body = hexColor(look['body']);
    final trim = hexColor(look['trim'], const Color(0xFF93A6C8));
    final led = hexColor(look['screen'], const Color(0xFFE8F2FF));
    final (w, h) = switch (shape) {
      'rectangle' => (size * 0.84, size * 0.64),
      'pill' => (size * 0.86, size * 0.5),
      'tablet' => (size * 0.58, size * 0.78),
      _ => (size * 0.72, size * 0.72),
    };
    ShapeBorder border(double radius) => switch (shape) {
      'circle' => const CircleBorder(),
      'pill' => const StadiumBorder(),
      'hexagon' => const StarBorder.polygon(sides: 6, rotation: 30, pointRounding: 0.3),
      'octagon' => const StarBorder.polygon(sides: 8, rotation: 22.5, pointRounding: 0.3),
      'pentagon' => const StarBorder.polygon(sides: 5, pointRounding: 0.3),
      'shield' => const StarBorder.polygon(sides: 5, rotation: 180, pointRounding: 0.3),
      'diamond' => const StarBorder.polygon(sides: 4, pointRounding: 0.3),
      _ => RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    };
    final outline = border(size * 0.16);
    final glass = border(size * 0.08);
    Widget ear() => Container(
      width: size * 0.08,
      height: size * 0.16,
      decoration: BoxDecoration(color: trim, borderRadius: BorderRadius.circular(size * 0.04)),
    );
    Widget eye() => Container(
      width: size * 0.07,
      height: size * 0.1,
      decoration: BoxDecoration(
        color: led,
        borderRadius: BorderRadius.circular(size * 0.015),
        boxShadow: [BoxShadow(color: led.withValues(alpha: 0.7), blurRadius: size * 0.05)],
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ear(),
            Container(
              width: w,
              height: h,
              decoration: ShapeDecoration(color: body, shape: outline),
              alignment: Alignment.center,
              child: Container(
                width: w * 0.72,
                height: h * 0.68,
                decoration: ShapeDecoration(color: const Color(0xFF111215), shape: glass),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: size * 0.08,
                  children: [eye(), eye()],
                ),
              ),
            ),
            ear(),
          ],
        ),
      ),
    );
  }
}

/// A head drawn by the 3D renderer ahead of time and shipped with the app: what shows
/// before a bot's own picture is ready, so a list never starts on flat drawings. A
/// preset's own head where the look is one (and the blank Assistant's), otherwise one
/// of the same shape in the nearest shell colour. [enabled] off (tests, no WebGL) keeps
/// [FlatFace].
class BundledHead extends StatelessWidget {
  const BundledHead({super.key, required this.look, required this.size, this.enabled = true});

  final Json look;
  final double size;
  final bool enabled;

  static String assetFor(Json look) {
    bool same(Json other) => [
      'shape',
      'body',
      'trim',
      'screen',
    ].every((k) => '${look[k]}'.toLowerCase() == '${other[k]}'.toLowerCase());
    for (final MapEntry(key: name, value: preset) in presets.entries) {
      if (same(preset)) return 'assets/bot3d/heads/${name.toLowerCase()}.png';
    }
    if (same(randomAppearance('assistant'))) return 'assets/bot3d/heads/assistant.png';
    final shape = shapes.contains(look['shape']) ? look['shape'] : 'rectangle';
    final body = hexColor(look['body']);
    double gap(String hex) {
      final c = hexColor(hex);
      final dr = c.r - body.r, dg = c.g - body.g, db = c.b - body.b;
      return dr * dr + dg * dg + db * db;
    }

    final nearest = bodyColors.reduce((a, b) => gap(a) <= gap(b) ? a : b);
    return 'assets/bot3d/heads/shape-$shape-${nearest.substring(1)}.png';
  }

  @override
  Widget build(BuildContext context) => !enabled
      ? FlatFace(look: look, size: size * 0.86)
      : Image.asset(
          assetFor(look),
          width: size,
          height: size,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => FlatFace(look: look, size: size * 0.86),
        );
}
