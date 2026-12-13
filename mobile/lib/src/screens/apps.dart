import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';

/// Apps — what agents call directly instead of using a website: mail, calendars, files,
/// chat, trackers. The organization's, shared by every agent. Connected ones first, with
/// what each can do; then the marketplace, where an app is connected by signing in to
/// it, by a short form (a mailbox's address and app password), or with a token.
///
/// Signing in happens in the phone's browser (Google refuses web views); the provider
/// sends that browser back to the web app, not here, so the list is read again when the
/// app comes back to the front and says what was connected.
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key});

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> {
  List<Connector>? _connected;
  List<MarketConnector> _market = const [];
  String? _error;
  String? _note;
  String _query = '';

  Api get _api => SessionScope.read(context).api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([_api.listConnectors(), _api.listMarketConnectors()]);
      if (!mounted) return;
      setState(() {
        _connected = results[0] as List<Connector>;
        _market = results[1] as List<MarketConnector>;
        _error = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    setState(() {
      _error = null;
      _note = null;
    });
    try {
      await action();
      if (mounted && done != null) setState(() => _note = done);
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
  }

  /// "Connect with …" in the system's sign-in browser. The app says it started the
  /// sign-in (`app: true`), so the server sends the browser back to
  /// `orgbots://connected` with the provider's answer, and the app finishes the sign-in
  /// under its own session: the server connects the app only for the member who
  /// started it.
  Future<void> _openSignIn(String title, Future<String> Function() link) async {
    setState(() {
      _error = null;
      _note = null;
    });
    try {
      final url = await link();
      final String back;
      try {
        // Ephemeral: the system browser's own session for our site (someone signed in
        // to the web app there) must not finish the sign-in in the browser instead.
        back = await FlutterWebAuth2.authenticate(
          url: url,
          callbackUrlScheme: 'orgbots',
          options: const FlutterWebAuth2Options(preferEphemeral: true),
        );
      } catch (_) {
        await _load(); // Closed before the app was called back: show what is connected.
        return;
      }
      final answer = Uri.parse(back).queryParameters;
      final state = answer['state'];
      if (state == null) return;
      final name = await _api.finishConnector(
        state: state,
        code: answer['code'] ?? '',
        error: answer['error'] ?? '',
      );
      await _load();
      if (!mounted) return;
      setState(
        () => _note = 'Connected ${name.isEmpty ? title : name}. Your agents can use it now.',
      );
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _add(MarketConnector app) async {
    switch (app.connect) {
      case 'oauth':
        if (!app.ready) {
          await _explain(app);
          return;
        }
        await _openSignIn(app.title, () => _api.authorizeConnector(app.key));
      case 'login':
        final fields = await _askLogin(context, title: app.title, fields: app.fields);
        if (fields == null) return;
        await _run(
          () => _api.installConnector(app.key, fields: fields),
          done: 'Connected ${app.title}.',
        );
      default:
        String? token;
        if (app.connect == 'token') {
          token = await _askToken(
            context,
            title: app.title,
            help: app.keyHelp,
            optional: !app.needsToken,
          );
          if (token == null) return;
        }
        await _run(
          () => _api.installConnector(app.key, token: token),
          done: 'Connected ${app.title}.',
        );
    }
  }

  Future<void> _explain(MarketConnector app) => showGlassDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('${app.title} isn’t available yet'),
      content: Text(app.setup),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
    ),
  );

  Future<void> _addByAddress() async {
    final added = await _askAddress(context);
    if (added == null) return;
    if (added.signIn) {
      await _openSignIn(
        added.title,
        () => _api.authorizeConnectorUrl(title: added.title, url: added.url),
      );
    } else {
      await _run(
        () => _api.addConnector(
          title: added.title,
          url: added.url,
          authKind: added.header.isEmpty ? 'bearer' : 'header',
          headerName: added.header,
          token: added.token,
        ),
        done: 'Connected ${added.title}.',
      );
    }
  }

  Future<void> _open(Connector app) async {
    final action = await showGlassSheet<_AppAction>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _AppDetail(app: app),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _AppAction.toggle:
        await _run(() => _api.updateConnector(app.id, {'enabled': !app.enabled}));
      case _AppAction.refresh:
        await _run(() => _api.refreshConnector(app.id), done: '${app.title} is up to date.');
      case _AppAction.reconnect:
        await _openSignIn(app.title, () => _api.reconnectConnector(app.id));
      case _AppAction.change:
        if (app.connect == 'login') {
          final listed = _market.where((m) => m.key == app.catalogKey).firstOrNull;
          final fields = await _askLogin(
            context,
            title: app.title,
            fields: listed?.fields ?? const [],
            changing: true,
          );
          if (fields == null) return;
          await _run(() => _api.updateConnector(app.id, {'fields': fields}), done: 'Saved.');
        } else {
          final token = await _askToken(context, title: app.title, help: '', optional: true);
          if (token == null) return;
          await _run(() => _api.updateConnector(app.id, {'token': token}), done: 'Saved.');
        }
      case _AppAction.remove:
        final p = Palette.of(context);
        final sure = await showGlassDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Remove ${app.title}?'),
            content: const Text('Your agents won’t be able to use it until it’s connected again.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text('Remove', style: TextStyle(color: p.danger)),
              ),
            ],
          ),
        );
        if (sure == true) await _run(() => _api.deleteConnector(app.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final connected = _connected;
    final q = _query.trim().toLowerCase();
    final shown = _market
        .where((m) => q.isEmpty || '${m.title} ${m.category} ${m.blurb}'.toLowerCase().contains(q))
        .toList();
    final categories = <String, List<MarketConnector>>{};
    for (final m in shown) {
      categories.putIfAbsent(m.category, () => []).add(m);
    }
    return GroupedPage(
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 64,
          leading: const GlassBack(),
          title: const Text('Apps'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: GlassButton(
                outlined: true,
                icon: Ic.add,
                tooltip: 'Add an app by its address',
                onPressed: _addByAddress,
              ),
            ),
          ],
        ),
        body: SoftEdges(
          topFade: 20,
          bottom: MediaQuery.paddingOf(context).bottom > 0,
          bottomFade: MediaQuery.paddingOf(context).bottom + 8,
          child: Readable(
            child: connected == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : Padding(padding: const EdgeInsets.all(20), child: Notice(_error!)),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    color: p.text,
                    backgroundColor: p.raised,
                    child: ListView(
                      padding: const EdgeInsets.all(20),
                      children: [
                        Text(
                          'Apps your agents use directly — your mail, calendar, files and chat — '
                          'instead of their websites. They can read without asking; sending, '
                          'posting or changing anything asks you first. Passwords and tokens '
                          'stay encrypted on the server; no agent ever sees them.',
                          style: TextStyle(color: p.textDim, fontSize: 14, height: 1.45),
                        ),
                        if (_error != null) ...[const SizedBox(height: 12), Notice(_error!)],
                        if (_note != null) ...[
                          const SizedBox(height: 12),
                          Notice(_note!, error: false),
                        ],
                        const SectionLabel('Connected'),
                        if (connected.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Text(
                              'No apps yet. Connect one below.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: p.textFaint, fontSize: 15),
                            ),
                          ),
                        for (final c in connected) _ConnectedRow(app: c, onTap: () => _open(c)),
                        const SectionLabel('Add apps'),
                        GlassField(
                          child: TextField(
                            onChanged: (v) => setState(() => _query = v),
                            decoration: fieldDecoration(context, hint: 'Search apps', pill: true),
                          ),
                        ),
                        for (final entry in categories.entries) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 18, bottom: 8, left: 6),
                            child: Text(
                              entry.key,
                              style: TextStyle(
                                color: p.textFaint,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          for (final m in entry.value) _MarketRow(app: m, onAdd: () => _add(m)),
                        ],
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _ConnectedRow extends StatelessWidget {
  const _ConnectedRow({required this.app, required this.onTap});
  final Connector app;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final detail = !app.ok
        ? (app.lastError.isEmpty ? 'Not working' : app.lastError)
        : [
            if (!app.enabled) 'Off',
            if (app.builtIn) 'Built in' else 'Hosted',
            '${app.tools.length} tool${app.tools.length == 1 ? '' : 's'}',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AppTile(icon: app.icon, faded: !app.enabled),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: !app.ok ? p.danger : (app.enabled ? p.signal : p.textFaint),
                          border: Border.all(color: p.surface, width: 2),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app.title,
                        style: TextStyle(color: p.text, fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: app.ok ? p.textDim : p.danger, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
                Icon(Ic.chevronRight, color: p.textFaint, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MarketRow extends StatelessWidget {
  const _MarketRow({required this.app, required this.onAdd});
  final MarketConnector app;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final label = app.installed
        ? 'Connected'
        : switch (app.connect) {
            'oauth' => app.ready ? 'Sign in' : 'Set up',
            'login' => 'Set up',
            _ => 'Connect',
          };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              AppTile(icon: app.icon),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      app.title,
                      style: TextStyle(color: p.text, fontSize: 15.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      app.blurb,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textDim, fontSize: 13.5, height: 1.35),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              TextButton(
                onPressed: app.installed ? null : onAdd,
                child: Text(label, semanticsLabel: '$label ${app.title}'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An app's icon: its brand mark, white on the brand's colour, in a rounded tile — or its
/// initial where there is no mark.
class AppTile extends StatelessWidget {
  const AppTile({super.key, required this.icon, this.size = 38, this.faded = false});
  final AppIcon icon;
  final double size;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    final mark = icon.mark;
    return Opacity(
      opacity: faded ? 0.45 : 1,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: icon.color,
          borderRadius: BorderRadius.circular(size * 0.26),
        ),
        child: mark == null
            ? Text(
                icon.letter,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: size * 0.46,
                  fontWeight: FontWeight.w600,
                ),
              )
            : SvgPicture.string(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
                '<path fill="#FFFFFF" d="$mark"/></svg>',
                width: size * 0.56,
                height: size * 0.56,
              ),
      ),
    );
  }
}

enum _AppAction { toggle, refresh, reconnect, change, remove }

/// A connected app: what it lets agents do, and what can be done to it.
class _AppDetail extends StatelessWidget {
  const _AppDetail({required this.app});
  final Connector app;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget action(_AppAction a, IconData icon, String label, {bool danger = false}) => ListTile(
      leading: Icon(icon, color: danger ? p.danger : p.text),
      title: Text(label, style: TextStyle(color: danger ? p.danger : p.text)),
      onTap: () => Navigator.pop(context, a),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 12,
                children: [
                  AppTile(icon: app.icon, size: 44),
                  Expanded(
                    child: Text(
                      app.title,
                      style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
            if (!app.ok && app.lastError.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Notice(app.lastError),
              ),
            SwitchListTile.adaptive(
              value: app.enabled,
              title: Text('Agents can use it', style: TextStyle(color: p.text)),
              onChanged: (_) => Navigator.pop(context, _AppAction.toggle),
            ),
            if (app.connect == 'oauth') action(_AppAction.reconnect, Ic.refresh, 'Sign in again'),
            if (app.connect == 'login') action(_AppAction.change, Ic.keyOutlined, 'Change login'),
            if (app.connect == 'token' && !app.builtIn || app.connect == 'token' && app.hasToken)
              action(_AppAction.change, Ic.keyOutlined, 'Change token'),
            action(_AppAction.refresh, Ic.update, 'Check the connection'),
            action(_AppAction.remove, Ic.deleteOutline, 'Remove', danger: true),
            if (app.tools.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text('What agents can do', style: TextStyle(color: p.textDim, fontSize: 14)),
              ),
            for (final t in app.tools)
              ListTile(
                dense: true,
                title: Text(t.name, style: TextStyle(color: p.text, fontSize: 14.5)),
                subtitle: t.description.isEmpty
                    ? null
                    : Text(t.description, maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Text(
                  t.readOnly ? 'reads' : 'asks first',
                  style: TextStyle(color: t.readOnly ? p.textFaint : p.text, fontSize: 12.5),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// --- forms --------------------------------------------------------------------------------

/// A login app's form; null if dismissed. `changing` leaves blank fields as they were.
Future<Map<String, String>?> _askLogin(
  BuildContext context, {
  required String title,
  required List<ConnectorField> fields,
  bool changing = false,
}) => showGlassSheet<Map<String, String>>(
  context: context,
  isScrollControlled: true,
  builder: (context) => LoginForm(title: title, fields: fields, changing: changing),
);

class LoginForm extends StatefulWidget {
  const LoginForm({super.key, required this.title, required this.fields, this.changing = false});
  final String title;
  final List<ConnectorField> fields;
  final bool changing;

  @override
  State<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<LoginForm> {
  late final Map<String, TextEditingController> _c = {
    for (final f in widget.fields) f.key: TextEditingController(),
  };
  String? _missing;

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final values = {
      for (final f in widget.fields)
        if (_c[f.key]!.text.trim().isNotEmpty) f.key: _c[f.key]!.text.trim(),
    };
    final missing = widget.changing
        ? const <String>[]
        : [
            for (final f in widget.fields)
              if (!f.optional && !values.containsKey(f.key)) f.label,
          ];
    if (missing.isNotEmpty) {
      setState(() => _missing = 'Fill in: ${missing.join(', ')}');
      return;
    }
    Navigator.pop(context, values);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final required = widget.fields.where((f) => !f.optional);
    final more = widget.fields.where((f) => f.optional);
    Widget field(ConnectorField f) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(f.label, style: TextStyle(color: p.textDim, fontSize: 13.5)),
          const SizedBox(height: 6),
          TextField(
            controller: _c[f.key],
            obscureText: f.secret,
            autocorrect: false,
            enableSuggestions: !f.secret,
            keyboardType: f.key == 'email' ? TextInputType.emailAddress : TextInputType.text,
            decoration: fieldDecoration(
              context,
              hint: widget.changing ? 'Unchanged' : (f.placeholder.isEmpty ? null : f.placeholder),
            ),
          ),
          if (f.help.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                f.help,
                style: TextStyle(color: p.textFaint, fontSize: 12.5, height: 1.35),
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.changing ? 'Change ${widget.title}' : 'Connect ${widget.title}',
              style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            for (final f in required) field(f),
            if (more.isNotEmpty)
              Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('More settings', style: TextStyle(color: p.textDim, fontSize: 14)),
                  children: [for (final f in more) field(f)],
                ),
              ),
            if (_missing != null) ...[Notice(_missing!), const SizedBox(height: 10)],
            FilledButton(onPressed: _save, child: Text(widget.changing ? 'Save' : 'Connect')),
          ],
        ),
      ),
    );
  }
}

/// A token for an app that takes one; null if dismissed.
Future<String?> _askToken(
  BuildContext context, {
  required String title,
  required String help,
  required bool optional,
}) {
  final c = TextEditingController();
  return showGlassSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) {
      final p = Palette.of(context);
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Connect $title',
              style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
            ),
            if (help.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(help, style: TextStyle(color: p.textDim, fontSize: 13.5, height: 1.4)),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: c,
              obscureText: true,
              autocorrect: false,
              decoration: fieldDecoration(context, hint: optional ? 'Token (optional)' : 'Token'),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () => Navigator.pop(context, c.text.trim()),
              child: const Text('Connect'),
            ),
          ],
        ),
      );
    },
  ).whenComplete(c.dispose);
}

typedef _ByAddress = ({String title, String url, String token, String header, bool signIn});

/// An MCP server by its address: with a token, or by signing in to it.
Future<_ByAddress?> _askAddress(BuildContext context) {
  final title = TextEditingController();
  final url = TextEditingController(text: 'https://');
  final token = TextEditingController();
  final header = TextEditingController();
  return showGlassSheet<_ByAddress>(
    context: context,
    isScrollControlled: true,
    builder: (context) {
      final p = Palette.of(context);
      _ByAddress result(bool signIn) => (
        title: title.text.trim(),
        url: url.text.trim(),
        token: token.text.trim(),
        header: header.text.trim(),
        signIn: signIn,
      );
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(
                'Add an app by address',
                style: TextStyle(color: p.text, fontSize: 20, fontWeight: FontWeight.w600),
              ),
              Text(
                'Any app with an MCP server. If it signs you in, use Sign in; if it gave you a '
                'token, paste it.',
                style: TextStyle(color: p.textDim, fontSize: 13.5, height: 1.4),
              ),
              TextField(
                controller: title,
                decoration: fieldDecoration(context, hint: 'Name, like Linear'),
              ),
              TextField(
                controller: url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: fieldDecoration(context, hint: 'https://mcp.example.com/mcp'),
              ),
              TextField(
                controller: token,
                obscureText: true,
                autocorrect: false,
                decoration: fieldDecoration(context, hint: 'Token (if it uses one)'),
              ),
              TextField(
                controller: header,
                autocorrect: false,
                decoration: fieldDecoration(
                  context,
                  hint: 'Header name (blank for a bearer token)',
                ),
              ),
              Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context, result(true)),
                      child: const Text('Sign in'),
                    ),
                  ),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, result(false)),
                      child: const Text('Connect'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  ).whenComplete(() {
    title.dispose();
    url.dispose();
    token.dispose();
    header.dispose();
  });
}
