import 'dart:async';
import 'dart:convert';

import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:http/http.dart' as http;

/// The Orgbots API, as the phone reaches it.
///
/// The app talks to the same web server people open in a browser, through its
/// same-origin proxy (`ui/app/rt/[...path]/route.ts`): `https://server/rt/v1/...`.
/// The API stays a private service behind the web app and the phone needs exactly one
/// address. With members, the session is the web app's own `aor_session` cookie, taken
/// from the sign-in web view and sent as a header here.
///
/// The models are the subset of `ui/lib/api/bots.ts` the app uses, field for field.

const sessionCookie = 'aor_session';

/// The bot's screen is a 1280×800 browser viewport; input is in its pixels.
const viewportWidth = 1280.0;
const viewportHeight = 800.0;

class ApiError implements Exception {
  ApiError(this.message, this.status);
  final String message;
  final int status;

  @override
  String toString() => message;
}

typedef Json = Map<String, dynamic>;

class Api {
  Api({http.Client? client}) : _http = client ?? http.Client();

  final http.Client _http;
  String server = '';
  String? session;

  /// Called on a 401 outside `/auth/`: the session ended.
  VoidCallback? onUnauthorized;

  /// The phone's time zone (`Asia/Kolkata`), sent with every request so the server and
  /// the agents know whose "10 tomorrow" it is; null until the phone has said.
  String? timezone;

  Uri url(String path) => Uri.parse('$server/rt/v1$path');

  /// Headers that carry the session: for the API, and for images and streams the
  /// app loads from the server.
  Map<String, String> get authHeaders => {
    // A browser (the web build) sends the cookie itself and refuses this header.
    if (session != null && !kIsWeb) 'cookie': '$sessionCookie=$session',
  };

