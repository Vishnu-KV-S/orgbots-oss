import Foundation

/// The Orgbots API, as the phone reaches it.
///
/// The app talks to the same web server people open in a browser, through its
/// same-origin proxy: `https://server/rt/v1/...`. With members, the session is the web
/// app's own `aor_session` cookie, kept in the keychain and sent as a header here.
let sessionCookie = "aor_session"

/// The bot's screen is a 1280×800 browser viewport; input is in its pixels.
let viewportWidth = 1280.0
let viewportHeight = 800.0

struct APIError: LocalizedError, Equatable {
    var message: String
    var status: Int
    var errorDescription: String? { message }
}

/// A file going up: its name, type and bytes.
struct Upload {
    var name: String
    var mediaType: String
    var data: Data
}

final class API {
    var server = ""
    var session: String?

    /// Called on a 401 outside `/auth/`: the session ended.
    var onUnauthorized: (() -> Void)?

    /// The phone's time zone (`Asia/Colombo`), sent with every request so the server and
    /// the agents know whose "10 tomorrow" it is.
    var timezone: String? = TimeZone.current.identifier

    private let http: URLSession = {
        let c = URLSessionConfiguration.default
        // The session cookie goes in a header of our own; the shared jar stays out of it.
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    func url(_ path: String) -> URL { URL(string: "\(server)/rt/v1\(path)")! }

    /// Headers that carry the session: for the API, and for images and streams the app
    /// loads from the server.
    var authHeaders: [String: String] {
        var h: [String: String] = [:]
        if let session { h["Cookie"] = "\(sessionCookie)=\(session)" }
        return h
    }

    /// A request for something the app loads itself (an image, a file, a stream).
    func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        for (k, v) in authHeaders { r.setValue(v, forHTTPHeaderField: k) }
        if let timezone { r.setValue(timezone, forHTTPHeaderField: "x-timezone") }
        return r
    }

