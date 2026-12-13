import 'api.dart';

/// A bot's robot head and mood, as `ui/features/bots/avatar/appearance.ts` and
/// `mood.ts` define them. The web view draws the head itself; this port exists for the
/// flat fallback face and the snapshot cache key, so it has to give the same answer
/// bit for bit — `test/appearance_test.dart` checks it against the web's output.

const shapes = [
  'rectangle', 'square', 'circle', 'hexagon', 'pill', //
  'tablet', 'octagon', 'pentagon', 'shield', 'diamond',
];

const bodyColors = [
  '#2b49a3', '#c8372d', '#e2762a', '#e0ad1f', '#2f8f58', //
  '#1f8189', '#6a45b8', '#d9558f', '#3a3d44', '#e6e6ea',
];

const trimColors = ['#93a6c8', '#c4c9d2', '#c9a45c', '#c27a52', '#2a2c31'];

const screenColors = ['#e8f2ff', '#7fe7ff', '#7dff9a', '#ffc46b', '#ff8fd0'];

/// The web app's starting looks.
const presets = <String, Json>{
  'Orbit': {'shape': 'circle', 'body': '#e2762a', 'trim': '#c4c9d2', 'screen': '#e8f2ff'},
  'Cubey': {'shape': 'square', 'body': '#d9558f', 'trim': '#93a6c8', 'screen': '#e8f2ff'},
  'Sprout': {'shape': 'hexagon', 'body': '#2f8f58', 'trim': '#c9a45c', 'screen': '#7dff9a'},
  'Beacon': {'shape': 'rectangle', 'body': '#3a3d44', 'trim': '#2a2c31', 'screen': '#7fe7ff'},
  'Telly': {'shape': 'rectangle', 'body': '#2b49a3', 'trim': '#93a6c8', 'screen': '#e8f2ff'},
};

const _two32 = 4294967296;

/// `Math.imul(a, b) >>> 0`, without leaving the range where Dart-on-web ints are exact.
int _imul(int a, int b) {
  final ah = (a ~/ 65536) % 65536, al = a % 65536;
  final bh = (b ~/ 65536) % 65536, bl = b % 65536;
  return (al * bl + ((ah * bl + al * bh) % 65536) * 65536) % _two32;
}

int _xor(int a, int b) => (a ^ b) % _two32;

/// FNV-1a over UTF-16 code units, as `hash()` on the web.
int _hash(String text) {
  var h = 2166136261;
  for (final unit in text.codeUnits) {
    h = _imul(_xor(h, unit), 16777619);
  }
  return h;
}

/// mulberry32, as `rng()` on the web.
double Function() _rng(int seed) {
  var a = seed % _two32;
  return () {
    a = (a + 0x6d2b79f5) % _two32;
    var t = a;
    t = _imul(_xor(t, t ~/ 32768), t | 1);
    t = _xor(t, (t + _imul(_xor(t, t ~/ 128), t | 61)) % _two32);
    return _xor(t, t ~/ 16384) / _two32;
  };
}

T _pick<T>(double Function() r, List<T> list) => list[(r() * list.length).floor()];

Json randomAppearance(String seed) {
  final r = _rng(_hash(seed));
  return {
    'shape': _pick(r, shapes),
    'body': _pick(r, bodyColors),
    'trim': _pick(r, trimColors),
    'screen': _pick(r, screenColors),
  };
}

/// The 3D bodies bots had before robot heads, and the head each one became.
const _legacyShapes = {
  'orb': 'circle',
  'cube': 'square',
  'capsule': 'rectangle',
  'pod': 'hexagon',
  'tv': 'rectangle',
};

final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');

/// Only the fields a head understands; a look saved before robot heads keeps its
/// outline, and its glow becomes the screen — as `heads()` on the web.
Json _heads(Json saved) {
  final Json out = {};
  final shape = saved['shape'];
  if (shape is String) {
    if (shapes.contains(shape)) {
      out['shape'] = shape;
    } else if (_legacyShapes.containsKey(shape)) {
      out['shape'] = _legacyShapes[shape];
    }
  }
  for (final key in ['body', 'trim', 'screen']) {
    final v = saved[key];
    if (v is String && _hex.hasMatch(v)) out[key] = v;
  }
  final glow = saved['glow'];
  if (!out.containsKey('screen') && glow is String && _hex.hasMatch(glow)) {
    out['screen'] = glow;
  }
  return out;
}

/// What to draw for a bot: what it saved, filled in from its id where it saved nothing.
Json appearanceFor(String id, Json saved) =>
    saved.isEmpty ? randomAppearance(id) : {...randomAppearance(id), ..._heads(saved)};

// --- moods -------------------------------------------------------------------------

/// What the bot is doing; each is drawn as one of the robot head's states.
const _actionMood = {
  'navigate': 'browsing',
  'scroll': 'browsing',
  'back': 'browsing',
  'forward': 'browsing',
  'reload': 'browsing',
  'observe': 'browsing',
  'hover': 'browsing',
  'wait': 'thinking',
  'click': 'clicking',
  'select': 'clicking',
  'press': 'clicking',
  'type': 'typing',
  'remember': 'remembering',
  'create_bot': 'creating',
  'ask_bot': 'delegating',
  'bot_answer': 'happy',
};

const _happyFor = Duration(seconds: 12);
const _asleepAfter = Duration(hours: 6);

/// For a list row, from the summary the bot list carries.
String moodOfBot(Bot bot, [DateTime? now]) {
  now ??= DateTime.now();
  final last = bot.lastMessage;
  if (bot.working) return 'thinking';
  if (last?.role == 'approval' || bot.needsAttention) return 'waiting';
  if (last?.role == 'error') return 'error';
  if (last?.role == 'bot' && now.difference(last!.createdAt) < _happyFor) {
    return 'happy';
  }
  if (bot.hidden || now.difference(bot.lastActive) > _asleepAfter) {
    return 'sleeping';
  }
  return 'idle';
}

/// For an open conversation, from the transcript, which says exactly what it is doing.
String moodOfConversation(
  List<BotMessage> messages, {
  required bool working,
  required int waiting,
  DateTime? now,
}) {
  now ??= DateTime.now();
  if (waiting > 0) return 'waiting';
  final last = messages.isEmpty ? null : messages.last;
  if (working) {
    if (last == null || last.role == 'user') return 'thinking';
    if (last.role == 'activity') {
      if (last.ok == false) return 'error';
      return _actionMood[last.actionType] ?? 'thinking';
    }
    return 'thinking';
  }
  if (last == null) return 'idle';
  if (last.role == 'error') return 'error';
  if (last.role == 'system' && RegExp('stop', caseSensitive: false).hasMatch(last.content)) {
    return 'stopped';
  }
  if (last.role == 'system' && last.payload['controller'] == 'human') {
    return 'waiting';
  }
  if (last.role == 'bot') {
    if (last.payload['kind'] == 'ask_user') return 'waiting';
    if (now.difference(last.createdAt) < _happyFor) return 'happy';
  }
  if (now.difference(last.createdAt) > _asleepAfter) return 'sleeping';
  return 'idle';
}