  Future<T> _send<T>(
    String method,
    String path, {
    Object? body,
    ({String mediaType, Uint8List bytes})? raw,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (server.isEmpty) throw ApiError('No server is set', 0);
    final request = http.Request(method, url(path))
      ..headers.addAll({'accept': 'application/json', ...authHeaders, 'x-timezone': ?timezone});
    if (raw != null) {
      request.headers['content-type'] = raw.mediaType.isEmpty
          ? 'application/octet-stream'
          : raw.mediaType;
      request.bodyBytes = raw.bytes;
    } else if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      response = await http.Response.fromStream(await _http.send(request).timeout(timeout));
    } on TimeoutException {
      throw ApiError('$server took too long to answer', 0);
    } catch (_) {
      throw ApiError('Can’t reach $server', 0);
    }
    if (response.statusCode == 401 && !path.startsWith('/auth/')) {
      onUnauthorized?.call();
    }
    if (response.statusCode >= 400) {
      var detail = response.body;
      // Another site's error page (a wrong address) says nothing useful in a notice.
      if (detail.trimLeft().startsWith('<')) detail = '';
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map && decoded['detail'] is String) {
          detail = decoded['detail'] as String;
        }
      } catch (_) {
        // A non-JSON error body is still the most useful thing we have.
      }
      throw ApiError(detail.isEmpty ? 'HTTP ${response.statusCode}' : detail, response.statusCode);
    }
    if (response.statusCode == 204 || response.body.isEmpty) return null as T;
    return jsonDecode(utf8.decode(response.bodyBytes)) as T;
  }

  Future<Json> _get(String path, {Duration? timeout}) =>
      _send<Json>('GET', path, timeout: timeout ?? const Duration(seconds: 30));
  Future<Json> _post(String path, [Object? body]) => _send<Json>('POST', path, body: body ?? {});

  // --- endpoints ---------------------------------------------------------------------

  /// Is this an Orgbots server, and who am I on it.
  Future<({String mode, Me? member})> authMe() async {
    final j = await _get('/auth/me', timeout: const Duration(seconds: 10));
    final mode = j['mode'];
    if (mode != 'none' && mode != 'members') {
      throw ApiError('Not an Orgbots server', 0);
    }
    final m = j['member'];
    return (mode: mode as String, member: m is Json ? Me.fromJson(m) : null);
  }

  Future<void> signOut() => _post('/auth/sign-out');

  /// Trade the code a Google or GitHub sign-in sent back to the app, and the secret the
  /// app kept when it started that sign-in, for a session — or, for a member who signs
  /// in in two steps, a challenge waiting for their authenticator app's code
  /// ([finishSecondStep]).
  Future<({String? session, String? challenge})> redeemHandoff(String code, String verifier) async {
    final j = await _post('/auth/handoff', {'code': code, 'verifier': verifier});
    return (session: j['session'] as String?, challenge: j['second_step'] as String?);
  }

  /// The authenticator app's code (or a recovery code) for a sign-in waiting on it.
  Future<String> finishSecondStep(String challenge, String code) async {
    final j = await _post('/auth/second-step', {'challenge': challenge, 'code': code});
    return j['session'] as String;
  }

  /// The person's agents. Without [level], every agent below the main level; `main`,
  /// `project` or `personal` keeps one level (`domain/levels.py`), `all` all of them.
  Future<List<Bot>> listBots({String? level}) async {
    final j = await _get(level == null ? '/bots' : '/bots?level=$level');
    return (j['bots'] as List).cast<Json>().map(Bot.fromJson).toList();
  }

  /// The main agents above every project — the first made, if there are none yet.
  Future<List<Bot>> mainBots() async {
    await mainBot();
    return listBots(level: 'main');
  }

  Future<Bot> getBot(String id) async => Bot.fromJson(await _get('/bots/$id'));

  Future<Bot> createBot(Json draft) async => Bot.fromJson(await _post('/bots', draft));

  /// The template gallery — the same list the web app shows (`org/catalogue.py`). An
  /// admin also sees what waits for approval or is hidden, and may review it. [level]
  /// keeps the main-level shelves or the project-level ones, each with its templates.
  Future<({List<Json> templates, List<Json> categories, bool canReview})> catalogue({
    String? level,
  }) async {
    final j = await _get(
      level == null ? '/templates/catalogue' : '/templates/catalogue?level=$level',
    );
    return (
      templates: (j['templates'] as List).cast<Json>(),
      categories: (j['categories'] as List? ?? const []).cast<Json>(),
      canReview: j['can_review'] == true,
    );
  }

  /// One gallery template as importing it will make it: its brief and its kit.
  Future<Json> catalogueTemplate(String key) =>
      _get('/templates/catalogue/${Uri.encodeComponent(key)}');

  /// Make an agent from a template — `{'catalog': key}` for the gallery — through the
  /// same import every template goes through: allow rules opt-in, routines paused, and
  /// `leave_out` naming the skills and routines the person switched off.
  Future<Bot> importTemplate(Json body) async =>
      Bot.fromJson(await _post('/templates/import', body));

  /// Put an agent, as it is now, in the organization's gallery: waiting for an admin's
  /// approval unless an admin published it. A lead brings its helpers.
  Future<Json> publishTemplate(String botId, {required String category, String blurb = ''}) =>
      _post('/bots/$botId/publish', {'category': category, 'blurb': blurb});

  /// An admin's say over a gallery template: `published` approves or shows it again,
  /// `hidden` takes it out of the gallery.
  Future<Json> reviewTemplate(String key, String status) =>
      _post('/templates/catalogue/${Uri.encodeComponent(key)}/review', {'status': status});

  /// Take a published-here template out of the gallery for good (not a built-in one).
  Future<void> removeTemplate(String key) =>
      _send<Json?>('DELETE', '/templates/catalogue/${Uri.encodeComponent(key)}');

  Future<void> updateBot(String id, Json fields) => _send<Json>('PATCH', '/bots/$id', body: fields);

  Future<void> deleteBot(String id) => _send<Json?>('DELETE', '/bots/$id?with_helpers=false');

  Future<void> markRead(String id) => _post('/bots/$id/read', {'unread': false});

  Future<void> stopBot(String id) => _post('/bots/$id/stop');

  /// One conversation's messages after [after]: the person's current chat with the
  /// bot, or the one [conversation] names (its inner one, to read).
  Future<MessagePage> fetchMessages(String id, int after, {String? conversation}) async =>
      MessagePage.fromJson(
        await _get(
          '/bots/$id/messages?after=$after'
          '${conversation == null ? '' : '&conversation=$conversation'}',
        ),
      );

  /// The bot's history: its chats with the person, latest first, and apart from them
  /// its inner conversation with other agents.
  Future<ChatHistory> conversations(String id) async =>
      ChatHistory.fromJson(await _get('/bots/$id/conversations'));

  /// New chat: an empty one, now the current one.
  Future<void> newConversation(String id) => _post('/bots/$id/conversations');

  /// Back to an earlier chat: the next message continues it.
  Future<void> openConversation(String id, String conversation) =>
      _post('/bots/$id/conversations/$conversation/open');

  /// [voice]: said in a voice chat, so the bot answers in a few spoken sentences.
  Future<Sent> sendMessage(
    String id,
    String text,
    List<String> attachments, {
    bool voice = false,
  }) async => Sent.fromJson(
    await _post('/bots/$id/messages', {
      'text': text,
      'reply_to': null,
      'attachments': attachments,
      'voice': voice,
    }),
  );

  /// A voice chat ended: a card in the conversation with how long it was.
  Future<void> recordVoiceCall(String id, int seconds, int turns) =>
      _post('/bots/$id/voice-calls', {'seconds': seconds, 'turns': turns});

  Future<Sent> decide(String id, String pendingId, String decision) async =>
      Sent.fromJson(await _post('/bots/$id/pending/$pendingId', {'decision': decision}));

  /// The values go in this one request body and nowhere else.
  Future<void> submitCredentials(
    String id,
    String requestId,
    Map<String, String> values,
    bool save,
  ) => _post('/bots/$id/credentials/$requestId', {'values': values, 'save': save});

  Future<void> chooseSavedLogin(String id, String requestId, String entryId) =>
      _post('/bots/$id/credentials/$requestId', {'use_entry_id': entryId});

  Future<void> cancelCredentials(String id, String requestId) =>
      _post('/bots/$id/credentials/$requestId/cancel');

  Future<List<String>> react(String botId, String messageId, String emoji, bool on) async {
    final j = await _post('/bots/$botId/messages/$messageId/reactions', {'emoji': emoji, 'on': on});
    return (j['reactions'] as List).cast<String>();
  }

  /// Upload into the team's drive; a message then carries the returned ids. Each file
  /// goes as its own bytes to `upload-raw`, as the web app sends them: base64 in JSON
  /// is held to a few tens of MB per request.
  Future<List<Attachment>> uploadFiles(
    String id,
    List<({String name, String mediaType, Uint8List bytes})> files, {
    String? folder,
  }) async {
    final stored = <Attachment>[];
    for (final f in files) {
      final j = await _send<Json>(
        'POST',
        '/bots/$id/files/upload-raw?${Uri(queryParameters: {'name': f.name, 'folder': ?folder}).query}',
        raw: (mediaType: f.mediaType, bytes: f.bytes),
        timeout: const Duration(minutes: 5),
      );
      stored.addAll((j['files'] as List).cast<Json>().map(Attachment.fromJson));
    }
    return stored;
  }

  Future<void> setController(String id, String controller) =>
      _post('/bots/$id/computer/control', {'controller': controller});

  /// Your own computer — or, with [botId], the one that bot works on (its team's when
  /// it is shared): reachable (or asleep), its desktop (your own computer's only), and
  /// each bot's screen with who has it and the page it is on.
  Future<Json> computerStatus([String? botId]) =>
      _get(botId == null ? '/computer' : '/computer?bot_id=${Uri.encodeQueryComponent(botId)}');

  /// Brings this bot's window to the front of the computer's desktop.
  Future<void> showScreen(String id) => _post('/bots/$id/computer/front');

  /// The bot's screen, live: a multipart stream of JPEG frames ([streamUrl]).
  Future<http.StreamedResponse> openStream(String botId) =>
      _http.send(http.Request('GET', streamUrl(botId))..headers.addAll(authHeaders));

  Future<String> sendInputs(String id, List<Json> events) async {
    final j = await _post('/bots/$id/computer/inputs', {'events': events});
    return (j['url'] as String?) ?? '';
  }

  Future<Bot> duplicateBot(String id) async => Bot.fromJson(await _post('/bots/$id/duplicate'));

  Future<SearchResult> search(String q) async =>
      SearchResult.fromJson(await _get('/bots/search?${Uri(queryParameters: {'q': q}).query}'));

  // --- the brief, and what changed it

  Future<List<BriefRevision>> listRevisions(String id) async {
    final j = await _get('/bots/$id/brief/revisions');
    return (j['revisions'] as List).cast<Json>().map(BriefRevision.fromJson).toList();
  }

  Future<Bot> restoreRevision(String id, int rev) async =>
      Bot.fromJson(await _post('/bots/$id/brief/revisions/$rev/restore'));

  // --- memory

  Future<List<Memory>> listMemories(String id) async {
    final j = await _get('/bots/$id/memories');
    return (j['memories'] as List).cast<Json>().map(Memory.fromJson).toList();
  }

  Future<void> addMemory(String id, Json memory) => _post('/bots/$id/memories', memory);

  Future<void> editMemory(String id, String memoryId, Json fields) =>
      _send<Json?>('PATCH', '/bots/$id/memories/$memoryId', body: fields);

  Future<void> deleteMemory(String id, String memoryId) =>
      _send<Json?>('DELETE', '/bots/$id/memories/$memoryId');

  Future<void> clearMemories(String id) => _send<Json?>('DELETE', '/bots/$id/memories');

  // --- approval rules

  Future<List<Rule>> listRules(String id) async {
    final j = await _get('/bots/$id/rules');
    return (j['rules'] as List).cast<Json>().map(Rule.fromJson).toList();
  }

  Future<void> putRule(String id, String actionType, String host, String decision) =>
      _post('/bots/$id/rules', {'action_type': actionType, 'host': host, 'decision': decision});

  Future<void> deleteRule(String id, String ruleId) =>
      _send<Json?>('DELETE', '/bots/$id/rules/$ruleId');

  // --- the team's files: any bot on the team gives the same drive

  Future<TeamFiles> listFiles(String id, [String q = '']) async => TeamFiles.fromJson(
    await _get(
      '/bots/$id/files${q.trim().isEmpty ? '' : '?${Uri(queryParameters: {'q': q.trim()}).query}'}',
    ),
  );

  Future<TeamFile> getFile(String id, String fileId) async =>
      TeamFile.fromJson(await _get('/bots/$id/files/$fileId'));

  Future<TeamFile> createFile(String id, String path, String content) async => TeamFile.fromJson(
    _m((await _post('/bots/$id/files', {'path': path, 'content': content}))['file']),
  );

  /// Refused with a 409 when someone (a bot, say) saved over [baseVersion] meanwhile.
  Future<TeamFile> saveFile(String id, String fileId, String content, int baseVersion) async =>
      TeamFile.fromJson(
        _m(
          (await _send<Json>(
            'PATCH',
            '/bots/$id/files/$fileId',
            body: {'content': content, 'base_version': baseVersion},
          ))['file'],
        ),
      );

  Future<void> moveFile(String id, String fileId, String path) =>
      _send<Json?>('PATCH', '/bots/$id/files/$fileId', body: {'path': path});

  Future<void> lockFile(String id, String fileId, bool locked) =>
      _send<Json?>('PATCH', '/bots/$id/files/$fileId', body: {'locked': locked});

  Future<void> deleteFile(String id, String fileId) =>
      _send<Json?>('DELETE', '/bots/$id/files/$fileId');

  Future<void> restoreFile(String id, String fileId) =>
      _post('/bots/$id/files/$fileId/restore', {'version': null});

  Uri rawFileUrl(String id, String fileId) => url('/bots/$id/files/$fileId/raw');

  // --- routines

  Future<List<Routine>> listRoutines(String id) async {
    final j = await _get('/bots/$id/routines');
    return (j['routines'] as List).cast<Json>().map(Routine.fromJson).toList();
  }

  Future<Routine> createRoutine(String id, Json draft) async =>
      Routine.fromJson(await _post('/bots/$id/routines', draft));

  Future<Routine> updateRoutine(String id, String routineId, Json fields) async =>
      Routine.fromJson(await _send<Json>('PATCH', '/bots/$id/routines/$routineId', body: fields));

  Future<void> deleteRoutine(String id, String routineId) =>
      _send<Json?>('DELETE', '/bots/$id/routines/$routineId');

  /// Run it now, drafts only: like a message, it interrupts whatever the bot is doing.
  Future<Sent> testRoutine(String id, String routineId) async =>
      Sent.fromJson(await _post('/bots/$id/routines/$routineId/test'));

  Future<List<RoutineRun>> listRoutineRuns(String id, String routineId) async {
    final j = await _get('/bots/$id/routines/$routineId/runs');
    return (j['runs'] as List).cast<Json>().map(RoutineRun.fromJson).toList();
  }

  // --- skills, shared by every bot

  Future<List<Skill>> listSkills() async {
    final j = await _get('/skills');
    return (j['skills'] as List).cast<Json>().map(Skill.fromJson).toList();
  }

  Future<Skill> createSkill(Json fields) async => Skill.fromJson(await _post('/skills', fields));

  Future<Skill> updateSkill(String id, Json fields) async =>
      Skill.fromJson(await _send<Json>('PATCH', '/skills/$id', body: fields));

  Future<void> deleteSkill(String id) => _send<Json?>('DELETE', '/skills/$id');

  Future<List<MarketSkill>> listMarketplace() async {
    final j = await _get('/marketplace');
    return (j['skills'] as List).cast<Json>().map(MarketSkill.fromJson).toList();
  }

  Future<Skill> installSkill(String key) async =>
      Skill.fromJson(await _post('/marketplace/skills/$key'));

  /// The reply a bot is writing, as it grows (`/bots/{id}/draft`, server-sent events):
  /// each event is `{run_id, step, kind, text}`, or `{text: ""}` once the message has
  /// landed or the bot moved on. Ends when the server closes it (after 15 minutes) or the
  /// subscription is cancelled.
  Stream<Json> draftStream(String botId) async* {
    final request = http.Request('GET', url('/bots/$botId/draft'))
      ..headers.addAll({'accept': 'text/event-stream', ...authHeaders, 'x-timezone': ?timezone});
    final http.StreamedResponse response;
    try {
      response = await _http.send(request);
    } catch (_) {
      return;
    }
    if (response.statusCode >= 400) return;
    var data = <String>[];
    await for (final line
        in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (data.isNotEmpty) {
          try {
            final event = jsonDecode(data.join('\n'));
            if (event is Json) yield event;
          } catch (_) {
            // A malformed event is skipped; the next one says the whole draft again.
          }
          data = [];
        }
      } else if (line.startsWith('data:')) {
        data.add(line.substring(5).trimLeft());
      }
    }
  }

  // --- calendar: the space's own events (`api/calendar.py`)

  /// Occurrences in [start, end) — repeats expanded where each event happens — and the
  /// events they are of.
  Future<CalendarPage> listEvents(DateTime start, DateTime end, {String? projectId}) async {
    final q = {
      'start': start.toUtc().toIso8601String(),
      'end': end.toUtc().toIso8601String(),
      'project_id': ?projectId,
    };
    return CalendarPage.fromJson(await _get('/calendar/events?${Uri(queryParameters: q).query}'));
  }

  Future<CalEvent> createEvent(Json fields, {String? projectId}) async =>
      CalEvent.fromJson(await _post('/calendar/events', {...fields, 'project_id': ?projectId}));

  Future<CalEvent> updateEvent(String id, Json fields) async =>
      CalEvent.fromJson(await _send<Json>('PATCH', '/calendar/events/$id', body: fields));

  /// Cancel one occurrence of a repeating event.
  Future<CalEvent> skipOccurrence(String id, DateTime start) async => CalEvent.fromJson(
    await _post('/calendar/events/$id/skip', {'occurrence': start.toUtc().toIso8601String()}),
  );

  Future<void> deleteEvent(String id) => _send<Json?>('DELETE', '/calendar/events/$id');

  // --- apps (connectors): what agents can call directly (`api/connectors.py`)

  Future<List<Connector>> listConnectors() async {
    final j = await _get('/connectors');
    return (j['connectors'] as List).cast<Json>().map(Connector.fromJson).toList();
  }

  Future<List<MarketConnector>> listMarketConnectors() async {
    final j = await _get('/marketplace/connectors');
    return (j['connectors'] as List).cast<Json>().map(MarketConnector.fromJson).toList();
  }

  /// A marketplace app with a token (`token`) or a login form (`fields`), or neither.
  Future<Connector> installConnector(
    String key, {
    String? token,
    Map<String, String>? fields,
  }) async => Connector.fromJson(
    await _post('/marketplace/connectors/$key', {
      if (token != null && token.isNotEmpty) 'token': token,
      'fields': ?fields,
    }),
  );

  /// "Connect with …": the provider's sign-in link, to open in the browser.
  Future<String> authorizeConnector(String key) async => _s(
    (await _post('/marketplace/connectors/$key/authorize', {
      'return_to': '/',
      'app': true,
    }))['authorize_url'],
  );

  /// Any MCP server, by its address: with a token, or none.
  Future<Connector> addConnector({
    required String title,
    required String url,
    String authKind = 'none',
    String headerName = '',
    String token = '',
  }) async => Connector.fromJson(
    await _post('/connectors', {
      'title': title,
      'url': url,
      'auth_kind': token.isEmpty ? 'none' : authKind,
      'header_name': headerName,
      if (token.isNotEmpty) 'token': token,
    }),
  );

  /// An MCP server that signs in by itself, by its address: its sign-in link.
  Future<String> authorizeConnectorUrl({required String title, required String url}) async => _s(
    (await _post('/connectors/authorize', {
      'title': title,
      'url': url,
      'return_to': '/',
      'app': true,
    }))['authorize_url'],
  );

  Future<String> reconnectConnector(String id) async => _s(
    (await _post('/connectors/$id/reconnect', {'return_to': '/', 'app': true}))['authorize_url'],
  );

  /// Finish a "Connect with …" the system browser brought back (`orgbots://connected`):
  /// the server connects the app only if this session's member started the sign-in.
  Future<String> finishConnector({
    required String state,
    required String code,
    String error = '',
  }) async {
    final j = await _post('/connectors/oauth/finish', {
      'state': state,
      'code': code,
      if (error.isNotEmpty) 'error': error,
    });
    return j['connected'] as String? ?? '';
  }

  Future<Connector> refreshConnector(String id) async =>
      Connector.fromJson(await _post('/connectors/$id/refresh'));

  Future<Connector> updateConnector(String id, Json fields) async =>
      Connector.fromJson(await _send<Json>('PATCH', '/connectors/$id', body: fields));

  Future<void> deleteConnector(String id) => _send<Json?>('DELETE', '/connectors/$id');

  // --- saved logins

  Future<List<VaultEntry>> listVault() async {
    final j = await _get('/vault');
    return (j['entries'] as List).cast<Json>().map(VaultEntry.fromJson).toList();
  }

  Future<void> setVaultAutoUse(String entryId, bool autoUse) =>
      _send<Json?>('PATCH', '/vault/$entryId', body: {'auto_use': autoUse});

  Future<void> deleteVaultEntry(String entryId) => _send<Json?>('DELETE', '/vault/$entryId');

  // --- group chats

  Future<List<Group>> listGroups() async {
    final j = await _get('/groups');
    return (j['groups'] as List).cast<Json>().map(Group.fromJson).toList();
  }

  Future<Group> createGroup(String name, List<String> members, String? lead) async =>
      Group.fromJson(await _post('/groups', {'name': name, 'members': members, 'lead': lead}));

  Future<Group> updateGroup(String id, Json fields) async =>
      Group.fromJson(await _send<Json>('PATCH', '/groups/$id', body: fields));

  Future<void> deleteGroup(String id) => _send<Json?>('DELETE', '/groups/$id');

  // --- the organisation's AI models --------------------------------------------------

  /// The models an admin has made available, and whether this person may change them.
  Future<({List<AiModel> models, bool canManage})> listModels() async {
    final j = await _get('/models');
    return (
      models: (j['models'] as List? ?? const []).cast<Json>().map(AiModel.fromJson).toList(),
      canManage: _b(j['can_manage']),
    );
  }

  /// Every model in the catalog, turned off ones too: for an admin to manage.
  Future<List<AiModel>> manageModels() async {
    final j = await _get('/models/manage');
    return (j['models'] as List? ?? const []).cast<Json>().map(AiModel.fromJson).toList();
  }

  Future<AiModel> createModel(Json fields) async =>
      AiModel.fromJson(await _post('/models', fields));

  Future<AiModel> updateModel(String id, Json fields) async =>
      AiModel.fromJson(await _send<Json>('PATCH', '/models/$id', body: fields));

  Future<void> deleteModel(String id) => _send<Json?>('DELETE', '/models/$id');

  /// Runs this bot's chat on [modelId] at [effort]; nulls go back to automatic.
  Future<void> chooseModel(String botId, {String? modelId, String? effort}) =>
      updateBot(botId, {'model_id': modelId, 'effort': effort});

  // --- projects and the main bot --------------------------------------------------

  Future<List<Project>> listProjects() async {
    final j = await _get('/projects');
    return (j['projects'] as List).cast<Json>().map(Project.fromJson).toList();
  }

  Future<Project> getProject(String id) async => Project.fromJson(await _get('/projects/$id'));

  Future<Project> createProject({
    required String name,
    String description = '',
    String instructions = '',
    List<String> bots = const [],
  }) async => Project.fromJson(
    await _post('/projects', {
      'name': name,
      'description': description,
      'instructions': instructions,
      'bots': bots,
    }),
  );

  /// Profile fields, `pinned`, and `add_bots` / `remove_bots` / `add_groups` /
  /// `remove_groups` — a bot comes and goes with its whole team.
  Future<Project> updateProject(String id, Json fields) async =>
      Project.fromJson(await _send<Json>('PATCH', '/projects/$id', body: fields));

  Future<void> deleteProject(String id) => _send<Json?>('DELETE', '/projects/$id');

  /// A project's task board, the open work first.
  /// What a project's agents recorded for each other — decisions, dates, approvals —
  /// current facts only, newest first.
  Future<List<TeamFact>> listKnowledge(String projectId) async {
    final j = await _get('/projects/$projectId/knowledge');
    return (j['facts'] as List).cast<Json>().map(TeamFact.fromJson).toList();
  }

  Future<List<ProjectTask>> listTasks(String projectId) async {
    final j = await _get('/projects/$projectId/tasks');
    return (j['tasks'] as List).cast<Json>().map(ProjectTask.fromJson).toList();
  }

  Future<ProjectTask> createTask(
    String projectId, {
    required String title,
    String detail = '',
    String? ownerId,
    DateTime? due,
  }) async => ProjectTask.fromJson(
    await _post('/projects/$projectId/tasks', {
      'title': title,
      'detail': detail,
      'owner_bot_id': ?ownerId,
      if (due != null) 'due_at': due.toUtc().toIso8601String(),
    }),
  );

  /// Change a task: its status, owner (`unassign` to take it off anyone), or add a note.
  Future<ProjectTask> updateTask(String projectId, int number, Json fields) async =>
      ProjectTask.fromJson(
        await _send<Json>('PATCH', '/projects/$projectId/tasks/$number', body: fields),
      );

  /// Every team's drive in the project, one section per team.
  Future<List<ProjectDrive>> projectFiles(String id) async {
    final j = await _get('/projects/$id/files');
    return (j['teams'] as List).cast<Json>().map(ProjectDrive.fromJson).toList();
  }

  /// The person's main assistant, made the first time it is asked for.
  Future<Bot> mainBot() async => Bot.fromJson(await _get('/main'));

  Future<({List<GroupMessage> messages, Set<String> working})> groupMessages(
    String id,
    int after,
  ) async {
    final j = await _get('/groups/$id/messages?after=$after');
    return (
      messages: (j['messages'] as List).cast<Json>().map(GroupMessage.fromJson).toList(),
      working: _strings(j['working']).toSet(),
    );
  }

  /// The bots it @names, or the lead if it names nobody, start on it.
  Future<void> postToGroup(String id, String text, {String? threadRoot}) =>
      _post('/groups/$id/messages', {'text': text, 'thread_root': threadRoot});

  Future<void> markGroupRead(String id) => _post('/groups/$id/read');

  Future<List<String>> reactInGroup(String id, String messageId, String emoji, bool on) async {
    final j = await _post('/groups/$id/messages/$messageId/reactions', {'emoji': emoji, 'on': on});
    return _strings(j['reactions']);
  }

  // --- notifications to this phone

  /// Whether the server can send to phones (it has Firebase credentials).
  Future<bool> nativePushAvailable() async => _b((await _get('/push'))['native']);

  /// This phone's Firebase token: from now on, what the browser app would be told
  /// ("a bot replied", "needs you") arrives here too.
  Future<void> registerDevice(String token, String platform, String device) =>
      _post('/push/native', {'token': token, 'platform': platform, 'device': device});

  Future<void> unregisterDevice(String token) =>
      _post('/push/unsubscribe', {'endpoint': 'fcm:$token'});

  Future<void> testPush() => _post('/push/test');

  // --- agents working together --------------------------------------------------------

  Future<List<InboxItem>> inbox({String? projectId}) async {
    final j = await _get('/inbox${projectId == null ? '' : '?project=$projectId'}');
    return ((j['items'] as List?) ?? const []).cast<Json>().map(InboxItem.fromJson).toList();
  }

  Future<void> actOnInbox(String itemId, String action, {String? text, String? toBotId}) => _post(
    '/inbox/${Uri.encodeComponent(itemId)}/act',
    {'action': action, 'text': ?text, 'to_bot_id': ?toBotId},
  );

  Future<List<AgentRequest>> listRequests({String? projectId}) async {
    final j = await _get('/requests${projectId == null ? '' : '?project=$projectId'}');
    return ((j['requests'] as List?) ?? const []).cast<Json>().map(AgentRequest.fromJson).toList();
  }

  Future<void> retryRequest(String id) => _post('/requests/$id/retry');
  Future<void> cancelRequest(String id) => _post('/requests/$id/cancel');
  Future<void> reassignRequest(String id, String toBotId) =>
      _post('/requests/$id/reassign', {'to_bot_id': toBotId});

  /// "Stop it and answer me": the agent's turn for another agent yields to the person's.
  Future<void> interrupt(String botId) => _post('/bots/$botId/interrupt');

  /// Continue / Retry on a message that ended a turn.
  Future<void> resume(String botId, String messageId) =>
      _post('/bots/$botId/resume', {'message_id': messageId});

  Future<List<Json>> listChecks(String botId) async =>
      ((await _get('/bots/$botId/checks'))['checks'] as List? ?? const []).cast<Json>();
  Future<void> cancelCheck(String botId, String checkId) =>
      _send<Json?>('DELETE', '/bots/$botId/checks/$checkId');

  Future<CollabSettingsView> collabSettings({String? projectId}) async =>
      CollabSettingsView.fromJson(
        await _get(projectId == null ? '/main/settings' : '/projects/$projectId/settings'),
      );

  Future<CollabSettingsView> saveCollabSettings(
    Json settings, {
    String? projectId,
    String? preset,
  }) async => CollabSettingsView.fromJson(
    await _send<Json>(
      'PATCH',
      projectId == null ? '/main/settings' : '/projects/$projectId/settings',
      body: {'settings': settings, 'preset': ?preset},
    ),
  );

  Future<List<Json>> projectTimeline(String projectId) async =>
      ((await _get('/projects/$projectId/timeline'))['events'] as List? ?? const []).cast<Json>();

  // --- sheets: the organization's own spreadsheets (`api/sheets.py`)
  //
  // Every sheet lives in one space: a project's (shared by its people and agents) or,
  // with no project, the person's own main space, where their main agents work.

  static String _tzQuery(String? tz) =>
      tz == null || tz.isEmpty ? '' : '?tz=${Uri.encodeQueryComponent(tz)}';

  /// The space's sheets, most recently changed first, and what the space is called.
  Future<({SheetSpace space, List<SheetBrief> sheets})> listSheets({String? projectId}) async {
    final j = await _get(projectId == null ? '/sheets' : '/sheets?project_id=$projectId');
    return (
      space: SheetSpace.fromJson(_m(j['space'])),
      sheets: (j['sheets'] as List? ?? const []).cast<Json>().map(SheetBrief.fromJson).toList(),
    );
  }

  /// Refused (422) when the space already has a sheet by that name.
  Future<SheetFull> createSheet(String name, {String? projectId}) async =>
      SheetFull.fromJson(await _post('/sheets', {'name': name, 'project_id': ?projectId}));

  /// One sheet, worked out where the person is (so `TODAY()` is their today).
  Future<SheetFull> getSheet(String id, {String? tz}) async =>
      SheetFull.fromJson(await _get('/sheets/$id${_tzQuery(tz)}'));

  /// What an open sheet polls: whether anyone, a person or an agent, changed it.
  Future<({int version, String updatedBy})> sheetVersion(String id) async {
    final j = await _get('/sheets/$id/version', timeout: const Duration(seconds: 10));
    return (version: _i(j['version']), updatedBy: _s(j['updated_by']));
  }

  /// Edits in order, all or none (`domain.sheets.apply`); a bad one is refused with a
  /// 422 that says why.
  Future<SheetFull> editSheet(String id, List<Json> ops, {String? tz}) async =>
      SheetFull.fromJson(await _post('/sheets/$id/edits${_tzQuery(tz)}', {'ops': ops}));

  Future<SheetBrief> renameSheet(String id, String name) async =>
      SheetBrief.fromJson(await _send<Json>('PATCH', '/sheets/$id', body: {'name': name}));

  Future<void> deleteSheet(String id) => _send<Json?>('DELETE', '/sheets/$id');

  /// An `.xlsx` or `.csv` file as a new sheet in the space, or as [sheetId]'s tabs.
  Future<SheetFull> importSheet(
    String fileName,
    Uint8List bytes, {
    String? projectId,
    String? sheetId,
  }) async => SheetFull.fromJson(
    await _send<Json>(
      'POST',
      '/sheets/import',
      body: {
        'name': fileName,
        'data': base64Encode(bytes),
        'project_id': ?projectId,
        'sheet_id': ?sheetId,
      },
      timeout: const Duration(minutes: 2),
    ),
  );

  /// The sheet as a file to download: every tab as `.xlsx`, or one tab as `.csv`.
  Uri sheetExportUrl(String id, {String format = 'xlsx', String? tab, String? tz}) => url(
    '/sheets/$id/export?${Uri(queryParameters: {'format': format, 'tab': ?tab, 'tz': ?tz}).query}',
  );

  /// The calculator: an expression in the sheets' formula language — `12*(3+4)`,
  /// `PMT(8%/12,60,-500000)`, `CONVERT(5,"mi","km")`. A 422 when it can't be read.
  Future<CalcResult> calc(String expression, {String? tz}) async =>
      CalcResult.fromJson(await _post('/calc', {'expression': expression, 'tz': ?tz}));

  /// The units `CONVERT` knows, by kind: `{length: [m, km, mi, …], …}`.
  Future<Map<String, List<String>>> calcUnits() async {
    final j = await _get('/calc/units');
    return {for (final MapEntry(:key, :value) in _m(j['units']).entries) key: _strings(value)};
  }

  Uri screenshotUrl(String botId, String screenshotId) =>
      url('/bots/$botId/screenshots/$screenshotId');

  Uri streamUrl(String botId) => url('/bots/$botId/computer/stream');

  // --- billing, AI keys, platform access (`api/billing.py`, `api/platform.py`) -------
  // A 402 from anywhere is a plan's limit; its message says which.

  /// The organization's plan, what it used, the plans it may choose and its payments.
  Future<BillingView> billing() async => BillingView.fromJson(await _get('/billing'));

  /// Start a change of plan: a free plan is [CheckoutResult.done] at once; a paid one
  /// returns the payment provider's page to send the person to.
  Future<CheckoutResult> checkout(
    String planId, {
    String interval = 'month',
    String? provider,
    String returnUrl = '/?settings=billing',
  }) async => CheckoutResult.fromJson(
    await _post('/billing/checkout', {
      'plan_id': planId,
      'interval': interval,
      'provider': ?provider,
      'return_url': returnUrl,
    }),
  );

  /// The card provider's own page for the card on file and invoices.
  Future<String> billingPortal({String returnUrl = '/?settings=billing'}) async =>
      _s((await _post('/billing/portal', {'return_url': returnUrl}))['url']);

  /// Cancel at the end of the period paid for; the billing as it now stands.
  Future<BillingView> cancelPlan() async => BillingView.fromJson(await _post('/billing/cancel'));

  Future<AIKeys> aiKeys() async => AIKeys.fromJson(await _get('/ai-keys'));

  Future<AIKeys> saveAIKey(String provider, {String? apiKey, String? baseUrl}) async =>
      AIKeys.fromJson(
        await _send<Json>(
          'PUT',
          '/ai-keys/${Uri.encodeComponent(provider)}',
          body: {'api_key': ?apiKey, 'base_url': ?baseUrl},
        ),
      );

  Future<AIKeys> deleteAIKey(String provider) async =>
      AIKeys.fromJson(await _send<Json>('DELETE', '/ai-keys/${Uri.encodeComponent(provider)}'));

  /// Whether a key works — the one given, else the one saved — and its models.
  Future<KeyTest> testAIKey(String provider, {String? apiKey, String? baseUrl}) async =>
      KeyTest.fromJson(
        await _send<Json>(
          'POST',
          '/ai-keys/${Uri.encodeComponent(provider)}/test',
          body: {'api_key': ?apiKey, 'base_url': ?baseUrl},
          timeout: const Duration(seconds: 60),
        ),
      );

  /// What the person may open besides their organization: the platform's admin, the
  /// resellers they work for; and which edition the server is.
  Future<PlatformAccess> platformAccess() async =>
      PlatformAccess.fromJson(await _get('/platform/access', timeout: const Duration(seconds: 10)));
}

