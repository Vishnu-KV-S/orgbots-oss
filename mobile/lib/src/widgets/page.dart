import 'package:flutter/material.dart';

import '../theme.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';

/// A page in the app's own frame: round glass buttons floating over a faded top edge,
/// a large title that scrolls away under them, and a small one that takes its place.
/// The leading button opens the drawer ([onMenu]) or, on a pushed page, goes back.
class ShellPage extends StatefulWidget {
  const ShellPage({
    super.key,
    required this.title,
    required this.slivers,
    this.subtitle,
    this.onMenu,
    this.actions = const [],
    this.onRefresh,
    this.bottomInset = 0,
    this.header,
    this.controller,
    this.inSheet = false,
  });

  final String title;
  final String? subtitle;
  final List<Widget> slivers;
  final VoidCallback? onMenu;

  /// Round glass buttons at the top right.
  final List<Widget> actions;
  final Future<void> Function()? onRefresh;

  /// Room left at the foot for what floats there (the tab bar).
  final double bottomInset;

  /// Under the title, scrolling with it: a search field, a segmented control.
  final Widget? header;

  /// The sheet's, when the page is one, so a drag down from the top closes it.
  final ScrollController? controller;

  /// Shown as a sheet: a close button instead of back, and no status bar to clear.
  final bool inSheet;

  @override
  State<ShellPage> createState() => _ShellPageState();
}

class _ShellPageState extends State<ShellPage> {
  bool _under = false;

  bool _scrolled(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final under = n.metrics.pixels > 44;
    if (under != _under) setState(() => _under = under);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final top = widget.inSheet ? 6.0 : headerTop(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final width = MediaQuery.sizeOf(context).width;
    final side = width > 720 ? (width - 720) / 2 : 0.0;
    const bar = 54.0;
    final canPop = Navigator.of(context).canPop();

    Widget scroll = CustomScrollView(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: top + bar)),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side + 22, 10, side + 22, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.text,
                      fontSize: 30,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.6,
                      height: 1.15,
                    ),
                  ),
                ),
                if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                  Text(
                    widget.subtitle!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textDim, fontSize: 15, height: 1.4),
                  ),
              ],
            ),
          ),
        ),
        if (widget.header != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side + 16, 16, side + 16, 0),
            sliver: SliverToBoxAdapter(child: widget.header),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 14)),
        for (final s in widget.slivers)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: side),
            sliver: s,
          ),
        SliverToBoxAdapter(
          child: SizedBox(height: (widget.bottomInset > 0 ? widget.bottomInset : bottom) + 24),
        ),
      ],
    );
    if (widget.onRefresh != null) {
      scroll = RefreshIndicator.adaptive(
        onRefresh: widget.onRefresh!,
        edgeOffset: top + bar,
        color: p.text,
        backgroundColor: p.raised,
        child: scroll,
      );
    }

    return Stack(
      children: [
        Positioned.fill(
          child: SoftEdges(
            topClear: top,
            topFade: bar,
            bottomClear: widget.bottomInset,
            bottomFade: 0,
            bottom: widget.bottomInset > 0,
            child: NotificationListener<ScrollNotification>(
              onNotification: _scrolled,
              child: scroll,
            ),
          ),
        ),
        Positioned(
          left: side + 10,
          right: side + 10,
          top: top,
          height: bar,
          child: HeaderGlass(
            child: Row(
              children: [
                if (widget.inSheet)
                  GlassButton(
                    outlined: true,
                    icon: Ic.close,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).maybePop(),
                  )
                else if (widget.onMenu != null)
                  GlassButton(icon: Ic.menu, tooltip: 'Menu', onPressed: widget.onMenu)
                else if (canPop)
                  GlassButton(
                    icon: Ic.arrowBack,
                    tooltip: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                Expanded(
                  child: AnimatedOpacity(
                    opacity: _under ? 1 : 0,
                    duration: Motion.fast,
                    child: Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                ),
                // Two or more share one capsule of glass, as a toolbar's do.
                if (widget.actions.length > 1)
                  GlassGroup(children: widget.actions)
                else
                  ...widget.actions,
                if (widget.actions.isEmpty && (widget.inSheet || widget.onMenu != null || canPop))
                  const SizedBox(width: 48),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A heading over a group of rows: quiet, sentence case, as the drawer's and Claude's.
class GroupLabel extends StatelessWidget {
  const GroupLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 18, 16, 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: Palette.of(context).textFaint,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}
