import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';

/// Every bot the person has, by id and by name, for showing who a bot talked to: a
/// helper is named in a step by its name and, when the server knew it, its id. Loaded
/// once and again only when asked for a bot it does not know — a helper made a moment
/// ago — at most every half minute.
class Roster extends ChangeNotifier {
  Roster._(this._api);

  static Roster? _instance;

  /// The roster for this server and account: a sign-in on another makes a new one.
  static Roster of(Api api) {
    if (!identical(_instance?._api, api)) _instance = Roster._(api);
    return _instance!;
  }

  final Api _api;
  final Map<String, Bot> _byId = {};
  final Map<String, Bot> _byName = {};
  DateTime? _loadedAt;
  bool _loading = false;

  Bot? find({String id = '', String name = ''}) {
    final hit = _byId[id] ?? _byName[name.trim().toLowerCase()];
    if (hit == null && (id.isNotEmpty || name.isNotEmpty)) unawaited(_load());
    return hit;
  }

  Future<void> _load() async {
    final last = _loadedAt;
    if (_loading || (last != null && DateTime.now().difference(last).inSeconds < 30)) return;
    _loading = true;
    try {
      final bots = await _api.listBots(level: 'all');
      _byId
        ..clear()
        ..addEntries(bots.map((b) => MapEntry(b.id, b)));
      _byName
        ..clear()
        ..addEntries(bots.map((b) => MapEntry(b.name.toLowerCase(), b)));
      notifyListeners();
    } on Exception {
      // Without the list, a helper shows as a plain icon.
    } finally {
      _loadedAt = DateTime.now();
      _loading = false;
    }
  }
}