/// Turn a server address as typed into one we can call: scheme added, path dropped.
/// Without a scheme, a server on this network (a private IP, localhost or `.local`)
/// gets http and anything else https.
String? normalizeServer(String input) {
  var value = input.trim();
  if (value.isEmpty) return null;
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(value)) {
    final host = Uri.tryParse('http://$value')?.host ?? '';
    value = '${_isLocalHost(host) ? 'http' : 'https'}://$value';
  }
  final uri = Uri.tryParse(value);
  // `name@host` is an email address (or credentials), never an Orgbots server.
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
  // The session goes with every request, so plain http only on this network: over the
  // internet it would be readable by anyone on the way. (Android allows cleartext for
  // the app as a whole, for the Wi‑Fi addresses a manifest cannot list; this is the
  // check that holds it to them.)
  if (uri.scheme.toLowerCase() == 'http' && !_isLocalHost(uri.host)) return null;
  return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
}

bool _isLocalHost(String host) {
  if (host == 'localhost' || host.endsWith('.local')) return true;
  final ip = host.split('.').map(int.tryParse).toList();
  if (ip.length != 4 || ip.contains(null)) return false;
  final a = ip[0]!, b = ip[1]!;
  return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31);
}

// --- models --------------------------------------------------------------------------

String _s(Object? v) => v is String ? v : '';
bool _b(Object? v) => v == true;
Json _m(Object? v) => v is Json ? v : <String, dynamic>{};
int _i(Object? v) => (v as num?)?.toInt() ?? 0;
DateTime? _t(Object? v) => v is String ? DateTime.tryParse(v) : null;
List<String> _strings(Object? v) => v is List
    ? [
        for (final x in v)
          if (x is String) x,
      ]
    : [];

