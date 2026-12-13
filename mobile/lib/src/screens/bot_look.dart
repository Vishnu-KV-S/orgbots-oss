import 'package:flutter/material.dart';

import '../api.dart';
import '../appearance.dart';
import '../session.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/look_designer.dart';

/// Change a bot's robot head, with the web's designer.
class BotLookScreen extends StatefulWidget {
  const BotLookScreen({super.key, required this.bot});
  final Bot bot;

  @override
  State<BotLookScreen> createState() => _BotLookScreenState();
}

class _BotLookScreenState extends State<BotLookScreen> {
  late final Json _saved = appearanceFor(widget.bot.id, widget.bot.appearance);
  late Json _look = {..._saved};
  bool _busy = false;
  String? _error;

  bool get _dirty => _look.toString() != _saved.toString();

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.read(context).api.updateBot(widget.bot.id, {'appearance': _look});
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(leadingWidth: 64, leading: const GlassBack(), title: const Text('Look')),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.paddingOf(context).bottom + 24),
              children: [
                LookDesigner(
                  botId: widget.bot.id,
                  value: _look,
                  onChanged: (look) => setState(() => _look = look),
                ),
                const SizedBox(height: 20),
                if (_error != null) ...[Notice(_error!), const SizedBox(height: 12)],
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: PillButton(
                        label: 'Reset',
                        kind: ButtonKind.secondary,
                        onPressed: _dirty ? () => setState(() => _look = {..._saved}) : null,
                      ),
                    ),
                    Expanded(
                      child: PillButton(
                        label: 'Save look',
                        busy: _busy,
                        onPressed: _dirty ? _save : null,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
