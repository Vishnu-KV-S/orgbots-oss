import 'package:flutter/material.dart';

import '../theme.dart';
import 'common.dart';
import 'icons.dart';

/// A card of rows, as in Settings: one rounded surface, hairlines between the rows
/// (inset past their icons), the rows' press highlight showing through.
class RowGroup extends StatelessWidget {
  const RowGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // A Material, not a coloured box, so the rows' press highlight shows.
    return GlassCard(
      child: Column(
        children: [
          for (final (i, child) in children.indexed) ...[
            // From where the text starts, as iOS draws them.
            if (i > 0) Divider(height: 0.5, thickness: 0.5, indent: 56, color: p.lineStrong),
            child,
          ],
        ],
      ),
    );
  }
}

/// One row of a [RowGroup]: an icon on a small tile, a label, an optional line under
/// it, and a chevron when it opens something. [trailing] replaces the chevron (a
/// switch, a count).
class NavRow extends StatelessWidget {
  const NavRow({
    super.key,
    required this.icon,
    required this.label,
    this.detail,
    this.onTap,
    this.trailing,
    this.value,
    this.danger = false,
  });
  final IconData icon;
  final String label;
  final String? detail;

  /// What it is set to, quiet, before the chevron: "Dark", "Max plan".
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = danger ? p.danger : p.text;
    final chevron = onTap != null && !danger
        ? Icon(Ic.arrowForwardIosRounded, size: 14, color: p.textFaint)
        : null;
    return ListTile(
      onTap: onTap,
      minTileHeight: 54,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18),
      horizontalTitleGap: 16,
      // A plain line icon, as iOS's settings lists have now: no tile behind it.
      leading: Icon(icon, color: color, size: 22),
      title: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: color, fontSize: 16.5, letterSpacing: -0.2),
      ),
      subtitle: detail == null
          ? null
          : Text(
              detail!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textFaint, fontSize: 13),
            ),
      trailing:
          trailing ??
          (value == null
              ? chevron
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Text(
                        value!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textDim, fontSize: 16),
                      ),
                    ),
                    ?chevron,
                  ],
                )),
    );
  }
}
