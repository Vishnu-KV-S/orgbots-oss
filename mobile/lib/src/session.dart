import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart' show ThemeMode, ValueNotifier;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'api.dart';
import 'push.dart';

/// Which server this phone uses, and who is signed in to it.
///
/// [status] picks the first screen: no server yet → connect; a server with members
/// and no session → sign in; otherwise the bots. The server address and the session
/// token live in the OS keychain.
enum Status { loading, noServer, signedOut, ready, offline }

class Session extends ChangeNotifier {
  Session({Api? api, FlutterSecureStorage? storage})
    : api = api ?? Api(),
      _storage = storage ?? const FlutterSecureStorage() {
    push = Push(this.api, storage: _storage);
    this.api.onUnauthorized = () {
      if (status == Status.signedOut) return;
      me = null;
      _set(Status.signedOut);
      // The old account's notifications stop with it. The server can't be told now, but
      // with the token deleted Firebase answers UNREGISTERED and the server drops it.
      unawaited(push.disable(remember: false));
    };
  }

  static const _serverKey = 'orgbots.server';
  static const _sessionKey = 'orgbots.session';
  static const _themeKey = 'orgbots.theme';
  static const _mainKey = 'orgbots.main';

  /// The main agent the Chat tab talks to, remembered on the phone across restarts;
  /// null for the person's first.
  String? mainAgent;

  Future<void> setMainAgent(String? id) async {
    mainAgent = id;
    try {
      if (id == null) {
        await _storage.delete(key: _mainKey);
      } else {
        await _storage.write(key: _mainKey, value: id);
      }
    } catch (_) {
      // Kept for this run of the app; it just won't be remembered.
    }
  }

