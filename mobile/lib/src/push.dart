// The server sends with FCM's HTTP v1 API to a registration token (`message.token`);
// the plugin's newer register()/onRegistered hand out an installation id for a different
// way of sending, so the token calls stay until the server moves too.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

/// "Your bot replied", "needs your approval": the notifications the browser app gets
/// by Web Push, on the phone through Firebase.
///
/// Two things have to be set up, both outside the app's code, so that a fork of the
/// app never ships someone else's Firebase project:
/// - **this build** knows its Firebase project, from `--dart-define`s (see the README);
/// - **the server** has that project's service account (`RUNTIME_FCM_CREDENTIALS`).
///
/// Without either, [state] says which, and Settings explains it instead of offering a
/// switch that cannot work.
enum PushState { unsupported, serverOff, denied, off, on }

class Push extends ChangeNotifier {
  Push(this.api, {FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final Api api;
  final FlutterSecureStorage _storage;
  static const _enabledKey = 'orgbots.push';

  PushState state = PushState.unsupported;
  String? error;
  String? _token;
  StreamSubscription<String>? _refresh;

  /// Called with a bot's id when the person taps one of its notifications.
  void Function(String botId)? onOpenBot;

  /// Called with a notification that arrives while the app is open.
  void Function(String title, String body, String? botId)? onForeground;

  static const _project = String.fromEnvironment('FIREBASE_PROJECT_ID');
  static const _sender = String.fromEnvironment('FIREBASE_SENDER_ID');
  static const _apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const _androidApp = String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
  static const _iosApp = String.fromEnvironment('FIREBASE_IOS_APP_ID');

  static String get _platform => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  static String get _device => _platform == 'ios' ? 'iPhone' : 'Android';

  static String get _appId => _platform == 'ios' ? _iosApp : _androidApp;

  /// Whether this build was given a Firebase project.
  static bool get built =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android) &&
      _project.isNotEmpty &&
      _sender.isNotEmpty &&
      _apiKey.isNotEmpty &&
      _appId.isNotEmpty;

  bool _started = false;

  /// Once signed in: find out what is possible, listen for taps, and register again if
  /// the person turned notifications on before.
  Future<void> start() async {
    if (!built) return _set(PushState.unsupported);
    try {
      if (!_started) {
        await Firebase.initializeApp(
          options: FirebaseOptions(
            apiKey: _apiKey,
            appId: _appId,
            messagingSenderId: _sender,
            projectId: _project,
          ),
        );
        FirebaseMessaging.onMessageOpenedApp.listen(_opened);
        FirebaseMessaging.onMessage.listen(_arrived);
        final first = await FirebaseMessaging.instance.getInitialMessage();
        if (first != null) _opened(first);
        _started = true;
      }
      if (!await api.nativePushAvailable()) return _set(PushState.serverOff);
      final wanted = await _storage.read(key: _enabledKey) == 'on';
      if (wanted) {
        await enable();
      } else {
        _set(PushState.off);
      }
    } catch (e) {
      error = '$e';
      _set(PushState.off);
    }
  }

  Future<void> enable() async {
    error = null;
    try {
      final messaging = FirebaseMessaging.instance;
      final granted = await messaging.requestPermission();
      if (granted.authorizationStatus == AuthorizationStatus.denied) {
        return _set(PushState.denied);
      }
      final token = await messaging.getToken();
      if (token == null) throw ApiError('The phone gave no notification token', 0);
      await api.registerDevice(token, _platform, _device);
      _token = token;
      await _storage.write(key: _enabledKey, value: 'on');
      await _refresh?.cancel();
      _refresh = messaging.onTokenRefresh.listen((t) {
        final old = _token;
        _token = t;
        unawaited(
          () async {
            // The new token in, then the old one out, so the phone is never listed twice.
            await api.registerDevice(t, _platform, _device);
            if (old != null && old != t) await api.unregisterDevice(old);
          }().catchError((_) {}),
        );
      });
      _set(PushState.on);
    } on ApiError catch (e) {
      error = e.message;
      _set(PushState.off);
    } catch (e) {
      error = '$e';
      _set(PushState.off);
    }
  }

  /// Off for this phone: the server forgets the token. Also on sign-out, so a phone
  /// handed to someone else stops hearing about the old account's bots.
  Future<void> disable({bool remember = true}) async {
    await _refresh?.cancel();
    _refresh = null;
    final token = _token;
    _token = null;
    if (token != null) {
      try {
        await api.unregisterDevice(token);
      } catch (_) {
        // Firebase drops it anyway once the token is deleted below.
      }
    }
    if (built && _started) {
      try {
        await FirebaseMessaging.instance.deleteToken();
      } catch (_) {}
    }
    if (remember) await _storage.delete(key: _enabledKey);
    if (state == PushState.on) _set(PushState.off);
  }

  Future<void> test() => api.testPush();

  /// The notification's `url` is the web app's, `/?bot=<id>`.
  static String? botOf(Map<String, dynamic> data) {
    final url = data['url'];
    if (url is! String) return null;
    final id = Uri.tryParse(url)?.queryParameters['bot'];
    return id == null || id.isEmpty ? null : id;
  }

  void _opened(RemoteMessage m) {
    final bot = botOf(m.data);
    if (bot != null) onOpenBot?.call(bot);
  }

  void _arrived(RemoteMessage m) =>
      onForeground?.call(m.notification?.title ?? '', m.notification?.body ?? '', botOf(m.data));

  void _set(PushState next) {
    state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_refresh?.cancel());
    super.dispose();
  }
}