class Me {
  Me({required this.id, required this.email, required this.name, required this.role});
  factory Me.fromJson(Json j) =>
      Me(id: _s(j['id']), email: _s(j['email']), name: _s(j['name']), role: _s(j['role']));
  final String id;
  final String email;
  final String name;
  final String role;

  String get initial => (name.isNotEmpty ? name : email).characters.first.toUpperCase();
}

class Bot {
  Bot({
    required this.id,
    required this.name,
    required this.label,
    required this.description,
    required this.brief,
    required this.appearance,
    required this.pinned,
    required this.hidden,
    required this.unread,
    required this.needsAttention,
    required this.working,
    required this.parentBotId,
    required this.visibility,
    required this.updatedAt,
    required this.lastMessage,
    this.briefLocked = false,
    this.autoReview = false,
    this.memoryCount,
    this.projectId,
    this.kind = 'bot',
    this.modelId,
    this.effort,
    this.status = 'idle',
    this.workingFor,
    this.queued = 0,
    this.nextCheckAt,
  });

  factory Bot.fromJson(Json j) => Bot(
    id: _s(j['id']),
    name: _s(j['name']),
    label: _s(j['label']),
    description: _s(j['description']),
    brief: _m(j['brief']),
    appearance: _m(j['appearance']),
    pinned: _b(j['pinned']),
    hidden: _b(j['hidden']),
    unread: _b(j['unread']),
    needsAttention: _b(j['needs_attention']),
    working: _b(j['working']),
    parentBotId: j['parent_bot_id'] as String?,
    visibility: _s(j['visibility']),
    updatedAt: DateTime.tryParse(_s(j['updated_at'])) ?? DateTime.now(),
    lastMessage: j['last_message'] is Json ? BotMessage.fromJson(j['last_message'] as Json) : null,
    briefLocked: _b(j['brief_locked']),
    autoReview: _b(j['auto_review']),
    memoryCount: (j['memory_count'] as num?)?.toInt(),
    projectId: j['project_id'] as String?,
    kind: j['kind'] as String? ?? 'bot',
    modelId: j['model_id'] as String?,
    effort: j['effort'] as String?,
    // A server before live statuses sends none: derived from the two flags it has.
    status:
        j['status'] as String? ??
        (_b(j['needs_attention'])
            ? 'needs_you'
            : _b(j['working'])
            ? 'working'
            : 'idle'),
    workingFor: j['working_for'] as String?,
    queued: _i(j['queued']),
    nextCheckAt: DateTime.tryParse(_s(j['next_check_at']))?.toLocal(),
  );

  /// One status, in this order: needs_you, working_for, working, queued, checks_back, idle.
  final String status;

  /// The agent whose request it is working on now.
  final String? workingFor;

  /// Deliveries and the person's messages waiting for it.
  final int queued;
  final DateTime? nextCheckAt;

  /// The status line every agent row shows.
  String? get statusLine => switch (status) {
    'needs_you' => 'Needs you',
    'working_for' => 'Working for $workingFor',
    'working' => 'Working…',
    'queued' => 'Queued ($queued)',
    'checks_back' when nextCheckAt != null =>
      'Checks back ${nextCheckAt!.hour.toString().padLeft(2, '0')}:'
          '${nextCheckAt!.minute.toString().padLeft(2, '0')}',
    _ => null,
  };

  final String id;
  final String name;
  final String label;
  final String description;
  final Json brief;

  /// The robot head as saved; `{}` means "derive one from the id", as on the web.
  final Json appearance;
  final bool pinned;
  final bool hidden;
  final bool unread;
  final bool needsAttention;
  final bool working;
  final String? parentBotId;
  final String visibility;
  final DateTime updatedAt;
  final BotMessage? lastMessage;

  /// The project its team works in, if any.
  final String? projectId;

  /// `bot`, or `main` for an agent above every project.
  final String kind;

  bool get isMain => kind == 'main';

  /// `main`, `project` (in a project) or `personal` (in none): what it may reach.
  String get level => isMain ? 'main' : (projectId != null ? 'project' : 'personal');

  /// Only the person may change a locked brief; bots are refused.
  final bool briefLocked;

  /// A second model checks this bot's risky steps against what was asked.
  /// The catalog model this bot's chat runs on, and how hard it thinks; null for
  /// the automatic choice, step by step.
  final String? modelId;
  final String? effort;

  final bool autoReview;

  /// Set on the list endpoint.
  final int? memoryCount;

  String get mission => _s(brief['mission']);
  List<String> get duties => _strings(brief['duties']);

  DateTime get lastActive => lastMessage?.createdAt ?? updatedAt;

  /// [model] replaces the model choice, nulls included.
  Bot copyWith({bool? pinned, ({String? modelId, String? effort})? model}) => Bot(
    id: id,
    name: name,
    label: label,
    description: description,
    brief: brief,
    appearance: appearance,
    pinned: pinned ?? this.pinned,
    hidden: hidden,
    unread: unread,
    needsAttention: needsAttention,
    working: working,
    parentBotId: parentBotId,
    visibility: visibility,
    updatedAt: updatedAt,
    lastMessage: lastMessage,
    briefLocked: briefLocked,
    autoReview: autoReview,
    memoryCount: memoryCount,
    projectId: projectId,
    kind: kind,
    modelId: model == null ? modelId : model.modelId,
    effort: model == null ? effort : model.effort,
  );
}

class CredentialField {
  CredentialField(this.key, this.kind, this.label);
  final String key;
  final String kind;
  final String label;
}

class Attachment {
  Attachment({required this.id, required this.name, required this.mediaType});
  factory Attachment.fromJson(Json j) =>
      Attachment(id: _s(j['id']), name: _s(j['name']), mediaType: _s(j['media_type']));
  final String id;
  final String name;
  final String mediaType;
}

class BotMessage {
  BotMessage({
    required this.id,
    required this.seq,
    required this.role,
    required this.content,
    required this.payload,
    required this.createdAt,
    required this.reactions,
  });

  factory BotMessage.fromJson(Json j) => BotMessage(
    id: _s(j['id']),
    seq: (j['seq'] as num?)?.toInt() ?? 0,
    role: _s(j['role']),
    content: _s(j['content']),
    payload: _m(j['payload']),
    createdAt: DateTime.tryParse(_s(j['created_at'])) ?? DateTime.now(),
    reactions: (j['reactions'] is List) ? (j['reactions'] as List).cast<String>() : const [],
  );

  final String id;
  final int seq;

  /// user | bot | activity | approval | system | error | credentials
  final String role;
  final String content;
  final Json payload;
  final DateTime createdAt;
  final List<String> reactions;

  Json get action => _m(payload['action']);
  String get actionType => _s(action['type']);
  bool? get ok => payload['ok'] as bool?;
  String get error => _s(payload['error']);
  String get pendingId => _s(payload['pending_id']);
  String get credentialRequestId => _s(payload['credential_request_id']);
  String get screenshotId => _s(payload['screenshot_id']);
  String get host => _s(payload['host']);
  String get purpose => payload['purpose'] is String ? payload['purpose'] as String : 'sign_in';
  bool get retry => _b(payload['retry']);
  String get fromName => _s(_m(payload['from'])['name']);

  /// Another bot wrote this to the one whose conversation it is in, or answered it.
  String get fromBotId => _s(payload['from_bot_id']);
  String get fromBotName => _s(payload['from_bot_name']);
  String get routine => _s(payload['routine']);

  List<CredentialField> get fields => [
    for (final f in (payload['fields'] is List ? payload['fields'] as List : const []))
      if (f is Json) CredentialField(_s(f['key']), _s(f['kind']), _s(f['label'])),
  ];

  List<({String id, String label})> get savedLogins => [
    for (final s in (payload['saved'] is List ? payload['saved'] as List : const []))
      if (s is Json) (id: _s(s['id']), label: _s(s['label'])),
  ];

  List<Attachment> get attachments => [
    for (final a in (payload['attachments'] is List ? payload['attachments'] as List : const []))
      if (a is Json) Attachment.fromJson(a),
  ];
}

class MessagePage {
  MessagePage(
    this.messages,
    this.pending,
    this.asking,
    this.working, [
    this.conversationId,
    this.cards = const [],
    this.queued = const [],
    this.workingFor,
  ]);
  factory MessagePage.fromJson(Json j) => MessagePage(
    (j['messages'] as List).cast<Json>().map(BotMessage.fromJson).toList(),
    ((j['pending'] as List?) ?? const []).cast<String>().toSet(),
    ((j['credential_requests'] as List?) ?? const []).cast<String>().toSet(),
    _b(j['working']),
    j['conversation_id'] as String?,
    ((j['cards'] as List?) ?? const []).cast<Json>().map(PendingCard.fromJson).toList(),
    ((j['queued'] as List?) ?? const []).cast<String>(),
    j['working_for'] as String?,
  );

  /// Every card the bot waits on, in any of its conversations.
  final List<PendingCard> cards;

  /// The person's messages waiting behind a turn for another agent.
  final List<String> queued;

  /// The agent whose request the bot's turn is on, while it works.
  final String? workingFor;
  final List<BotMessage> messages;
  final Set<String> pending;
  final Set<String> asking;
  final bool working;

  /// The conversation these are from; null from a server without conversations.
  final String? conversationId;
}