    @discardableResult
    func send(_ method: String, _ path: String, body: JSON? = nil, raw: (mediaType: String, data: Data)? = nil,
              timeout: TimeInterval = 30) async throws -> JSON
    {
        if server.isEmpty { throw APIError(message: "No server is set", status: 0) }
        var r = request(url(path))
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let raw {
            r.setValue(raw.mediaType.isEmpty ? "application/octet-stream" : raw.mediaType, forHTTPHeaderField: "Content-Type")
            r.httpBody = raw.data
        } else if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body.encoded()
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: r)
        } catch let e as URLError where e.code == .timedOut {
            throw APIError(message: "\(server) took too long to answer", status: 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError(message: "Can’t reach \(server)", status: 0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && !path.hasPrefix("/auth/") { onUnauthorized?() }
        if status >= 400 {
            var detail = String(data: data, encoding: .utf8) ?? ""
            // Another site's error page (a wrong address) says nothing useful in a notice.
            if detail.trimmingCharacters(in: .whitespaces).hasPrefix("<") { detail = "" }
            if let j = try? JSON.parse(data), let d = j["detail"].stringOrNil { detail = d }
            throw APIError(message: detail.isEmpty ? "HTTP \(status)" : detail, status: status)
        }
        if status == 204 || data.isEmpty { return .null }
        return (try? JSON.parse(data)) ?? .null
    }

    func get(_ path: String, timeout: TimeInterval = 30) async throws -> JSON { try await send("GET", path, timeout: timeout) }
    @discardableResult func post(_ path: String, _ body: JSON = [:]) async throws -> JSON { try await send("POST", path, body: body) }
    @discardableResult func patch(_ path: String, _ body: JSON) async throws -> JSON { try await send("PATCH", path, body: body) }
    @discardableResult func delete(_ path: String) async throws -> JSON { try await send("DELETE", path) }

    static func q(_ items: [String: String?]) -> String {
        var c = URLComponents()
        c.queryItems = items.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
        // `+` is a space to most servers: encode it.
        return c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
    }

    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(.init(charactersIn: "/"))) ?? s }

    // MARK: auth

    /// Is this an Orgbots server, and who am I on it.
    func authMe() async throws -> (mode: String, member: Me?, providers: [String]) {
        let j = try await get("/auth/me", timeout: 10)
        let mode = j["mode"].string
        guard mode == "none" || mode == "members" else { throw APIError(message: "Not an Orgbots server", status: 0) }
        return (mode, j["member"].isObject ? Me(j["member"]) : nil, j["providers"].strings)
    }

    /// A call whose answer sets cookies (the auth endpoints a browser uses): the JSON and
    /// the cookies, read off the response, since this client keeps no cookie jar.
    func sendForCookies(_ method: String, _ path: String, body: JSON? = nil, cookies: [String: String] = [:]) async throws -> (JSON, [String: String]) {
        var r = request(url(path))
        r.httpMethod = method
        r.timeoutInterval = 30
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if !cookies.isEmpty {
            r.setValue(cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body.encoded()
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await http.data(for: r) } catch { throw APIError(message: "Can’t reach \(server)", status: 0) }
        let http = response as! HTTPURLResponse
        if http.statusCode >= 400 {
            let detail = (try? JSON.parse(data))?["detail"].stringOrNil ?? "HTTP \(http.statusCode)"
            throw APIError(message: detail, status: http.statusCode)
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
        let jar = HTTPCookie.cookies(withResponseHeaderFields: headers, for: r.url!)
        return ((try? JSON.parse(data)) ?? .null, Dictionary(jar.map { ($0.name, $0.value) }, uniquingKeysWith: { _, b in b }))
    }

    func signOut() async throws { try await post("/auth/sign-out") }

    /// Trade the code a Google or GitHub sign-in sent back, and the secret the app kept
    /// when it started that sign-in, for a session — or a second-step challenge.
    func redeemHandoff(code: String, verifier: String) async throws -> (session: String?, challenge: String?) {
        let j = try await post("/auth/handoff", ["code": .string(code), "verifier": .string(verifier)])
        return (j["session"].stringOrNil, j["second_step"].stringOrNil)
    }

    /// The authenticator app's code (or a recovery code) for a sign-in waiting on it.
    func finishSecondStep(challenge: String, code: String) async throws -> String {
        try await post("/auth/second-step", ["challenge": .string(challenge), "code": .string(code)])["session"].string
    }

    // MARK: bots

    /// The person's agents. Without `level`, every agent below the main level; `main`,
    /// `project` or `personal` keeps one level, `all` all of them.
    func listBots(level: String? = nil) async throws -> [Bot] {
        try await get(level == nil ? "/bots" : "/bots?level=\(level!)")["bots"].array.map(Bot.init)
    }

    /// The main agents above every project — the first made, if there are none yet.
    func mainBots() async throws -> [Bot] { _ = try await mainBot(); return try await listBots(level: "main") }
    func getBot(_ id: String) async throws -> Bot { Bot(try await get("/bots/\(id)")) }
    func createBot(_ draft: JSON) async throws -> Bot { Bot(try await post("/bots", draft)) }

    /// The template gallery — the same list the web app shows.
    func catalogue(level: String? = nil) async throws -> (templates: [JSON], categories: [JSON], canReview: Bool) {
        let j = try await get(level == nil ? "/templates/catalogue" : "/templates/catalogue?level=\(level!)")
        return (j["templates"].array, j["categories"].array, j["can_review"].bool)
    }

    /// One gallery template as importing it will make it: its brief and its kit.
    func catalogueTemplate(_ key: String) async throws -> JSON { try await get("/templates/catalogue/\(API.enc(key))") }
    /// Make an agent from a template — `{"catalog": key}` for the gallery.
    func importTemplate(_ body: JSON) async throws -> Bot { Bot(try await post("/templates/import", body)) }
    func publishTemplate(botId: String, category: String, blurb: String = "") async throws -> JSON {
        try await post("/bots/\(botId)/publish", ["category": .string(category), "blurb": .string(blurb)])
    }
    func reviewTemplate(_ key: String, status: String) async throws -> JSON { try await post("/templates/catalogue/\(API.enc(key))/review", ["status": .string(status)]) }
    func removeTemplate(_ key: String) async throws { try await delete("/templates/catalogue/\(API.enc(key))") }

    func updateBot(_ id: String, _ fields: JSON) async throws { try await patch("/bots/\(id)", fields) }
    func deleteBot(_ id: String) async throws { try await delete("/bots/\(id)?with_helpers=false") }
    func markRead(_ id: String) async throws { try await post("/bots/\(id)/read", ["unread": false]) }
    /// Read or unread, by hand: a chat marked unread keeps its dot until it is opened.
    func setUnread(_ id: String, _ unread: Bool) async throws { try await post("/bots/\(id)/read", ["unread": .bool(unread)]) }
    func stopBot(_ id: String) async throws { try await post("/bots/\(id)/stop") }
    func duplicateBot(_ id: String) async throws -> Bot { Bot(try await post("/bots/\(id)/duplicate")) }

    /// One conversation's messages after `after`: the person's current chat with the
    /// bot, or the one `conversation` names.
    func fetchMessages(_ id: String, after: Int, conversation: String? = nil) async throws -> MessagePage {
        MessagePage(try await get("/bots/\(id)/messages?after=\(after)\(conversation.map { "&conversation=\($0)" } ?? "")"))
    }

    /// The bot's history: its chats with the person, latest first, and its inner one.
    func conversations(_ id: String) async throws -> ChatHistory { ChatHistory(try await get("/bots/\(id)/conversations")) }
    func newConversation(_ id: String) async throws { try await post("/bots/\(id)/conversations") }
    func openConversation(_ id: String, _ conversation: String) async throws { try await post("/bots/\(id)/conversations/\(conversation)/open") }
    /// Delete one chat and everything said in it (refused while the bot works in it).
    func deleteConversation(_ id: String, _ conversation: String) async throws { try await delete("/bots/\(id)/conversations/\(conversation)") }
    /// Delete every chat; one the bot is still working in is kept, and returned.
    func deleteConversations(_ id: String) async throws -> (deleted: Int, kept: String?) {
        let j = try await delete("/bots/\(id)/conversations")
        return (j["deleted"].int, j["kept"].stringOrNil)
    }

    /// `voice`: said in a voice chat, so the bot answers in a few spoken sentences.
    func sendMessage(_ id: String, text: String, attachments: [String], voice: Bool = false) async throws -> Sent {
        Sent(try await post("/bots/\(id)/messages", ["text": .string(text), "reply_to": nil, "attachments": JSON(attachments), "voice": .bool(voice)]))
    }

    /// Whether calls with the bot go through the server's voice service, and its voices.
    func serverVoice(_ id: String) async throws -> ServerVoice {
        ServerVoice(try await get("/bots/\(id)/voice"))
    }

    /// Where a call's WebRTC offer (and its ICE candidates) go, with the call's choices.
    func voiceOfferURL(_ id: String, voice: String?, style: String) -> URL {
        var c = URLComponents(url: url("/bots/\(id)/voice/offer"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "style", value: style)]
        if let voice { items.append(URLQueryItem(name: "voice", value: voice)) }
        c.queryItems = items
        return c.url!
    }

    /// A voice chat ended: a card in the conversation with how long it was.
    func recordVoiceCall(_ id: String, seconds: Int, turns: Int) async throws {
        try await post("/bots/\(id)/voice-calls", ["seconds": JSON(seconds), "turns": JSON(turns)])
    }

    func decide(_ id: String, pendingId: String, decision: String) async throws -> Sent {
        Sent(try await post("/bots/\(id)/pending/\(pendingId)", ["decision": .string(decision)]))
    }

    /// The values go in this one request body and nowhere else.
    func submitCredentials(_ id: String, requestId: String, values: [String: String], save: Bool) async throws {
        try await post("/bots/\(id)/credentials/\(requestId)", ["values": .object(values.mapValues { .string($0) }), "save": .bool(save)])
    }

    func chooseSavedLogin(_ id: String, requestId: String, entryId: String) async throws {
        try await post("/bots/\(id)/credentials/\(requestId)", ["use_entry_id": .string(entryId)])
    }

    func cancelCredentials(_ id: String, requestId: String) async throws { try await post("/bots/\(id)/credentials/\(requestId)/cancel") }

    // MARK: agents working together

    /// Everything across the person's agents that needs them; one project's with `projectId`.
    func inbox(projectId: String? = nil) async throws -> [InboxItem] {
        try await get("/inbox\(projectId.map { "?project=\($0)" } ?? "")")["items"].array.map(InboxItem.init)
    }

    func actOnInbox(_ itemId: String, action: String, text: String? = nil, toBotId: String? = nil) async throws {
        try await post("/inbox/\(API.enc(itemId))/act", ["action": .string(action), "text": JSON(text), "to_bot_id": JSON(toBotId)])
    }

    func listRequests(projectId: String? = nil) async throws -> [AgentRequest] {
        try await get("/requests\(projectId.map { "?project=\($0)" } ?? "")")["requests"].array.map(AgentRequest.init)
    }

    func retryRequest(_ id: String) async throws { try await post("/requests/\(id)/retry") }
    func cancelRequest(_ id: String) async throws { try await post("/requests/\(id)/cancel") }
    func reassignRequest(_ id: String, to botId: String) async throws { try await post("/requests/\(id)/reassign", ["to_bot_id": .string(botId)]) }

    /// "Stop it and answer me": the bot's turn for another agent yields to the person's message.
    func interrupt(_ botId: String) async throws { try await post("/bots/\(botId)/interrupt") }

    /// Continue / Retry on a message that ended a turn.
    func resume(_ botId: String, messageId: String) async throws { try await post("/bots/\(botId)/resume", ["message_id": .string(messageId)]) }

    func listChecks(_ botId: String) async throws -> [JSON] { try await get("/bots/\(botId)/checks")["checks"].array }
    func cancelCheck(_ botId: String, checkId: String) async throws { try await delete("/bots/\(botId)/checks/\(checkId)") }

    func collabSettings(projectId: String?) async throws -> CollabSettings {
        CollabSettings(try await get(projectId.map { "/projects/\($0)/settings" } ?? "/main/settings"))
    }

    func saveCollabSettings(projectId: String?, _ settings: JSON, preset: String? = nil) async throws -> CollabSettings {
        CollabSettings(try await patch(projectId.map { "/projects/\($0)/settings" } ?? "/main/settings",
                                       ["settings": settings, "preset": JSON(preset)]))
    }

    func timeline(projectId: String) async throws -> [TimelineEvent] {
        try await get("/projects/\(projectId)/timeline")["events"].array.map(TimelineEvent.init)
    }

    func react(botId: String, messageId: String, emoji: String, on: Bool) async throws -> [String] {
        try await post("/bots/\(botId)/messages/\(messageId)/reactions", ["emoji": .string(emoji), "on": .bool(on)])["reactions"].strings
    }

    /// Upload into the team's drive; a message then carries the returned ids. Each file
    /// goes as its own bytes to `upload-raw`, as the web app sends them.
    func uploadFiles(_ id: String, _ files: [Upload], folder: String? = nil) async throws -> [Attachment] {
        var stored: [Attachment] = []
        for f in files {
            let j = try await send("POST", "/bots/\(id)/files/upload-raw?\(API.q(["name": f.name, "folder": folder]))",
                                   raw: (f.mediaType, f.data), timeout: 300)
            stored += j["files"].array.map(Attachment.init)
        }
        return stored
    }

    func search(_ q: String) async throws -> SearchResult { SearchResult(try await get("/bots/search?\(API.q(["q": q]))")) }

    // MARK: the computer

    func setController(_ id: String, _ controller: String) async throws { try await post("/bots/\(id)/computer/control", ["controller": .string(controller)]) }

    /// Your own computer — or, with `botId`, the one that bot works on.
    func computerStatus(_ botId: String? = nil) async throws -> JSON {
        try await get(botId == nil ? "/computer" : "/computer?\(API.q(["bot_id": botId]))")
    }

    /// Restarts the person's own computer's browsers (or, with `botId`, the computer that
    /// bot works on).
    func resetComputer(_ botId: String? = nil) async throws {
        try await post(botId == nil ? "/computer/reset" : "/computer/reset?\(API.q(["bot_id": botId]))")
    }

    // MARK: the organization

    func members() async throws -> (members: [JSON], me: String) {
        let j = try await get("/members")
        return (j["members"].array, j["me"].string)
    }
    /// An invitation; its link is in the answer, once.
    func invite(email: String, role: String) async throws -> JSON { try await post("/members/invites", ["email": .string(email), "role": .string(role)]) }
    func invites() async throws -> [JSON] { try await get("/members/invites")["invites"].array }
    func revokeInvite(_ id: String) async throws { try await delete("/members/invites/\(id)") }
    func updateMember(_ id: String, _ fields: JSON) async throws { try await patch("/members/\(id)", fields) }
    func signInLink(_ memberId: String) async throws -> String { try await post("/members/\(memberId)/sign-in-link")["link"].string }
    func resetTwoStep(_ memberId: String) async throws { try await post("/members/\(memberId)/two-step/reset") }

    /// The organization's policy (network, review, files), with its `collab` defaults and ceilings.
    func adminPolicy() async throws -> JSON { try await get("/admin/policy") }
    /// Every field of the policy is sent: one left out goes back to its default.
    func saveAdminPolicy(_ policy: JSON) async throws { try await send("PUT", "/admin/policy", body: policy) }
    /// `defaults` and `ceilings` are sent whole: one left out is cleared.
    func saveAdminCollab(_ collab: JSON) async throws { try await send("PUT", "/admin/collab", body: collab) }

    /// Brings this bot's window to the front of the computer's desktop.
    func showScreen(_ id: String) async throws { try await post("/bots/\(id)/computer/front") }

    func sendInputs(_ id: String, _ events: [JSON]) async throws -> String {
        try await post("/bots/\(id)/computer/inputs", ["events": .array(events)])["url"].string
    }

    func screenshotURL(botId: String, screenshotId: String) -> URL { url("/bots/\(botId)/screenshots/\(screenshotId)") }
    /// The bot's screen, live: a multipart stream of JPEG frames.
    func streamURL(botId: String) -> URL { url("/bots/\(botId)/computer/stream") }

    // MARK: brief, memory, rules

    func listRevisions(_ id: String) async throws -> [BriefRevision] { try await get("/bots/\(id)/brief/revisions")["revisions"].array.map(BriefRevision.init) }
    func restoreRevision(_ id: String, rev: Int) async throws -> Bot { Bot(try await post("/bots/\(id)/brief/revisions/\(rev)/restore")) }

    func listMemories(_ id: String) async throws -> [Memory] { try await get("/bots/\(id)/memories")["memories"].array.map(Memory.init) }
    func addMemory(_ id: String, _ memory: JSON) async throws { try await post("/bots/\(id)/memories", memory) }
    func editMemory(_ id: String, memoryId: String, _ fields: JSON) async throws { try await patch("/bots/\(id)/memories/\(memoryId)", fields) }
    func deleteMemory(_ id: String, memoryId: String) async throws { try await delete("/bots/\(id)/memories/\(memoryId)") }
    func clearMemories(_ id: String) async throws { try await delete("/bots/\(id)/memories") }

    func listRules(_ id: String) async throws -> [Rule] { try await get("/bots/\(id)/rules")["rules"].array.map(Rule.init) }
    func putRule(_ id: String, actionType: String, host: String, decision: String) async throws {
        try await post("/bots/\(id)/rules", ["action_type": .string(actionType), "host": .string(host), "decision": .string(decision)])
    }
    func deleteRule(_ id: String, ruleId: String) async throws { try await delete("/bots/\(id)/rules/\(ruleId)") }

    // MARK: the team's files — any bot on the team gives the same drive

    func listFiles(_ id: String, q: String = "") async throws -> TeamFiles {
        let t = q.trimmingCharacters(in: .whitespaces)
        return TeamFiles(try await get("/bots/\(id)/files\(t.isEmpty ? "" : "?\(API.q(["q": t]))")"))
    }
    func getFile(_ id: String, fileId: String) async throws -> TeamFile { TeamFile(try await get("/bots/\(id)/files/\(fileId)")) }
    func createFile(_ id: String, path: String, content: String) async throws -> TeamFile {
        TeamFile(try await post("/bots/\(id)/files", ["path": .string(path), "content": .string(content)])["file"])
    }
    /// Refused with a 409 when someone (a bot, say) saved over `baseVersion` meanwhile.
    func saveFile(_ id: String, fileId: String, content: String, baseVersion: Int) async throws -> TeamFile {
        TeamFile(try await patch("/bots/\(id)/files/\(fileId)", ["content": .string(content), "base_version": JSON(baseVersion)])["file"])
    }
    func moveFile(_ id: String, fileId: String, path: String) async throws { try await patch("/bots/\(id)/files/\(fileId)", ["path": .string(path)]) }
    func lockFile(_ id: String, fileId: String, locked: Bool) async throws { try await patch("/bots/\(id)/files/\(fileId)", ["locked": .bool(locked)]) }
    func deleteFile(_ id: String, fileId: String) async throws { try await delete("/bots/\(id)/files/\(fileId)") }
    func restoreFile(_ id: String, fileId: String) async throws { try await post("/bots/\(id)/files/\(fileId)/restore", ["version": nil]) }
    func rawFileURL(_ id: String, fileId: String) -> URL { url("/bots/\(id)/files/\(fileId)/raw") }

    // MARK: routines

    func listRoutines(_ id: String) async throws -> [Routine] { try await get("/bots/\(id)/routines")["routines"].array.map(Routine.init) }
    func createRoutine(_ id: String, _ draft: JSON) async throws -> Routine { Routine(try await post("/bots/\(id)/routines", draft)) }
    func updateRoutine(_ id: String, routineId: String, _ fields: JSON) async throws -> Routine { Routine(try await patch("/bots/\(id)/routines/\(routineId)", fields)) }
    func deleteRoutine(_ id: String, routineId: String) async throws { try await delete("/bots/\(id)/routines/\(routineId)") }
    /// Run it now, drafts only: like a message, it interrupts whatever the bot is doing.
    func testRoutine(_ id: String, routineId: String) async throws -> Sent { Sent(try await post("/bots/\(id)/routines/\(routineId)/test")) }
    func listRoutineRuns(_ id: String, routineId: String) async throws -> [RoutineRun] {
        try await get("/bots/\(id)/routines/\(routineId)/runs")["runs"].array.map(RoutineRun.init)
    }

    // MARK: skills, shared by every bot

    func listSkills() async throws -> [Skill] { try await get("/skills")["skills"].array.map(Skill.init) }
    func createSkill(_ fields: JSON) async throws -> Skill { Skill(try await post("/skills", fields)) }
    func updateSkill(_ id: String, _ fields: JSON) async throws -> Skill { Skill(try await patch("/skills/\(id)", fields)) }
    func deleteSkill(_ id: String) async throws { try await delete("/skills/\(id)") }
    func listMarketplace() async throws -> [MarketSkill] { try await get("/marketplace")["skills"].array.map(MarketSkill.init) }
    func installSkill(_ key: String) async throws -> Skill { Skill(try await post("/marketplace/skills/\(key)")) }

    // MARK: the draft a bot is writing (server-sent events)

    /// The reply a bot is writing, as it grows: each event is `{run_id, step, kind, text}`,
    /// or `{text: ""}` once the message has landed or the bot moved on.
    func draftStream(_ botId: String) -> AsyncStream<JSON> {
        var r = request(url("/bots/\(botId)/draft"))
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.timeoutInterval = 60 * 16
        let req = r
        let http = self.http
        return AsyncStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await http.bytes(for: req)
                    guard ((response as? HTTPURLResponse)?.statusCode ?? 500) < 400 else { continuation.finish(); return }
                    var data: [String] = []
                    for try await line in bytes.lines {
                        // `lines` drops blank lines, so each `data:` line is one event here:
                        // the server sends one-line JSON per event.
                        if line.hasPrefix("data:") {
                            data.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                            if let parsed = try? JSON.parse(Data(data.joined(separator: "\n").utf8)), parsed.isObject {
                                continuation.yield(parsed)
                                data = []
                            }
                        }
                    }
                } catch {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: calendar

    /// Occurrences in [start, end) — repeats expanded — and the events they are of.
    func listEvents(start: Date, end: Date, projectId: String? = nil) async throws -> CalendarPage {
        let f = ISO8601DateFormatter.plain
        return CalendarPage(try await get("/calendar/events?\(API.q(["start": f.string(from: start), "end": f.string(from: end), "project_id": projectId]))"))
    }
    func createEvent(_ fields: Json, projectId: String? = nil) async throws -> CalEvent {
        var f = fields
        if let projectId { f["project_id"] = .string(projectId) }
        return CalEvent(try await post("/calendar/events", .object(f)))
    }
    func updateEvent(_ id: String, _ fields: JSON) async throws -> CalEvent { CalEvent(try await patch("/calendar/events/\(id)", fields)) }
    /// Cancel one occurrence of a repeating event.
    func skipOccurrence(_ id: String, start: Date) async throws -> CalEvent {
        CalEvent(try await post("/calendar/events/\(id)/skip", ["occurrence": JSON(start)]))
    }
    func deleteEvent(_ id: String) async throws { try await delete("/calendar/events/\(id)") }

    // MARK: apps (connectors)

    func listConnectors() async throws -> [Connector] { try await get("/connectors")["connectors"].array.map(Connector.init) }
    func listMarketConnectors() async throws -> [MarketConnector] { try await get("/marketplace/connectors")["connectors"].array.map(MarketConnector.init) }
    /// A marketplace app with a token or a login form, or neither.
    func installConnector(_ key: String, token: String? = nil, fields: [String: String]? = nil) async throws -> Connector {
        var body: Json = [:]
        if let token, !token.isEmpty { body["token"] = .string(token) }
        if let fields { body["fields"] = .object(fields.mapValues { .string($0) }) }
        return Connector(try await post("/marketplace/connectors/\(key)", .object(body)))
    }
    /// "Connect with …": the provider's sign-in link, to open in the browser.
    func authorizeConnector(_ key: String) async throws -> String {
        try await post("/marketplace/connectors/\(key)/authorize", ["return_to": "/", "app": true])["authorize_url"].string
    }
    /// Any MCP server, by its address: with a token, or none.
    func addConnector(title: String, url: String, authKind: String = "none", headerName: String = "", token: String = "") async throws -> Connector {
        var body: Json = ["title": .string(title), "url": .string(url), "auth_kind": .string(token.isEmpty ? "none" : authKind), "header_name": .string(headerName)]
        if !token.isEmpty { body["token"] = .string(token) }
        return Connector(try await post("/connectors", .object(body)))
    }
    /// An MCP server that signs in by itself, by its address: its sign-in link.
    func authorizeConnectorURL(title: String, url: String) async throws -> String {
        try await post("/connectors/authorize", ["title": .string(title), "url": .string(url), "return_to": "/", "app": true])["authorize_url"].string
    }
    func reconnectConnector(_ id: String) async throws -> String {
        try await post("/connectors/\(id)/reconnect", ["return_to": "/", "app": true])["authorize_url"].string
    }
    /// Finish a "Connect with …" the system browser brought back (`orgbots://connected`).
    func finishConnector(state: String, code: String, error: String = "") async throws -> String {
        var body: Json = ["state": .string(state), "code": .string(code)]
        if !error.isEmpty { body["error"] = .string(error) }
        return try await post("/connectors/oauth/finish", .object(body))["connected"].string
    }
    func refreshConnector(_ id: String) async throws -> Connector { Connector(try await post("/connectors/\(id)/refresh")) }
    func updateConnector(_ id: String, _ fields: JSON) async throws -> Connector { Connector(try await patch("/connectors/\(id)", fields)) }
    func deleteConnector(_ id: String) async throws { try await delete("/connectors/\(id)") }

    // MARK: saved logins

    func listVault() async throws -> [VaultEntry] { try await get("/vault")["entries"].array.map(VaultEntry.init) }
    func setVaultAutoUse(_ entryId: String, _ autoUse: Bool) async throws { try await patch("/vault/\(entryId)", ["auto_use": .bool(autoUse)]) }
    func deleteVaultEntry(_ entryId: String) async throws { try await delete("/vault/\(entryId)") }

    // MARK: group chats

    func listGroups() async throws -> [ChatGroup] { try await get("/groups")["groups"].array.map(ChatGroup.init) }
    func createGroup(name: String, members: [String], lead: String?) async throws -> ChatGroup {
        ChatGroup(try await post("/groups", ["name": .string(name), "members": JSON(members), "lead": JSON(lead)]))
    }
    func updateGroup(_ id: String, _ fields: JSON) async throws -> ChatGroup { ChatGroup(try await patch("/groups/\(id)", fields)) }
    func deleteGroup(_ id: String) async throws { try await delete("/groups/\(id)") }
    func groupMessages(_ id: String, after: Int) async throws -> (messages: [GroupMessage], working: Set<String>) {
        let j = try await get("/groups/\(id)/messages?after=\(after)")
        return (j["messages"].array.map(GroupMessage.init), Set(j["working"].strings))
    }
    /// The bots it @names, or the lead if it names nobody, start on it.
    func postToGroup(_ id: String, text: String, threadRoot: String? = nil) async throws {
        try await post("/groups/\(id)/messages", ["text": .string(text), "thread_root": JSON(threadRoot)])
    }
    func markGroupRead(_ id: String) async throws { try await post("/groups/\(id)/read") }
    func reactInGroup(_ id: String, messageId: String, emoji: String, on: Bool) async throws -> [String] {
        try await post("/groups/\(id)/messages/\(messageId)/reactions", ["emoji": .string(emoji), "on": .bool(on)])["reactions"].strings
    }

    // MARK: AI models

    /// The models an admin has made available, and whether this person may change them.
    func listModels() async throws -> (models: [AiModel], canManage: Bool) {
        let j = try await get("/models")
        return (j["models"].array.map(AiModel.init), j["can_manage"].bool)
    }
    /// Every model in the catalog, turned off ones too: for an admin to manage.
    func manageModels() async throws -> [AiModel] { try await get("/models/manage")["models"].array.map(AiModel.init) }
    func createModel(_ fields: JSON) async throws -> AiModel { AiModel(try await post("/models", fields)) }
    func updateModel(_ id: String, _ fields: JSON) async throws -> AiModel { AiModel(try await patch("/models/\(id)", fields)) }
    func deleteModel(_ id: String) async throws { try await delete("/models/\(id)") }
    /// Runs this bot's chat on `modelId` at `effort`; nils go back to automatic.
    func chooseModel(_ botId: String, modelId: String?, effort: String?) async throws {
        try await updateBot(botId, ["model_id": JSON(modelId), "effort": JSON(effort)])
    }

    // MARK: token usage

    /// Tokens and spend over the last `days` days (0: all time): the totals, per agent,
    /// per day and per model. An admin gets the organization's; anyone else their agents'.
    func usage(days: Int) async throws -> UsageSummary { UsageSummary(try await get("/usage?days=\(days)")) }
    /// One agent's tokens: per day, per model and per activity.
    func botUsage(_ botId: String, days: Int) async throws -> BotUsage {
        BotUsage(try await get("/usage/bots/\(API.enc(botId))?days=\(days)"))
    }

    // MARK: projects and the main bot

    func listProjects() async throws -> [Project] { try await get("/projects")["projects"].array.map(Project.init) }
    func getProject(_ id: String) async throws -> Project { Project(try await get("/projects/\(id)")) }
    func createProject(name: String, description: String = "", instructions: String = "", bots: [String] = []) async throws -> Project {
        Project(try await post("/projects", ["name": .string(name), "description": .string(description), "instructions": .string(instructions), "bots": JSON(bots)]))
    }
    /// Profile fields, `pinned`, and `add_bots` / `remove_bots` / `add_groups` / `remove_groups`.
    func updateProject(_ id: String, _ fields: JSON) async throws -> Project { Project(try await patch("/projects/\(id)", fields)) }
    func deleteProject(_ id: String) async throws { try await delete("/projects/\(id)") }
    /// What a project's agents recorded for each other, newest first.
    func listKnowledge(_ projectId: String) async throws -> [TeamFact] { try await get("/projects/\(projectId)/knowledge")["facts"].array.map(TeamFact.init) }
    /// A project's task board, the open work first.
    func listTasks(_ projectId: String) async throws -> [ProjectTask] { try await get("/projects/\(projectId)/tasks")["tasks"].array.map(ProjectTask.init) }
    func createTask(_ projectId: String, title: String, detail: String = "", ownerId: String? = nil, due: Date? = nil) async throws -> ProjectTask {
        var body: Json = ["title": .string(title), "detail": .string(detail)]
        if let ownerId { body["owner_bot_id"] = .string(ownerId) }
        if let due { body["due_at"] = JSON(due) }
        return ProjectTask(try await post("/projects/\(projectId)/tasks", .object(body)))
    }
    /// Change a task: its status, owner (`unassign` to take it off anyone), or add a note.
    func updateTask(_ projectId: String, number: Int, _ fields: JSON) async throws -> ProjectTask {
        ProjectTask(try await patch("/projects/\(projectId)/tasks/\(number)", fields))
    }
    /// Draft a new project from a short chat: the model's reply and its best draft of the
    /// fields (DeepSeek V4 Pro on the server). Creates nothing.
    func draftProject(messages: [(user: Bool, text: String)], name: String, description: String, instructions: String,
                      modelId: String? = nil, effort: String? = nil) async throws
        -> (reply: String, name: String, description: String, instructions: String, questions: [AskQuestion], ready: Bool)
    {
        let body: JSON = [
            "messages": .array(messages.map { ["role": .string($0.user ? "user" : "assistant"), "text": .string($0.text)] }),
            "name": .string(name), "description": .string(description), "instructions": .string(instructions),
            "model_id": JSON(modelId), "effort": JSON(effort),
        ]
        let j = try await send("POST", "/projects/draft", body: body, timeout: 90)
        return (j["reply"].string, j["name"].string, j["description"].string, j["instructions"].string,
                AskQuestion.list(j["questions"]), j["ready"].bool)
    }

    /// Draft a new agent from a short chat: the model's reply and its best draft of the
    /// agent (DeepSeek V4 Pro on the server). Creates nothing.
    func draftAgent(messages: [(user: Bool, text: String)], name: String, label: String, description: String, mission: String,
                    modelId: String? = nil, effort: String? = nil) async throws -> JSON {
        let body: JSON = [
            "messages": .array(messages.map { ["role": .string($0.user ? "user" : "assistant"), "text": .string($0.text)] }),
            "name": .string(name), "label": .string(label), "description": .string(description), "mission": .string(mission),
            "model_id": JSON(modelId), "effort": JSON(effort),
        ]
        return try await send("POST", "/drafts/agent", body: body, timeout: 90)
    }

    /// Every team's drive in the project, one section per team.
    func projectFiles(_ id: String) async throws -> [ProjectDrive] { try await get("/projects/\(id)/files")["teams"].array.map(ProjectDrive.init) }
    /// The person's main assistant, made the first time it is asked for.
    func mainBot() async throws -> Bot { Bot(try await get("/main")) }

    // MARK: notifications to this phone

    /// Whether the server can send to phones (it has Firebase credentials).
    func nativePushAvailable() async throws -> Bool { try await get("/push")["native"].bool }

    /// The phone's Live Activity tokens: Apple's push-to-start token, or a running
    /// activity's (for its agent), so the server can start, update and end them.
    func liveTokens(device token: String, startToken: String? = nil, botId: String? = nil,
                    purpose: String = "needs_you", activityToken: String? = nil) async throws {
        var body: Json = ["token": .string(token), "purpose": .string(purpose)]
        if let startToken { body["start_token"] = .string(startToken) }
        if let botId { body["bot_id"] = .string(botId) }
        if let activityToken { body["activity_token"] = .string(activityToken) }
        try await post("/push/live", .object(body))
    }

    /// How much this phone hears: all | waiting | needed.
    func setLevel(device token: String, level: String) async throws {
        try await send("PUT", "/push/level", body: ["token": .string(token), "level": .string(level)])
    }

    /// This phone's opt-in to announcements and offers (promotional broadcasts).
    func setPromotions(device token: String, on: Bool) async throws {
        try await send("PUT", "/push/promotions", body: ["token": .string(token), "on": .bool(on)])
    }

    /// The agents whose pushes the person muted.
    func mutedAgents() async throws -> Set<String> { Set(try await get("/push/mutes")["muted"].strings) }
    func setMuted(_ botId: String, _ muted: Bool) async throws {
        try await send("PUT", "/push/mutes/\(botId)", body: ["muted": .bool(muted)])
    }
    func registerDevice(token: String, platform: String, device: String) async throws {
        try await post("/push/native", ["token": .string(token), "platform": .string(platform), "device": .string(device)])
    }
    func unregisterDevice(token: String) async throws { try await post("/push/unsubscribe", ["endpoint": .string("fcm:\(token)")]) }
    func testPush() async throws { try await post("/push/test") }

    // MARK: sheets

    private static func tzQuery(_ tz: String?) -> String { (tz ?? "").isEmpty ? "" : "?\(q(["tz": tz]))" }

    /// The space's sheets, most recently changed first, and what the space is called.
    func listSheets(projectId: String? = nil) async throws -> (space: SheetSpace, sheets: [SheetBrief]) {
        let j = try await get(projectId == nil ? "/sheets" : "/sheets?project_id=\(projectId!)")
        return (SheetSpace(j["space"]), j["sheets"].array.map(SheetBrief.init))
    }
    /// Refused (422) when the space already has a sheet by that name.
    func createSheet(name: String, projectId: String? = nil) async throws -> SheetFull {
        var body: Json = ["name": .string(name)]
        if let projectId { body["project_id"] = .string(projectId) }
        return SheetFull(try await post("/sheets", .object(body)))
    }
    /// One sheet, worked out where the person is (so `TODAY()` is their today).
    func getSheet(_ id: String, tz: String? = TimeZone.current.identifier) async throws -> SheetFull { SheetFull(try await get("/sheets/\(id)\(API.tzQuery(tz))")) }
    /// What an open sheet polls: whether anyone, a person or an agent, changed it.
    func sheetVersion(_ id: String) async throws -> (version: Int, updatedBy: String) {
        let j = try await get("/sheets/\(id)/version", timeout: 10)
        return (j["version"].int, j["updated_by"].string)
    }
    /// Edits in order, all or none; a bad one is refused with a 422 that says why.
    func editSheet(_ id: String, ops: [JSON], tz: String? = TimeZone.current.identifier) async throws -> SheetFull {
        SheetFull(try await post("/sheets/\(id)/edits\(API.tzQuery(tz))", ["ops": .array(ops)]))
    }
    func renameSheet(_ id: String, name: String) async throws -> SheetBrief { SheetBrief(try await patch("/sheets/\(id)", ["name": .string(name)])) }
    func deleteSheet(_ id: String) async throws { try await delete("/sheets/\(id)") }
    /// An `.xlsx` or `.csv` file as a new sheet in the space, or as `sheetId`'s tabs.
    func importSheet(fileName: String, data: Data, projectId: String? = nil, sheetId: String? = nil) async throws -> SheetFull {
        var body: Json = ["name": .string(fileName), "data": .string(data.base64EncodedString())]
        if let projectId { body["project_id"] = .string(projectId) }
        if let sheetId { body["sheet_id"] = .string(sheetId) }
        return SheetFull(try await send("POST", "/sheets/import", body: .object(body), timeout: 120))
    }
    /// The sheet as a file to download: every tab as `.xlsx`, or one tab as `.csv`.
    func sheetExportURL(_ id: String, format: String = "xlsx", tab: String? = nil, tz: String? = TimeZone.current.identifier) -> URL {
        url("/sheets/\(id)/export?\(API.q(["format": format, "tab": tab, "tz": tz]))")
    }
    /// The calculator: an expression in the sheets' formula language. A 422 when it can't be read.
    func calc(_ expression: String, tz: String? = TimeZone.current.identifier) async throws -> CalcResult {
        CalcResult(try await post("/calc", ["expression": .string(expression), "tz": JSON(tz)]))
    }
    /// The units `CONVERT` knows, by kind.
    func calcUnits() async throws -> [String: [String]] { try await get("/calc/units")["units"].object.mapValues(\.strings) }

    // MARK: billing, AI keys, platform access (a 402 from anywhere is a plan's limit)

    func billing() async throws -> Billing { Billing(try await get("/billing")) }
    /// Start a change of plan: a free plan is `done` at once; a paid one returns the
    /// payment provider's page to send the person to.
    func checkout(planId: String, interval: String = "month", provider: String? = nil, returnUrl: String = "/?settings=billing") async throws -> CheckoutResult {
        var body: Json = ["plan_id": .string(planId), "interval": .string(interval), "return_url": .string(returnUrl)]
        if let provider { body["provider"] = .string(provider) }
        return CheckoutResult(try await post("/billing/checkout", .object(body)))
    }
    /// The card provider's own page for the card on file and invoices.
    func billingPortal(returnUrl: String = "/?settings=billing") async throws -> String { try await post("/billing/portal", ["return_url": .string(returnUrl)])["url"].string }
    func cancelPlan() async throws -> Billing { Billing(try await post("/billing/cancel")) }
    func aiKeys() async throws -> AIKeys { AIKeys(try await get("/ai-keys")) }
    func saveAIKey(_ provider: String, apiKey: String? = nil, baseUrl: String? = nil) async throws -> AIKeys {
        var body: Json = [:]
        if let apiKey { body["api_key"] = .string(apiKey) }
        if let baseUrl { body["base_url"] = .string(baseUrl) }
        return AIKeys(try await send("PUT", "/ai-keys/\(API.enc(provider))", body: .object(body)))
    }
    func deleteAIKey(_ provider: String) async throws -> AIKeys { AIKeys(try await delete("/ai-keys/\(API.enc(provider))")) }
    /// Whether a key works — the one given, else the one saved — and its models.
    func testAIKey(_ provider: String, apiKey: String? = nil, baseUrl: String? = nil) async throws -> KeyTest {
        var body: Json = [:]
        if let apiKey { body["api_key"] = .string(apiKey) }
        if let baseUrl { body["base_url"] = .string(baseUrl) }
        return KeyTest(try await send("POST", "/ai-keys/\(API.enc(provider))/test", body: .object(body), timeout: 60))
    }
    /// What the person may open besides their organization, and which edition the server is.
    func platformAccess() async throws -> PlatformAccess { PlatformAccess(try await get("/platform/access", timeout: 10)) }

    /// Bytes from the server (an image, a file), with the session.
    func data(_ url: URL) async throws -> Data {
        let (data, response) = try await http.data(for: request(url))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { throw APIError(message: "HTTP \(status)", status: status) }
        return data
    }
}

/// Turn a server address as typed into one we can call: scheme added, path dropped.
/// Without a scheme, a server on this network (a private IP, localhost or `.local`) gets
/// http and anything else https.
func normalizeServer(_ input: String) -> String? {
    var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { return nil }
    if value.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) == nil {
        let host = URLComponents(string: "http://\(value)")?.host ?? ""
        value = "\(isLocalHost(host) ? "http" : "https")://\(value)"
    }
    guard let c = URLComponents(string: value), let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
    let scheme = (c.scheme ?? "https").lowercased()
    // The session goes with every request, so plain http only on this network.
    if scheme == "http" && !isLocalHost(host) { return nil }
    return "\(scheme)://\(host)\(c.port.map { ":\($0)" } ?? "")"
}

func isLocalHost(_ host: String) -> Bool {
    if host == "localhost" || host.hasSuffix(".local") { return true }
    let ip = host.split(separator: ".").map { Int($0) }
    guard ip.count == 4, !ip.contains(nil) else { return false }
    let a = ip[0]!, b = ip[1]!
    return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31)
}