  /// Light, dark, or as the phone is: chosen in Settings, remembered on the phone.
  final themeMode = ValueNotifier(ThemeMode.system);

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    try {
      await _storage.write(key: _themeKey, value: mode.name);
    } catch (_) {
      // Kept for this run of the app; it just won't be remembered.
    }
  }

  final Api api;
  final FlutterSecureStorage _storage;

  /// Notifications to this phone; started each time the session becomes usable.
  late final Push push;

  Status status = Status.loading;
  String mode = 'none';
  Me? me;
  String? error;

  String get server => api.server;

  void _set(Status next) {
    final became = next == Status.ready && status != Status.ready;
    status = next;
    notifyListeners();
    if (became) unawaited(push.start());
  }

  Future<void> load() async {
    String? saved;
    try {
      saved = await _storage.read(key: _serverKey);
      api.session = await _storage.read(key: _sessionKey);
      final theme = await _storage.read(key: _themeKey);
      themeMode.value =
          ThemeMode.values.where((m) => m.name == theme).firstOrNull ?? ThemeMode.system;
      mainAgent = await _storage.read(key: _mainKey);
    } catch (_) {
      saved = null;
    }
    if (saved == null) return _set(Status.noServer);
    api.server = saved;
    await refresh();
  }

  /// Ask the server again who we are: after signing in, or to retry when offline.
  Future<Status> refresh() async {
    Status next;
    try {
      final who = await api.authMe();
      mode = who.mode;
      me = who.member;
      error = null;
      next = who.mode == 'members' && who.member == null ? Status.signedOut : Status.ready;
    } on ApiError catch (e) {
      error = e.message;
      next = Status.offline;
    }
    _set(next);
    return next;
  }

  /// Probe a server and, if it answers as Orgbots, make it this phone's.
  Future<void> connect(String input) async {
    final url = normalizeServer(input);
    if (url == null) {
      throw ApiError(
        input.contains('@')
            ? 'That’s an email address. Enter your Orgbots server’s address here, like bots.example.com or your computer’s Wi‑Fi address, 192.168.x.x:3000; you sign in on the next screen.'
            : 'That doesn’t look like a server address',
        0,
      );
    }
    final previous = api.server;
    api.server = url;
    api.session = null;
    try {
      final who = await api.authMe();
      mode = who.mode;
      me = who.member;
    } on ApiError catch (e) {
      api.server = previous;
      throw ApiError(
        '${e.message}. Check the address and that the Orgbots web app is running there.',
        e.status,
      );
    }
    await _storage.write(key: _serverKey, value: url);
    await _storage.delete(key: _sessionKey);
    // Another server's agents: the remembered one is not among them.
    await setMainAgent(null);
    error = null;
    _set(mode == 'members' && me == null ? Status.signedOut : Status.ready);
  }

  /// The sign-in page let us in: take its session cookie from the web view's store and
  /// check it with the server. The web view hands cookies over asynchronously on iOS,
  /// so this tries a few times before giving up.
  Future<bool> adoptWebSession() async {
    final cookies = WebViewCookieManager();
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!kIsWeb) {
        try {
          final found = await cookies.getCookies(domain: Uri.parse(server));
          final token = found.where((c) => c.name == sessionCookie).map((c) => c.value).firstOrNull;
          if (token != null && token.isNotEmpty) {
            api.session = token;
            await _storage.write(key: _sessionKey, value: token);
          }
        } catch (_) {
          // Not available on this platform: the request may still carry it.
        }
      }
      if (await refresh() != Status.signedOut) return true;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  /// Sign in with Google or GitHub. Google refuses to sign in inside an embedded web
  /// view, so this uses the system's sign-in browser, which gives the app no cookie: the
  /// app starts the sign-in with the S256 challenge of a secret it keeps, and the server
  /// sends back an `orgbots://signin?handoff=` link whose code only that secret redeems.
  /// False when the person closed the browser; a refusal shows on the server's page.
  ///
  /// A member who signs in in two steps is asked for their authenticator app's code by
  /// [askCode] (given why the last one was refused, or null), until it is right or they
  /// give up (null).
  Future<bool> signInWith(
    String provider, {
    required Future<String?> Function(String? refused) askCode,
  }) async {
    final random = Random.secure();
    final verifier = base64UrlEncode(List<int>.generate(48, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    final challenge = base64UrlEncode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final start = Uri.parse('$server/rt/v1/auth/oauth/$provider/start')
        .replace(queryParameters: {'app_challenge': challenge});
    final String back;
    try {
      back = await FlutterWebAuth2.authenticate(
        url: start.toString(),
        callbackUrlScheme: 'orgbots',
      );
    } catch (_) {
      return false;
    }
    final code = Uri.parse(back).queryParameters['handoff'];
    if (code == null) return false;
    final handed = await api.redeemHandoff(code, verifier);
    var token = handed.session;
    final waiting = handed.challenge;
    if (token == null && waiting != null) {
      String? refused;
      for (var attempt = 0; token == null && attempt < 5; attempt++) {
        final typed = await askCode(refused);
        if (typed == null || typed.trim().isEmpty) return false;
        try {
          token = await api.finishSecondStep(waiting, typed.trim());
        } on ApiError catch (e) {
          if (e.status == 410) rethrow; // expired: start again
          refused = e.message;
        }
      }
    }
    if (token == null) return false;
    api.session = token;
    await _storage.write(key: _sessionKey, value: token);
    await shareSessionWithWebViews();
    return await refresh() != Status.signedOut;
  }

  /// Put the session into the web views' cookie store, for pages that need it (the
  /// live screen) after the store was cleared.
  Future<void> shareSessionWithWebViews() async {
    final token = api.session;
    if (token == null || kIsWeb) return;
    final uri = Uri.parse(server);
    try {
      await WebViewCookieManager().setCookie(
        WebViewCookie(name: sessionCookie, value: token, domain: uri.host),
      );
    } catch (_) {
      // Best effort: the sign-in already left it there.
    }
  }

  Future<void> signOut() async {
    await push.disable(remember: false);
    try {
      await api.signOut();
    } catch (_) {
      // Signing out locally is what matters.
    }
    await _forgetSession();
    _set(mode == 'members' ? Status.signedOut : Status.ready);
  }

  /// Forget the server altogether.
  Future<void> disconnect() async {
    await push.disable();
    if (mode == 'members') {
      try {
        await api.signOut();
      } catch (_) {}
    }
    await _forgetSession();
    await _storage.delete(key: _serverKey);
    api.server = '';
    _set(Status.noServer);
  }

  Future<void> _forgetSession() async {
    me = null;
    api.session = null;
    await _storage.delete(key: _sessionKey);
    await setMainAgent(null);
    if (!kIsWeb) {
      try {
        await WebViewCookieManager().clearCookies();
      } catch (_) {}
    }
  }
}

/// Makes the [Session] reachable from any widget below it.
class SessionScope extends InheritedNotifier<Session> {
  const SessionScope({super.key, required Session session, required super.child})
    : super(notifier: session);

  static Session of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionScope>()!.notifier!;

  /// Without listening: for callbacks.
  static Session read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SessionScope>()!.notifier!;
}