/// A card the bot waits on; `origin` says whose work it is when it is not in this chat.
class PendingCard {
  PendingCard(this.id, this.kind, this.conversationId, this.here, this.origin);
  factory PendingCard.fromJson(Json j) => PendingCard(
    _s(j['id']),
    _s(j['kind']),
    j['conversation_id'] as String?,
    _b(j['here']),
    j['origin'] as String?,
  );
  final String id;

  /// approval or credentials.
  final String kind;
  final String? conversationId;
  final bool here;
  final String? origin;
}

/// One of a bot's conversations: a `chat` with its person, or a `peer` thread with an agent.
class ChatSummary {
  ChatSummary({
    required this.id,
    required this.kind,
    required this.title,
    required this.messages,
    required this.last,
    required this.current,
    required this.updatedAt,
  });
  factory ChatSummary.fromJson(Json j) => ChatSummary(
    id: _s(j['id']),
    kind: _s(j['kind']),
    title: _s(j['title']),
    messages: (j['messages'] as num?)?.toInt() ?? 0,
    last: _s(j['last']),
    current: _b(j['current']),
    updatedAt: DateTime.tryParse(_s(j['updated_at'])) ?? DateTime.now(),
  );
  final String id;
  final String kind;
  final String title;
  final int messages;
  final String last;
  final bool current;
  final DateTime updatedAt;
}

class ChatHistory {
  ChatHistory(this.chats, this.inner, [this.peers = const []]);
  factory ChatHistory.fromJson(Json j) => ChatHistory(
    ((j['conversations'] as List?) ?? const []).cast<Json>().map(ChatSummary.fromJson).toList(),
    j['inner'] is Json ? ChatSummary.fromJson(j['inner'] as Json) : null,
    ((j['peers'] as List?) ?? const []).cast<Json>().map(ChatSummary.fromJson).toList(),
  );

  /// One thread per agent the bot works with, latest first. A server before peer
  /// threads sends only `inner`, which stands in for them.
  final List<ChatSummary> peers;
  List<ChatSummary> get threads => peers.isNotEmpty ? peers : [?inner];

  /// The person's chats, latest first.
  final List<ChatSummary> chats;

  /// Where other agents' messages to the bot went; null when none has written.
  final ChatSummary? inner;
}

class Sent {
  Sent(this.admitted, this.refusalReason, [this.queued = false]);
  factory Sent.fromJson(Json? j) =>
      Sent(j == null || j['admitted'] != false, j?['refusal_reason'] as String?, _b(j?['queued']));
  final bool admitted;
  final String? refusalReason;

  /// Waiting for a turn the bot is doing for another agent.
  final bool queued;
}

/// Something across the person's agents that needs them (`/v1/inbox`).
class InboxItem {
  InboxItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.detail,
    required this.botId,
    required this.botName,
    required this.projectId,
    required this.projectName,
    required this.since,
    required this.actions,
  });
  factory InboxItem.fromJson(Json j) => InboxItem(
    id: _s(j['id']),
    kind: _s(j['kind']),
    title: _s(j['title']),
    detail: _s(j['detail']),
    botId: j['bot_id'] as String?,
    botName: _s(j['bot_name']),
    projectId: j['project_id'] as String?,
    projectName: j['project_name'] as String?,
    since: DateTime.tryParse(_s(j['since']))?.toLocal() ?? DateTime.now(),
    actions: ((j['actions'] as List?) ?? const []).cast<String>(),
  );
  final String id;
  final String kind;
  final String title;
  final String detail;
  final String? botId;
  final String botName;
  final String? projectId;
  final String? projectName;
  final DateTime since;
  final List<String> actions;
}

/// An ask from one agent to another, and where it stands (`/v1/requests`).
class AgentRequest {
  AgentRequest({
    required this.id,
    required this.kind,
    required this.state,
    required this.stateReason,
    required this.summary,
    required this.fromBotId,
    required this.fromName,
    required this.toBotId,
    required this.toName,
    required this.open,
    required this.createdAt,
  });
  factory AgentRequest.fromJson(Json j) => AgentRequest(
    id: _s(j['id']),
    kind: _s(j['kind']),
    state: _s(j['state']),
    stateReason: _s(j['state_reason']),
    summary: _s(j['summary']),
    fromBotId: j['from_bot_id'] as String?,
    fromName: j['from_name'] as String?,
    toBotId: _s(j['to_bot_id']),
    toName: j['to_name'] as String?,
    open: _b(j['open']),
    createdAt: DateTime.tryParse(_s(j['created_at']))?.toLocal() ?? DateTime.now(),
  );
  final String id;
  final String kind;
  final String state;
  final String stateReason;
  final String summary;
  final String? fromBotId;
  final String? fromName;
  final String toBotId;
  final String? toName;
  final bool open;
  final DateTime createdAt;
}

/// A project's or the main agent's collaboration settings, with where each value comes from.
class CollabSettingsView {
  CollabSettingsView(this.settings, this.source, this.presets);
  factory CollabSettingsView.fromJson(Json j) => CollabSettingsView(
    _m(j['settings']),
    _m(j['source']).map((k, v) => MapEntry(k, _s(v))),
    _m(j['presets']).map((k, v) => MapEntry(k, _m(v))),
  );
  final Json settings;
  final Map<String, String> source;
  final Map<String, Json> presets;
}

class SearchResult {
  SearchResult(this.bots, this.messages);
  factory SearchResult.fromJson(Json j) =>
      SearchResult(((j['bots'] as List?) ?? const []).cast<Json>().map(Bot.fromJson).toList(), [
        for (final m in ((j['messages'] as List?) ?? const []).cast<Json>())
          (botId: _s(m['bot_id']), botName: _s(m['bot_name']), message: BotMessage.fromJson(m)),
      ]);
  final List<Bot> bots;
  final List<({String botId, String botName, BotMessage message})> messages;
}

class BriefRevision {
  BriefRevision({
    required this.rev,
    required this.brief,
    required this.editorKind,
    required this.editorName,
    required this.reason,
    required this.changed,
    required this.createdAt,
  });
  factory BriefRevision.fromJson(Json j) => BriefRevision(
    rev: _i(j['rev']),
    brief: _m(j['brief']),
    editorKind: _s(j['editor_kind']),
    editorName: _s(j['editor_name']),
    reason: _s(j['reason']),
    changed: _strings(j['changed']),
    createdAt: _t(j['created_at']) ?? DateTime.now(),
  );
  final int rev;
  final Json brief;

  /// person | self | parent
  final String editorKind;
  final String editorName;
  final String reason;
  final List<String> changed;
  final DateTime createdAt;
}

/// preference | person | fact | skill | episode
const memoryKinds = ['preference', 'person', 'fact', 'skill', 'episode'];

class Memory {
  Memory({
    required this.id,
    required this.handle,
    required this.kind,
    required this.content,
    required this.importance,
    required this.pinned,
    required this.sourceKind,
    required this.sourceName,
    required this.recallCount,
    required this.updatedAt,
  });
  factory Memory.fromJson(Json j) => Memory(
    id: _s(j['id']),
    handle: _s(j['handle']),
    kind: _s(j['kind']),
    content: _s(j['content']),
    importance: _i(j['importance']),
    pinned: _b(j['pinned']),
    sourceKind: _s(j['source_kind']),
    sourceName: _s(j['source_name']),
    recallCount: _i(j['recall_count']),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
  );
  final String id;

  /// The short id the bot sees, e.g. `a1b2c3`.
  final String handle;
  final String kind;
  final String content;
  final int importance;
  final bool pinned;

  /// self | person | parent | system
  final String sourceKind;
  final String sourceName;
  final int recallCount;
  final DateTime updatedAt;
}

class Rule {
  Rule({required this.id, required this.actionType, required this.host, required this.decision});
  factory Rule.fromJson(Json j) => Rule(
    id: _s(j['id']),
    actionType: _s(j['action_type']),
    host: _s(j['host']),
    decision: _s(j['decision']),
  );
  final String id;
  final String actionType;
  final String host;

  /// ask | allow | deny: "deny" refuses the step rather than asking.
  final String decision;
}

/// A file in a team's shared drive. Listings carry no [content]; one file does.
class TeamFile {
  TeamFile({
    required this.id,
    required this.path,
    required this.name,
    required this.folder,
    required this.version,
    required this.locked,
    required this.updatedByKind,
    required this.updatedByName,
    required this.updatedAt,
    required this.deletedAt,
    required this.mediaType,
    required this.bytes,
    required this.binary,
    required this.kind,
    required this.content,
    required this.snippet,
  });
  factory TeamFile.fromJson(Json j) => TeamFile(
    id: _s(j['id']),
    path: _s(j['path']),
    name: _s(j['name']),
    folder: _s(j['folder']),
    version: _i(j['version']),
    locked: _b(j['locked']),
    updatedByKind: _s(j['updated_by_kind']),
    updatedByName: _s(j['updated_by_name']),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
    deletedAt: _t(j['deleted_at']),
    mediaType: _s(j['media_type']),
    bytes: _i(j['bytes']),
    binary: _b(j['binary']),
    kind: _s(j['kind']),
    content: j['content'] as String?,
    snippet: j['snippet'] as String?,
  );
  final String id;
  final String path;
  final String name;
  final String folder;
  final int version;

  /// Only the person may change a locked file; bots are refused.
  final bool locked;
  final String updatedByKind;
  final String updatedByName;
  final DateTime updatedAt;

  /// Set when the file is in the trash.
  final DateTime? deletedAt;

  /// An image, a PDF or a document keeps its bytes; [content] is then the text read out
  /// of it (empty for an image), and it cannot be edited as text.
  final String mediaType;
  final int bytes;
  final bool binary;

  /// text | image | PDF | Word document | spreadsheet | presentation | file
  final String kind;
  final String? content;

  /// A search match: the text around the first hit.
  final String? snippet;
}

class TeamFiles {
  TeamFiles(this.members, this.files, this.trash, this.matches);
  factory TeamFiles.fromJson(Json j) {
    List<TeamFile> files(Object? v) =>
        (v is List ? v : const []).cast<Json>().map(TeamFile.fromJson).toList();
    return TeamFiles(
      [
        for (final m in (_m(j['team'])['members'] as List? ?? const []).cast<Json>())
          (id: _s(m['id']), name: _s(m['name'])),
      ],
      files(j['files']),
      files(j['trash']),
      j['matches'] == null ? null : files(j['matches']),
    );
  }
  final List<({String id, String name})> members;
  final List<TeamFile> files;
  final List<TeamFile> trash;

  /// Only when searched.
  final List<TeamFile>? matches;
}

class RoutineRun {
  RoutineRun({
    required this.id,
    required this.trigger,
    required this.status,
    required this.detail,
    required this.createdAt,
  });
  factory RoutineRun.fromJson(Json j) => RoutineRun(
    id: _s(j['id']),
    trigger: _s(j['trigger']),
    status: _s(j['status']),
    detail: _s(j['detail']),
    createdAt: _t(j['created_at']) ?? DateTime.now(),
  );
  final String id;

  /// schedule | event | test
  final String trigger;

  /// queued | started | refused | skipped | missed
  final String status;
  final String detail;
  final DateTime createdAt;
}

class Routine {
  Routine({
    required this.id,
    required this.name,
    required this.instruction,
    required this.kind,
    required this.cron,
    required this.timezone,
    required this.schedule,
    required this.source,
    required this.hookUrl,
    required this.match,
    required this.hasSecret,
    required this.needsSecret,
    required this.approval,
    required this.active,
    required this.nextFireAt,
    required this.lastFiredAt,
    required this.fireCount,
    required this.lastRun,
  });
  factory Routine.fromJson(Json j) => Routine(
    id: _s(j['id']),
    name: _s(j['name']),
    instruction: _s(j['instruction']),
    kind: _s(j['kind']),
    cron: j['cron'] as String?,
    timezone: _s(j['timezone']),
    schedule: _s(j['schedule']),
    source: j['source'] as String?,
    hookUrl: j['hook_url'] as String?,
    match: (
      events: _strings(_m(j['match'])['events']),
      contains: _s(_m(j['match'])['contains']),
      actor: _s(_m(j['match'])['actor']),
    ),
    hasSecret: _b(j['has_secret']),
    needsSecret: _b(j['needs_secret']),
    approval: _s(j['approval']),
    active: _b(j['active']),
    nextFireAt: _t(j['next_fire_at']),
    lastFiredAt: _t(j['last_fired_at']),
    fireCount: _i(j['fire_count']),
    lastRun: j['last_run'] is Json ? RoutineRun.fromJson(j['last_run'] as Json) : null,
  );
  final String id;
  final String name;
  final String instruction;

