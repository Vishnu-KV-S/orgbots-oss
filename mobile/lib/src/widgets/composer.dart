import 'package:flutter/material.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import 'common.dart';
import 'glass.dart';
import 'icons.dart';
import 'motion.dart';
import 'pick_files.dart';

/// Where a message is written: one rounded surface floating over the conversation.
/// At rest a single capsule; while you write it opens, as Claude's does, into the words
/// on top and a row of controls under them — attach, the model the chat runs on, voice,
/// and send (or, while the bot works and nothing is typed, stop).
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.controller,
    required this.botId,
    required this.botName,
    required this.working,
    required this.onSend,
    required this.onStop,
    this.onVoice,
    this.hint,
    this.model,
    this.onModel,
    this.pick = pickFiles,
  });

  final TextEditingController controller;
  final String botId;
  final String botName;
  final bool working;
  final Future<bool> Function(String text, List<Attachment> attachments) onSend;
  final VoidCallback onStop;

  /// Starts a voice chat; the round button offers it while nothing is typed.
  final VoidCallback? onVoice;

  /// Instead of "Message {bot}".
  final String? hint;

  /// What the chat runs on, for the chip shown while writing; [onModel] changes it.
  /// No chip without both.
  final ({String name, String? effort})? model;
  final VoidCallback? onModel;

  /// Opens the phone's pickers; tests pass their own.
  final FilePick pick;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _focus = FocusNode();

  /// The field keeps its text, selection and focus as the composer opens and closes
  /// around it.
  final _field = GlobalKey();
  final _attached = <Attachment>[];
  int _uploading = 0;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _focus.addListener(_changed);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _hasText => widget.controller.text.trim().isNotEmpty;
  bool get _canSend => (_hasText || _attached.isNotEmpty) && _uploading == 0 && !_sending;

  Future<void> _send() async {
    if (!_canSend) return;
    tap();
    setState(() => _sending = true);
    final ok = await widget.onSend(widget.controller.text.trim(), List.of(_attached));
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (ok) {
        widget.controller.clear();
        _attached.clear();
      }
    });
  }

  Future<void> _attach(PickSource source) async {
    final List<Picked> files;
    try {
      files = await widget.pick(source);
    } on TooBig catch (e) {
      return _toast('$e');
    } catch (e) {
      return _toast('Couldn’t open ${source == PickSource.files ? 'files' : 'photos'}: $e');
    }
    if (files.isEmpty || !mounted) return;
    final api = SessionScope.read(context).api;
    setState(() => _uploading += files.length);
    try {
      final stored = await api.uploadFiles(widget.botId, files);
      if (mounted) setState(() => _attached.addAll(stored));
    } on ApiError catch (e) {
      _toast('Couldn’t attach: ${e.message}');
    } finally {
      if (mounted) setState(() => _uploading -= files.length);
    }
  }

  void _toast(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _chooseAttach() async {
    tap();
    final source = await showGlassSheet<PickSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [...pickSourceRows(context), const SizedBox(height: 8)],
        ),
      ),
    );
    if (source != null) await _attach(source);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final showStop = widget.working && !_hasText && _attached.isEmpty;
    final focused = _focus.hasFocus;
    final dark = p.brightness == Brightness.dark;
    final open = focused || _hasText || _attached.isNotEmpty;
    final quiet = p.text.withValues(alpha: dark ? 0.1 : 0.06);
    final model = widget.model;

    final field = TextField(
      key: _field,
      controller: widget.controller,
      focusNode: _focus,
      minLines: 1,
      maxLines: 6,
      textCapitalization: TextCapitalization.sentences,
      // Return sends and puts the keyboard away; long messages still wrap.
      textInputAction: TextInputAction.send,
      onSubmitted: (_) {
        _focus.unfocus();
        _send();
      },
      style: TextStyle(color: p.text, fontSize: 16.5, height: 1.35),
      decoration: InputDecoration(
        isCollapsed: true,
        border: InputBorder.none,
        contentPadding: open
            ? const EdgeInsets.fromLTRB(14, 12, 14, 8)
            : const EdgeInsets.fromLTRB(8, 14, 8, 14),
        constraints: const BoxConstraints(minHeight: 48),
        hintText: widget.hint ?? 'Message ${widget.botName}',
        hintMaxLines: 1,
        hintStyle: TextStyle(color: p.textFaint, fontSize: 16.5, overflow: TextOverflow.ellipsis),
      ),
    );

    final attach = _Round(
      tooltip: 'Attach a photo or file',
      onTap: _chooseAttach,
      fill: quiet,
      child: Icon(Ic.add, color: p.text, size: 21),
    );

    Widget voice({Color? fill, Color? color}) => _Round(
      key: const ValueKey('voice'),
      tooltip: 'Voice chat with ${widget.botName}',
      onTap: () {
        tap();
        widget.onVoice!();
      },
      fill: fill ?? p.accent,
      child: Icon(Ic.voice, size: 20, color: color ?? p.onAccent),
    );

    final stop = _Round(
      key: const ValueKey('stop'),
      tooltip: 'Stop ${widget.botName}',
      onTap: () {
        tap();
        widget.onStop();
      },
      fill: p.accent,
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: p.onAccent, borderRadius: BorderRadius.circular(3)),
      ),
    );

    final send = _Round(
      key: const ValueKey('send'),
      tooltip: 'Send',
      onTap: _canSend ? _send : null,
      fill: _canSend ? p.accent : quiet,
      child: _sending
          ? SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: p.onAccent),
            )
          : Icon(Ic.arrowUpward, size: 20, color: _canSend ? p.onAccent : p.textFaint),
    );

    // Voice, Stop and Send trade places with a small pop rather than a jump.
    Widget swap(Widget child) => AnimatedSwitcher(
      duration: Motion.base,
      switchInCurve: Curves.easeOutBack,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => ScaleTransition(
        scale: Tween(begin: 0.6, end: 1.0).animate(a),
        child: FadeTransition(opacity: a, child: child),
      ),
      child: child,
    );

    // At rest the one round button starts a voice chat while nothing is typed; open,
    // voice has its own and the round one sends.
    final showVoice = !showStop && !_hasText && _attached.isEmpty && widget.onVoice != null;
    final Widget body = open
        ? Column(
            key: const ValueKey('open'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field,
              Row(
                spacing: 4,
                children: [
                  attach,
                  if (model != null && widget.onModel != null)
                    Flexible(
                      child: _ModelChip(model: model, onTap: widget.onModel!),
                    ),
                  const Spacer(),
                  if (widget.onVoice != null) voice(fill: quiet, color: p.text),
                  swap(showStop ? stop : send),
                ],
              ),
            ],
          )
        : Row(
            key: const ValueKey('rest'),
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              attach,
              Expanded(child: field),
              swap(showStop ? stop : (showVoice ? voice() : send)),
            ],
          );

    // Wide: frosted glass, without the lens at the rim (see [Glass.refract]).
    return Glass(
      refract: false,
      // Clear glass: the conversation shows through it, as through iOS's own.
      clear: true,
      radius: open ? 26 : 28,
      padding: const EdgeInsets.all(5),
      child: AnimatedSize(
        duration: Motion.base,
        curve: Motion.ease,
        alignment: Alignment.bottomCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_attached.isNotEmpty || _uploading > 0)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 6, top: 4, bottom: 4),
                  children: [
                    for (final a in _attached)
                      _Chip(
                        icon: iconForAttachment(a),
                        label: a.name,
                        onRemove: () => setState(() => _attached.remove(a)),
                      ),
                    if (_uploading > 0) const _Chip(icon: null, label: 'Uploading…'),
                  ],
                ),
              ),
            body,
          ],
        ),
      ),
    );
  }
}