  /// schedule | event
  final String kind;
  final String? cron;
  final String timezone;

  /// The schedule as a person says it ("Weekdays at 08:00"); empty for an event routine.
  final String schedule;

  /// webhook | github | slack, for an event routine.
  final String? source;
  final String? hookUrl;

  /// Which deliveries start an event routine; empty fields match anything.
  final ({List<String> events, String contains, String actor}) match;
  final bool hasSecret;
  final bool needsSecret;

  /// default | drafts
  final String approval;
  final bool active;
  final DateTime? nextFireAt;
  final DateTime? lastFiredAt;
  final int fireCount;
  final RoutineRun? lastRun;
}

class Skill {
  Skill({
    required this.id,
    required this.name,
    required this.title,
    required this.when,
    required this.inputs,
    required this.steps,
    required this.checks,
    required this.output,
    required this.approvals,
    required this.status,
    required this.source,
    required this.useCount,
    required this.updatedByName,
    required this.updatedAt,
    this.botIds = const [],
  });
  factory Skill.fromJson(Json j) => Skill(
    id: _s(j['id']),
    name: _s(j['name']),
    title: _s(j['title']),
    when: _s(j['when']),
    inputs: _s(j['inputs']),
    steps: _strings(j['steps']),
    checks: _s(j['checks']),
    output: _s(j['output']),
    approvals: _s(j['approvals']),
    status: _s(j['status']),
    source: _s(j['source']),
    useCount: _i(j['use_count']),
    updatedByName: _s(j['updated_by_name']),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
    botIds: _strings(j['bot_ids']),
  );
  final String id;

  /// Called as `/name` in a message.
  final String name;
  final String title;

  /// When to use it.
  final String when;
  final String inputs;
  final List<String> steps;
  final String checks;
  final String output;
  final String approvals;

  /// A draft is not offered to bots until a person marks it ready.
  final String status;

  /// person | bot | demonstration | marketplace | template
  final String source;

  /// The agents it is for; empty means every agent.
  final List<String> botIds;

  /// Whether [botId] may be offered it: everyone's, or one it names.
  bool isFor(String botId) => botIds.isEmpty || botIds.contains(botId);
  final int useCount;
  final String updatedByName;
  final DateTime updatedAt;
}

class MarketSkill {
  MarketSkill({
    required this.key,
    required this.name,
    required this.title,
    required this.category,
    required this.blurb,
    required this.installed,
  });
  factory MarketSkill.fromJson(Json j) => MarketSkill(
    key: _s(j['key']),
    name: _s(j['name']),
    title: _s(j['title']),
    category: _s(j['category']),
    blurb: _s(j['blurb']),
    installed: _b(j['installed']),
  );
  final String key;
  final String name;
  final String title;
  final String category;
  final String blurb;
  final bool installed;
}

class CalendarPage {
  CalendarPage({required this.occurrences, required this.events, required this.label});
  factory CalendarPage.fromJson(Json j) {
    final events = {for (final e in _m(j['events']).entries) e.key: CalEvent.fromJson(_m(e.value))};
    return CalendarPage(
      events: events,
      label: _s(_m(j['space'])['label']),
      occurrences: (j['occurrences'] as List? ?? const [])
          .cast<Json>()
          .map((o) => CalOccurrence.fromJson(o, events))
          .whereType<CalOccurrence>()
          .toList(),
    );
  }
  final List<CalOccurrence> occurrences;
  final Map<String, CalEvent> events;
  final String label;
}

/// One time an event happens.
class CalOccurrence {
  CalOccurrence({required this.event, required this.start, required this.end});
  static CalOccurrence? fromJson(Json j, Map<String, CalEvent> events) {
    final event = events[_s(j['event_id'])];
    final start = _t(j['start']);
    final end = _t(j['end']);
    if (event == null || start == null || end == null) return null;
    return CalOccurrence(event: event, start: start.toLocal(), end: end.toLocal());
  }

  final CalEvent event;
  final DateTime start;
  final DateTime end;
}

class CalAttendee {
  CalAttendee({required this.kind, required this.name, this.id = '', this.email = ''});
  factory CalAttendee.fromJson(Json j) => CalAttendee(
    kind: _s(j['kind']) == 'agent' ? 'agent' : 'person',
    name: _s(j['name']),
    id: _s(j['id']),
    email: _s(j['email']),
  );

  /// `person` or `agent` — an agent attending is woken when the event starts.
  final String kind;
  final String name;
  final String id;
  final String email;

  Json toJson() => {'kind': kind, 'name': name, 'id': id, 'email': email};
}

/// An event, or a repeating series of them.
class CalEvent {
  CalEvent({
    required this.id,
    required this.projectId,
    required this.title,
    required this.start,
    required this.end,
    required this.timezone,
    required this.allDay,
    required this.repeat,
    required this.repeatText,
    required this.location,
    required this.notes,
    required this.attendees,
    required this.reminders,
    required this.createdBy,
    required this.updatedBy,
  });
  factory CalEvent.fromJson(Json j) => CalEvent(
    id: _s(j['id']),
    projectId: j['project_id'] as String?,
    title: _s(j['title']),
    start: (_t(j['start']) ?? DateTime.now()).toLocal(),
    end: (_t(j['end']) ?? DateTime.now()).toLocal(),
    timezone: _s(j['timezone']),
    allDay: _b(j['all_day']),
    repeat: _s(j['repeat']),
    repeatText: _s(j['repeat_text']),
    location: _s(j['location']),
    notes: _s(j['notes']),
    attendees: (j['attendees'] as List? ?? const [])
        .cast<Json>()
        .map(CalAttendee.fromJson)
        .toList(),
    reminders: (j['reminders'] as List? ?? const []).map(_i).toList(),
    createdBy: _s(j['created_by']),
    updatedBy: _s(j['updated_by']),
  );
  final String id;
  final String? projectId;
  final String title;

  /// The first occurrence.
  final DateTime start;
  final DateTime end;
  final String timezone;
  final bool allDay;

  /// The repeat as an RRULE (empty for none), and in words.
  final String repeat;
  final String repeatText;
  final String location;
  final String notes;
  final List<CalAttendee> attendees;

  /// Minutes before each occurrence when the phone reminds.
  final List<int> reminders;
  final String createdBy;
  final String updatedBy;

  bool get repeats => repeat.isNotEmpty;
}

/// An app the organization connected: agents call its tools directly.
class Connector {
  Connector({
    required this.id,
    required this.name,
    required this.title,
    required this.url,
    required this.status,
    required this.lastError,
    required this.enabled,
    required this.hasToken,
    required this.catalogKey,
    required this.builtIn,
    required this.connect,
    required this.icon,
    required this.tools,
  });
  factory Connector.fromJson(Json j) => Connector(
    id: _s(j['id']),
    name: _s(j['name']),
    title: _s(j['title']),
    url: _s(j['url']),
    status: _s(j['status']),
    lastError: _s(j['last_error']),
    enabled: _b(j['enabled']),
    hasToken: _b(j['has_token']),
    catalogKey: j['catalog_key'] as String?,
    builtIn: _b(j['built_in']),
    connect: _s(j['connect']),
    icon: AppIcon.fromJson(_m(j['icon']), _s(j['title'])),
    tools: (j['tools'] as List? ?? const []).cast<Json>().map(ConnectorTool.fromJson).toList(),
  );
  final String id;
  final String name;
  final String title;
  final String url;

  /// `ok`, or `error` with [lastError] saying why.
  final String status;
  final String lastError;
  final bool enabled;
  final bool hasToken;
  final String? catalogKey;

  /// Spoken by Orgbots itself (mail, Google, Microsoft, Slack…), not a hosted server.
  final bool builtIn;

  /// `oauth` (signed in), `login` (a form, like a mailbox's) or `token`.
  final String connect;
  final AppIcon icon;
  final List<ConnectorTool> tools;

  bool get ok => status == 'ok';
}

class ConnectorTool {
  ConnectorTool({required this.name, required this.description, required this.readOnly});
  factory ConnectorTool.fromJson(Json j) => ConnectorTool(
    name: _s(j['name']),
    description: _s(j['description']),
    readOnly: _b(j['read_only']),
  );
  final String name;
  final String description;

  /// Runs without asking; anything else asks the person first.
  final bool readOnly;
}

/// How an app looks in a list: its brand mark (one SVG path on a 24×24 canvas), drawn
/// white on its colour, or with no mark its initial.
class AppIcon {
  const AppIcon({required this.mark, required this.color, required this.letter});
  factory AppIcon.fromJson(Json j, String title) => AppIcon(
    mark: j['mark'] is String ? j['mark'] as String : null,
    color: _hexColor(_s(j['color'])) ?? const Color(0xFF4B5563),
    letter: _s(j['letter']).isNotEmpty
        ? _s(j['letter'])
        : (title.isEmpty ? '?' : title.substring(0, 1).toUpperCase()),
  );
  final String? mark;
  final Color color;
  final String letter;
}

Color? _hexColor(String hex) {
  final digits = hex.replaceFirst('#', '');
  final value = digits.length == 6 ? int.tryParse(digits, radix: 16) : null;
  return value == null ? null : Color(0xFF000000 | value);
}

/// One field of a login app's form (a mailbox's address and app password, …).
class ConnectorField {
  ConnectorField({
    required this.key,
    required this.label,
    required this.secret,
    required this.optional,
    required this.placeholder,
    required this.help,
  });
  factory ConnectorField.fromJson(Json j) => ConnectorField(
    key: _s(j['key']),
    label: _s(j['label']),
    secret: _b(j['secret']),
    optional: _b(j['optional']),
    placeholder: _s(j['placeholder']),
    help: _s(j['help']),
  );
  final String key;
  final String label;
  final bool secret;
  final bool optional;
  final String placeholder;
  final String help;
}

class MarketConnector {
  MarketConnector({
    required this.key,
    required this.title,
    required this.category,
    required this.blurb,
    required this.connect,
    required this.builtIn,
    required this.icon,
    required this.keyHelp,
    required this.needsToken,
    required this.fields,
    required this.ready,
    required this.setup,
    required this.installed,
  });
  factory MarketConnector.fromJson(Json j) => MarketConnector(
    key: _s(j['key']),
    title: _s(j['title']),
    category: _s(j['category']),
    blurb: _s(j['blurb']),
    connect: _s(j['connect']),
    builtIn: _b(j['built_in']),
    icon: AppIcon.fromJson(_m(j['icon']), _s(j['title'])),
    keyHelp: _s(j['key_help']),
    needsToken: _b(j['needs_token']),
    fields: (j['fields'] as List? ?? const []).cast<Json>().map(ConnectorField.fromJson).toList(),
    ready: j['ready'] != false,
    setup: _s(j['setup']),
    installed: _b(j['installed']),
  );
  final String key;
  final String title;
  final String category;
  final String blurb;

  /// `oauth`, `login`, `token` or `none`.
  final String connect;
  final bool builtIn;
  final AppIcon icon;
  final String keyHelp;
  final bool needsToken;
  final List<ConnectorField> fields;

  /// False for a sign-in app this server's admin has not set up yet ([setup] says how).
  final bool ready;
  final String setup;
  final bool installed;
}

class VaultEntry {
  VaultEntry({
    required this.id,
    required this.host,
    required this.label,
    required this.kinds,
    required this.autoUse,
    required this.useCount,
    required this.lastUsedAt,
  });
  factory VaultEntry.fromJson(Json j) => VaultEntry(
    id: _s(j['id']),
    host: _s(j['host']),
    label: _s(j['label']),
    kinds: _strings(j['kinds']),
    autoUse: _b(j['auto_use']),
    useCount: _i(j['use_count']),
    lastUsedAt: _t(j['last_used_at']),
  );
  final String id;
  final String host;
  final String label;
  final List<String> kinds;
  final bool autoUse;
  final int useCount;
  final DateTime? lastUsedAt;
}

class GroupMember {
  GroupMember({required this.id, required this.name, required this.label, required this.working});
  factory GroupMember.fromJson(Json j) => GroupMember(
    id: _s(j['id']),
    name: _s(j['name']),
    label: _s(j['label']),
    working: _b(j['working']),
  );
  final String id;
  final String name;
  final String label;
  final bool working;
}