/// The model the chat runs on, and its effort, quieter: opens the model sheet.
class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.model, required this.onTap});
  final ({String name, String? effort}) model;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = p.brightness == Brightness.dark;
    final label = model.effort == null || model.effort!.isEmpty
        ? model.name
        : '${model.name} ${model.effort}';
    return Tooltip(
      message: 'Model',
      child: Semantics(
        button: true,
        label: 'Model: $label',
        excludeSemantics: true,
        child: Pressable(
          scale: 0.94,
          child: GestureDetector(
            onTap: () {
              tap();
              onTap();
            },
            child: SizedBox(
              height: 48,
              child: Center(
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: p.text.withValues(alpha: dark ? 0.1 : 0.06),
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  alignment: Alignment.center,
                  child: Text.rich(
                    TextSpan(
                      text: model.name,
                      children: [
                        if (model.effort != null && model.effort!.isNotEmpty)
                          TextSpan(
                            text: '  ${model.effort}',
                            style: TextStyle(color: p.textFaint),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.text, fontSize: 14.5, letterSpacing: -0.1),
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

class _Round extends StatelessWidget {
  const _Round({
    super.key,
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.fill,
  });
  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;
  final Color? fill;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Semantics(
      button: true,
      enabled: onTap != null,
      label: tooltip,
      excludeSemantics: true,
      // A 40-point circle to look at, a 48-point target to hit.
      child: Pressable(
        enabled: onTap != null,
        scale: 0.88,
        child: InkResponse(
          onTap: onTap,
          radius: 24,
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: AnimatedContainer(
                duration: Motion.fast,
                width: 40,
                height: 40,
                decoration: ShapeDecoration(
                  color: fill ?? Colors.transparent,
                  shape: const CircleBorder(),
                ),
                child: Center(child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label, this.onRemove});
  final IconData? icon;
  final String label;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      margin: const EdgeInsets.only(right: 6),
      padding: EdgeInsets.only(left: 10, right: onRemove == null ? 10 : 2),
      constraints: const BoxConstraints(maxWidth: 220),
      decoration: BoxDecoration(
        color: p.text.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          if (icon != null)
            Icon(icon, size: 15, color: p.textDim)
          else
            SizedBox.square(
              dimension: 12,
              child: CircularProgressIndicator(strokeWidth: 1.5, color: p.textDim),
            ),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.text, fontSize: 13),
            ),
          ),
          if (onRemove != null)
            Semantics(
              button: true,
              label: 'Remove $label',
              child: InkResponse(
                onTap: onRemove,
                radius: 16,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(Ic.close, size: 15, color: p.textDim),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