class GroupMessage {
  GroupMessage({
    required this.id,
    required this.seq,
    required this.authorKind,
    required this.authorBotId,
    required this.authorName,
    required this.content,
    required this.payload,
    required this.threadRoot,
    required this.createdAt,
    required this.reactions,
  });
  factory GroupMessage.fromJson(Json j) => GroupMessage(
    id: _s(j['id']),
    seq: _i(j['seq']),
    authorKind: _s(j['author_kind']),
    authorBotId: j['author_bot_id'] as String?,
    authorName: _s(j['author_name']),
    content: _s(j['content']),
    payload: _m(j['payload']),
    threadRoot: j['thread_root'] as String?,
    createdAt: _t(j['created_at']) ?? DateTime.now(),
    reactions: _strings(j['reactions']),
  );
  final String id;
  final int seq;

  /// person | bot | system
  final String authorKind;
  final String? authorBotId;
  final String authorName;
  final String content;
  final Json payload;

  /// Set on a reply in a thread: the message the thread hangs off.
  final String? threadRoot;
  final DateTime createdAt;
  final List<String> reactions;
}

class Group {
  Group({
    required this.id,
    required this.name,
    required this.leadBotId,
    required this.members,
    required this.unread,
    required this.updatedAt,
    required this.lastMessage,
  });
  factory Group.fromJson(Json j) => Group(
    id: _s(j['id']),
    name: _s(j['name']),
    leadBotId: j['lead_bot_id'] as String?,
    members: ((j['members'] as List?) ?? const []).cast<Json>().map(GroupMember.fromJson).toList(),
    unread: _b(j['unread']),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
    lastMessage: j['last_message'] is Json
        ? GroupMessage.fromJson(j['last_message'] as Json)
        : null,
  );
  final String id;
  final String name;

  /// Answers a message that names nobody.
  final String? leadBotId;
  final List<GroupMember> members;
  final bool unread;
  final DateTime updatedAt;
  final GroupMessage? lastMessage;

  bool get working => members.any((m) => m.working);
  DateTime get lastActive => lastMessage?.createdAt ?? updatedAt;
}

/// A person's bot teams gathered around one piece of ongoing work.
class Project {
  Project({
    required this.id,
    required this.name,
    required this.description,
    required this.instructions,
    required this.pinned,
    required this.bots,
    required this.groups,
    required this.lastActive,
    this.permissions = const {},
    this.permissionNames = const {},
    this.roles = const {},
    this.tasksOpen = 0,
  });
  factory Project.fromJson(Json j) => Project(
    id: _s(j['id']),
    name: _s(j['name']),
    description: _s(j['description']),
    instructions: _s(j['instructions']),
    pinned: _b(j['pinned']),
    bots: ((j['bots'] as List?) ?? const []).cast<Json>().map(ProjectBot.fromJson).toList(),
    groups: _strings(j['groups']),
    lastActive: _t(j['last_active']) ?? _t(j['updated_at']) ?? DateTime.now(),
    permissions: {
      for (final MapEntry(:key, :value) in _m(j['permissions']).entries) key: _strings(value),
    },
    permissionNames: {
      for (final MapEntry(:key, :value) in _m(j['permission_names']).entries) key: _s(value),
    },
    roles: {for (final MapEntry(:key, :value) in _m(j['roles']).entries) key: _s(value)},
    tasksOpen: (j['tasks_open'] as num?)?.toInt() ?? 0,
  );
  final String id;
  final String name;
  final String description;

  /// What each role may do here (`domain.roles`): role → its permissions.
  final Map<String, List<String>> permissions;

  /// What each permission means, in words.
  final Map<String, String> permissionNames;

  /// What each role is for, in words.
  final Map<String, String> roles;
  final int tasksOpen;

  /// What every bot in it works under, alongside its own brief.
  final String instructions;
  final bool pinned;
  final List<ProjectBot> bots;
  final List<String> groups;
  final DateTime lastActive;

  bool get working => bots.any((b) => b.working);
  bool get needsAttention => bots.any((b) => b.needsAttention);
  bool get unread => bots.any((b) => b.unread);

  /// Each team's lead (or, where its lead is not visible, its first bot).
  List<ProjectBot> get leads => [
    for (final b in bots)
      if (b.parentBotId == null || !bots.any((o) => o.id == b.parentBotId)) b,
  ];
}

class ProjectBot {
  ProjectBot({
    required this.id,
    required this.name,
    required this.label,
    required this.parentBotId,
    required this.appearance,
    required this.unread,
    required this.needsAttention,
    required this.working,
    this.role = 'member',
  });
  factory ProjectBot.fromJson(Json j) => ProjectBot(
    id: _s(j['id']),
    name: _s(j['name']),
    label: _s(j['label']),
    parentBotId: j['parent_bot_id'] as String?,
    appearance: _m(j['appearance']),
    unread: _b(j['unread']),
    needsAttention: _b(j['needs_attention']),
    working: _b(j['working']),
    role: _s(j['role']).isEmpty ? 'member' : _s(j['role']),
  );
  final String id;
  final String name;
  final String label;
  final String? parentBotId;

  /// Lead, member or reviewer: what it is in the project.
  final String role;
  final Json appearance;
  final bool unread;
  final bool needsAttention;
  final bool working;
}

/// One team's drive in a project: its lead, and its files (opened through the lead).
class ProjectDrive {
  ProjectDrive({required this.leadId, required this.leadName, required this.files});
  factory ProjectDrive.fromJson(Json j) {
    final lead = _m(j['lead']);
    return ProjectDrive(
      leadId: _s(lead['id']),
      leadName: _s(lead['name']),
      files: ((j['files'] as List?) ?? const []).cast<Json>().map(TeamFile.fromJson).toList(),
    );
  }
  final String leadId;
  final String leadName;
  final List<TeamFile> files;
}

/// A model in the organisation's catalog, as an admin added it.
class AiModel {
  AiModel({
    required this.id,
    required this.name,
    required this.description,
    required this.provider,
    required this.model,
    required this.efforts,
    required this.defaultEffort,
    required this.isDefault,
    this.enabled = true,
  });

  factory AiModel.fromJson(Json j) => AiModel(
    id: _s(j['id']),
    name: _s(j['name']),
    description: _s(j['description']),
    provider: _s(j['provider']),
    model: _s(j['model']),
    efforts: (j['efforts'] as List? ?? const []).map((e) => '$e').toList(),
    defaultEffort: _s(j['default_effort']),
    isDefault: _b(j['is_default']),
    enabled: j['enabled'] != false,
  );

  final String id;
  final String name;
  final String description;
  final String provider;

  /// The provider's own name for it: its version.
  final String model;
  final List<String> efforts;
  final String defaultEffort;
  final bool isDefault;

  /// Offered to people; an admin can keep one in the catalog but out of the picker.
  final bool enabled;
}

/// A task on a project's board (`domain.roles`).
/// One thing a project's agents know together: about something, by whom, and when.
class TeamFact {
  TeamFact({
    required this.about,
    required this.aspect,
    required this.content,
    required this.author,
    required this.createdAt,
  });

  factory TeamFact.fromJson(Json j) => TeamFact(
    about: _s(j['about']),
    aspect: _s(j['aspect']),
    content: _s(j['content']),
    author: _s(j['author']),
    createdAt: _t(j['created_at']) ?? DateTime.now(),
  );

  final String about;
  final String aspect;
  final String content;
  final String author;
  final DateTime createdAt;
}

class ProjectTask {
  ProjectTask({
    required this.id,
    required this.number,
    required this.title,
    required this.detail,
    required this.status,
    required this.ownerId,
    required this.ownerName,
    required this.createdBy,
    required this.notes,
    required this.due,
    required this.updatedAt,
  });

  factory ProjectTask.fromJson(Json j) => ProjectTask(
    id: _s(j['id']),
    number: (j['number'] as num?)?.toInt() ?? 0,
    title: _s(j['title']),
    detail: _s(j['detail']),
    status: _s(j['status']).isEmpty ? 'todo' : _s(j['status']),
    ownerId: j['owner_bot_id'] as String?,
    ownerName: j['owner_name'] as String?,
    createdBy: _s(j['created_by']),
    notes: _s(j['notes']),
    due: _t(j['due_at']),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
  );

  final String id;
  final int number;
  final String title;
  final String detail;

  /// todo, doing, review, done or blocked.
  final String status;
  final String? ownerId;
  final String? ownerName;
  final String createdBy;

  /// Its log: one "who: what" line per note, oldest first.
  final String notes;
  final DateTime? due;
  final DateTime updatedAt;
}

/// Where a sheet lives: a project, or (no [projectId]) the person's main space.
class SheetSpace {
  SheetSpace({required this.projectId, required this.label});
  factory SheetSpace.fromJson(Json j) =>
      SheetSpace(projectId: j['project_id'] as String?, label: _s(j['label']));
  final String? projectId;

  /// "main", or the project's name.
  final String label;
}

/// A sheet in a listing: its name, its tabs' names, and who changed it last.
class SheetBrief {
  SheetBrief({
    required this.id,
    required this.name,
    required this.projectId,
    required this.tabs,
    required this.version,
    required this.createdBy,
    required this.updatedBy,
    required this.createdAt,
    required this.updatedAt,
  });
  factory SheetBrief.fromJson(Json j) => SheetBrief(
    id: _s(j['id']),
    name: _s(j['name']),
    projectId: j['project_id'] as String?,
    // A whole sheet's tabs are objects; a listing's are their names.
    tabs: [
      for (final t in (j['tabs'] as List? ?? const []))
        if (t is String) t else if (t is Json) _s(t['name']),
    ],
    version: _i(j['version']),
    createdBy: _s(j['created_by']),
    updatedBy: _s(j['updated_by']),
    createdAt: _t(j['created_at']) ?? DateTime.now(),
    updatedAt: _t(j['updated_at']) ?? DateTime.now(),
  );
  final String id;
  final String name;
  final String? projectId;
  final List<String> tabs;

  /// Goes up with every change; an open sheet refetches when it has moved on.
  final int version;
  final String createdBy;
  final String updatedBy;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// A whole sheet: its listing, and each tab's cells as the grid shows them.
class SheetFull {
  SheetFull(this.brief, this.tabs);
  factory SheetFull.fromJson(Json j) => SheetFull(SheetBrief.fromJson(j), [
    for (final t in (j['tabs'] as List? ?? const []))
      if (t is Json) SheetTab.fromJson(t),
  ]);
  final SheetBrief brief;
  final List<SheetTab> tabs;

  String get id => brief.id;
  String get name => brief.name;
  int get version => brief.version;
}

/// One cell: what it works out to ([value]), how it shows ([text]), and for a formula
/// or forced text, what was typed ([raw]).
class SheetCell {
  SheetCell({required this.value, required this.text, this.raw});
  factory SheetCell.fromJson(Json j) =>
      SheetCell(value: j['v'], text: _s(j['t']), raw: j['r'] as String?);

  /// A number, text, true/false, null, or `{error: "#REF!"}`.
  final Object? value;
  final String text;
  final String? raw;

  bool get isNumber => value is num;
  bool get isError => value is Map;

  /// What to edit: the formula, or the number unformatted, or the text.
  String get input {
    if (raw != null) return raw!;
    final v = value;
    if (v is num) {
      return v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();
    }
    if (v is bool) return v ? 'TRUE' : 'FALSE';
    return text;
  }
}

/// How a cell is drawn: a number format, and bold, italic, alignment and colours.
class CellFormat {
  const CellFormat(this.json);
  final Json json;

  /// general | number | percent | currency | date | datetime | time | text
  String get numFormat => _s(json['num']);
  bool get bold => _b(json['b']);
  bool get italic => _b(json['i']);
  bool get underline => _b(json['u']);

  /// left | center | right, or empty: numbers right, everything else left.
  String get align => _s(json['align']);
  String get color => _s(json['color']);
  String get fill => _s(json['fill']);
}

/// One tab of a sheet.
class SheetTab {
  SheetTab({
    required this.name,
    required this.cells,
    required this.formats,
    required this.widths,
    required this.freezeRows,
    required this.freezeCols,
    required this.rows,
    required this.cols,
  });
  factory SheetTab.fromJson(Json j) {
    final freeze = j['freeze'] is List ? j['freeze'] as List : const [];
    return SheetTab(
      name: _s(j['name']),
      cells: {
        for (final MapEntry(:key, :value) in _m(j['cells']).entries)
          if (value is Json) key: SheetCell.fromJson(value),
      },
      formats: {
        for (final MapEntry(:key, :value) in _m(j['formats']).entries)
          if (value is Json) key: CellFormat(value),
      },
      widths: {
        for (final MapEntry(:key, :value) in _m(j['widths']).entries)
          if (value is num) key: value.toDouble(),
      },
      freezeRows: freeze.isNotEmpty ? _i(freeze[0]) : 0,
      freezeCols: freeze.length > 1 ? _i(freeze[1]) : 0,
      rows: _i(j['rows']),
      cols: _i(j['cols']),
    );
  }
  final String name;

  /// By address: `B5`.
  final Map<String, SheetCell> cells;
  final Map<String, CellFormat> formats;

  /// Pixels, by column letter: only the columns someone resized.
  final Map<String, double> widths;
  final int freezeRows;
  final int freezeCols;

  /// How far the filled cells reach (1-based counts).
  final int rows;
  final int cols;
}

/// What the calculator worked out: [text] is what to show.
class CalcResult {
  CalcResult({required this.expression, required this.value, required this.text});
  factory CalcResult.fromJson(Json j) =>
      CalcResult(expression: _s(j['expression']), value: j['value'], text: _s(j['text']));
  final String expression;
  final Object? value;
  final String text;

  /// `#DIV/0!` and the like: a result, but not a number to go on with.
  bool get isError => value is Map;
}

// --- billing ---------------------------------------------------------------------------
// `ui/lib/api/platform.ts`, field for field. Money is integer cents in a lowercase
// currency code (`usd`, `inr`); a null limit is unlimited.

int? _iOrNull(Object? v) => (v as num?)?.toInt();

class PlanLimits {
  PlanLimits({this.maxAgents, this.maxMembers, this.monthlyAiCents, this.byok = false});
  factory PlanLimits.fromJson(Json j) => PlanLimits(
    maxAgents: _iOrNull(j['max_agents']),
    maxMembers: _iOrNull(j['max_members']),
    monthlyAiCents: _iOrNull(j['monthly_ai_cents']),
    byok: _b(j['byok']),
  );
  final int? maxAgents;
  final int? maxMembers;

  /// AI spend a month on the platform's keys.
  final int? monthlyAiCents;

  /// Whether the organization may add its own AI keys.
  final bool byok;
}

class Plan {
  Plan({
    required this.id,
    required this.code,
    required this.name,
    required this.description,
    required this.priceCents,
    required this.yearlyPriceCents,
    required this.currency,
    required this.trialDays,
    required this.limits,
    required this.hasLimits,
    required this.features,
    required this.position,
  });
  factory Plan.fromJson(Json j) => Plan(
    id: _s(j['id']),
    code: _s(j['code']),
    name: _s(j['name']),
    description: _s(j['description']),
    priceCents: _i(j['price_cents']),
    yearlyPriceCents: _i(j['yearly_price_cents']),
    currency: _s(j['currency']).isEmpty ? 'usd' : _s(j['currency']),
    trialDays: _i(j['trial_days']),
    limits: PlanLimits.fromJson(_m(j['limits'])),
    hasLimits: _m(j['limits']).isNotEmpty,
    features: _strings(j['features']),
    position: _i(j['position']),
  );
  final String id;
  final String code;
  final String name;
  final String description;
  final int priceCents;

  /// Zero when it isn't sold yearly.
  final int yearlyPriceCents;
  final String currency;
  final int trialDays;
  final PlanLimits limits;

  /// False on a reseller's plan, which gives what its base plan gives.
  final bool hasLimits;
  final List<String> features;
  final int position;

  bool get free => priceCents == 0 && yearlyPriceCents == 0;
}

class Subscription {
  Subscription({
    required this.id,
    required this.planId,
    required this.status,
    required this.interval,
    required this.provider,
    required this.currentPeriodEnd,
    required this.cancelAtPeriodEnd,
  });
  factory Subscription.fromJson(Json j) => Subscription(
    id: _s(j['id']),
    planId: _s(j['plan_id']),
    status: _s(j['status']),
    interval: _s(j['interval']),
    provider: _s(j['provider']),
    currentPeriodEnd: _t(j['current_period_end']),
    cancelAtPeriodEnd: _b(j['cancel_at_period_end']),
  );
  final String id;
  final String planId;

  /// `pending`, `trialing`, `active`, `past_due`, `canceled` or `expired`.
  final String status;

  /// `month` or `year`.
  final String interval;

  /// `stripe`, `razorpay`, `revenuecat` or `manual`.
  final String provider;
  final DateTime? currentPeriodEnd;
  final bool cancelAtPeriodEnd;
}

class Usage {
  Usage({
    required this.agents,
    required this.members,
    required this.aiCents,
    required this.ownKeys,
    required this.limits,
  });
  factory Usage.fromJson(Json j) => Usage(
    agents: _i(j['agents']),
    members: _i(j['members']),
    aiCents: _i(j['ai_cents']),
    ownKeys: _strings(j['own_keys']),
    limits: PlanLimits.fromJson(_m(j['limits'])),
  );
  final int agents;
  final int members;

  /// This month's AI spend on the platform's keys.
  final int aiCents;

  /// Providers the organization has its own key for.
  final List<String> ownKeys;
  final PlanLimits limits;
}

class Payment {
  Payment({
    required this.id,
    required this.provider,
    required this.amountCents,
    required this.currency,
    required this.status,
    required this.description,
    required this.occurredAt,
  });
  factory Payment.fromJson(Json j) => Payment(
    id: _s(j['id']),
    provider: _s(j['provider']),
    amountCents: _i(j['amount_cents']),
    currency: _s(j['currency']),
    status: _s(j['status']),
    description: _s(j['description']),
    occurredAt: _t(j['occurred_at']),
  );
  final String id;
  final String provider;
  final int amountCents;
  final String currency;
  final String status;
  final String description;
  final DateTime? occurredAt;
}

/// The App Store / Play product ids for in-app purchase through RevenueCat.
class AppStoreBilling {
  AppStoreBilling({required this.iosKey, required this.androidKey, required this.products});
  factory AppStoreBilling.fromJson(Json j) => AppStoreBilling(
    iosKey: _s(j['ios_key']),
    androidKey: _s(j['android_key']),
    products: {
      for (final MapEntry(:key, :value) in _m(j['products']).entries)
        key: {
          for (final MapEntry(:key, :value) in _m(value).entries)
            if (value is String) key: value,
        },
    },
  );
  final String iosKey;
  final String androidKey;

  /// By plan code: `{apple: ..., google: ...}`.
  final Map<String, Map<String, String>> products;
}

/// The organization's Billing page (`GET /billing`).
class BillingView {
  BillingView({
    required this.edition,
    required this.plan,
    required this.subscription,
    required this.plans,
    required this.providers,
    required this.usage,
    required this.payments,
    required this.canManage,
    required this.canChange,
    required this.status,
    required this.suspendedReason,
    required this.soldBy,
    required this.appStore,
  });
  factory BillingView.fromJson(Json j) => BillingView(
    edition: _s(j['edition']),
    plan: j['plan'] is Json ? Plan.fromJson(j['plan'] as Json) : null,
    subscription: j['subscription'] is Json
        ? Subscription.fromJson(j['subscription'] as Json)
        : null,
    plans: (j['plans'] as List? ?? const []).whereType<Json>().map(Plan.fromJson).toList()
      ..sort((a, b) => a.position.compareTo(b.position)),
    providers: _strings(j['providers']),
    usage: Usage.fromJson(_m(j['usage'])),
    payments: (j['payments'] as List? ?? const []).whereType<Json>().map(Payment.fromJson).toList(),
    canManage: _b(j['can_manage']),
    canChange: _b(j['can_change']),
    status: _s(j['status']).isEmpty ? 'active' : _s(j['status']),
    suspendedReason: _s(j['suspended_reason']),
    soldBy: j['sold_by'] is String && (j['sold_by'] as String).isNotEmpty
        ? j['sold_by'] as String
        : null,
    appStore: AppStoreBilling.fromJson(_m(j['app_store'])),
  );

  /// `self_hosted` or `saas`.
  final String edition;
  final Plan? plan;
  final Subscription? subscription;
  final List<Plan> plans;

  /// The card processors set up on the server: `stripe`, `razorpay`.
  final List<String> providers;
  final Usage usage;
  final List<Payment> payments;

  /// A card is on file with Stripe, so its portal can be opened.
  final bool canManage;

  /// Owners and admins.
  final bool canChange;

  /// `active` or `suspended`.
  final String status;
  final String suspendedReason;

  /// The reseller's brand name, for a reseller's customer.
  final String? soldBy;
  final AppStoreBilling appStore;
}

class CheckoutResult {
  CheckoutResult({required this.done, required this.url, required this.atPeriodEnd});
  factory CheckoutResult.fromJson(Json j) => CheckoutResult(
    done: _b(j['done']),
    url: j['url'] is String && (j['url'] as String).isNotEmpty ? j['url'] as String : null,
    atPeriodEnd: _b(j['at_period_end']),
  );
  final bool done;
  final String? url;

  /// Down to a free plan: it starts when what was paid for runs out.
  final bool atPeriodEnd;
}

/// One AI provider and whether the organization, or its plan, has a key for it.
class AIProvider {
  AIProvider({
    required this.name,
    required this.label,
    required this.signupUrl,
    required this.keyHint,
    required this.needsKey,
    required this.customUrl,
    required this.defaultUrl,
    required this.set,
    required this.hint,
    required this.baseUrl,
    required this.included,
  });
  factory AIProvider.fromJson(Json j) => AIProvider(
    name: _s(j['name']),
    label: _s(j['label']).isEmpty ? _s(j['name']) : _s(j['label']),
    signupUrl: _s(j['signup_url']),
    keyHint: _s(j['key_hint']),
    needsKey: j['needs_key'] != false,
    customUrl: _b(j['custom_url']),
    defaultUrl: _s(j['default_url']),
    set: _b(j['set']),
    hint: _s(j['hint']),
    baseUrl: _s(j['base_url']),
    included: _b(j['included']),
  );
  final String name;
  final String label;
  final String signupUrl;

  /// What a key looks like: `sk-ant-…`.
  final String keyHint;
  final bool needsKey;

  /// The provider takes an address of its own (a self-hosted or compatible server).
  final bool customUrl;
  final String defaultUrl;

  /// The organization saved its own key; [hint] is its last four characters.
  final bool set;
  final String hint;
  final String baseUrl;

  /// The platform has a key for it, so the plan covers it.
  final bool included;
}

class AIKeys {
  AIKeys({required this.providers, required this.byok});
  factory AIKeys.fromJson(Json j) => AIKeys(
    providers: (j['providers'] as List? ?? const [])
        .whereType<Json>()
        .map(AIProvider.fromJson)
        .toList(),
    // Only a hosted server's plans say no; a self-hosted one always may.
    byok: j['byok'] != false,
  );
  final List<AIProvider> providers;

  /// Whether the plan lets the organization add its own keys.
  final bool byok;
}

class KeyTest {
  KeyTest({required this.ok, required this.error, required this.models});
  factory KeyTest.fromJson(Json j) =>
      KeyTest(ok: _b(j['ok']), error: _s(j['error']), models: _strings(j['models']));
  final bool ok;
  final String error;
  final List<String> models;
}

class ResellerAccess {
  ResellerAccess({required this.id, required this.name, required this.code, required this.role});
  factory ResellerAccess.fromJson(Json j) => ResellerAccess(
    id: _s(j['id']),
    name: _s(j['name']),
    code: _s(j['code']),
    role: _s(j['role']),
  );
  final String id;
  final String name;
  final String code;

  /// `owner` or `staff`.
  final String role;
}

class PlatformAccess {
  PlatformAccess({required this.edition, required this.platformAdmin, required this.resellers});
  factory PlatformAccess.fromJson(Json j) => PlatformAccess(
    edition: _s(j['edition']),
    platformAdmin: _b(j['platform_admin']),
    resellers: (j['resellers'] as List? ?? const [])
        .whereType<Json>()
        .map(ResellerAccess.fromJson)
        .toList(),
  );

  /// `self_hosted` or `saas`; empty from a server from before plans.
  final String edition;
  final bool platformAdmin;
  final List<ResellerAccess> resellers;

  bool get saas => edition == 'saas';
}
