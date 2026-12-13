import Foundation

// The Orgbots API's models, field for field as the Flutter app (`lib/src/api.dart`) and
// the web (`ui/lib/api/*.ts`) read them. Each one reads a `JSON` leniently.

struct Me: Hashable {
    var id, email, name, role: String
    init(_ j: JSON) { id = j["id"].string; email = j["email"].string; name = j["name"].string; role = j["role"].string }
    var initial: String { String((name.isEmpty ? email : name).prefix(1)).uppercased() }
}

struct Bot: Identifiable, Hashable {
    var id, name, label, description: String
    var brief: JSON
    /// The robot head as saved; `{}` means "derive one from the id", as on the web.
    var appearance: JSON
    var pinned, hidden, unread, needsAttention, working: Bool
    var parentBotId: String?
    var visibility: String
    var updatedAt: Date
    var lastMessage: BotMessage?
    var briefLocked: Bool
    var autoReview: Bool
    var memoryCount: Int?
    var projectId: String?
    /// `bot`, or `main` for an agent above every project.
    var kind: String
    var modelId: String?
    var effort: String?
    /// One status, in order: needs_you, working_for, working, queued, checks_back, idle.
    var status: String
    /// The agent whose request it is working on now.
    var workingFor: String?
    /// Deliveries and the person's messages waiting for it.
    var queued: Int
    var nextCheckAt: Date?

    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; label = j["label"].string; description = j["description"].string
        brief = j["brief"].isObject ? j["brief"] : [:]
        appearance = j["appearance"].isObject ? j["appearance"] : [:]
        pinned = j["pinned"].bool; hidden = j["hidden"].bool; unread = j["unread"].bool
        needsAttention = j["needs_attention"].bool; working = j["working"].bool
        parentBotId = j["parent_bot_id"].stringOrNil; visibility = j["visibility"].string
        updatedAt = j["updated_at"].date ?? .now
        lastMessage = j["last_message"].isObject ? BotMessage(j["last_message"]) : nil
        briefLocked = j["brief_locked"].bool; autoReview = j["auto_review"].bool
        memoryCount = j["memory_count"].intOrNil; projectId = j["project_id"].stringOrNil
        kind = j["kind"].stringOrNil ?? "bot"; modelId = j["model_id"].stringOrNil; effort = j["effort"].stringOrNil
        // An older server sends no status: it is derived from the two flags it has.
        status = j["status"].stringOrNil ?? (needsAttention ? "needs_you" : working ? "working" : "idle")
        workingFor = j["working_for"].stringOrNil; queued = j["queued"].int; nextCheckAt = j["next_check_at"].date
    }

    /// The one status line every agent row shows; nil when there is nothing to say.
    var statusLine: String? {
        switch status {
        case "needs_you": "Needs you"
        case "working_for": "Working for \(workingFor ?? "another agent")"
        case "working": "Working…"
        case "queued": "Queued (\(queued))"
        case "checks_back": nextCheckAt.map { "Checks back \($0.formatted(date: .omitted, time: .shortened))" }
        default: nil
        }
    }

    var isMain: Bool { kind == "main" }
    /// `main`, `project` (in a project) or `personal` (in none): what it may reach.
    var level: String { isMain ? "main" : (projectId != nil ? "project" : "personal") }
    var mission: String { brief["mission"].string }
    var duties: [String] { brief["duties"].strings }
    var lastActive: Date { lastMessage?.createdAt ?? updatedAt }
}

struct CredentialField: Hashable { var key, kind, label: String }

struct Attachment: Identifiable, Hashable {
    var id, name, mediaType: String
    /// Where it is in the drive, and what it is: text | image | PDF | Word document | ….
    var path, kind: String
    var bytes: Int
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; mediaType = j["media_type"].string
        path = j["path"].string; kind = j["kind"].string; bytes = j["bytes"].int
    }
    var isImage: Bool { mediaType.hasPrefix("image/") || kind == "image" }
}

struct BotMessage: Identifiable, Hashable {
    var id: String
    var seq: Int
    /// user | bot | activity | approval | system | error | credentials
    var role: String
    var content: String
    var payload: JSON
    var createdAt: Date
    var reactions: [String]

    init(_ j: JSON) {
        id = j["id"].string; seq = j["seq"].int; role = j["role"].string; content = j["content"].string
        payload = j["payload"].isObject ? j["payload"] : [:]
        createdAt = j["created_at"].date ?? .now; reactions = j["reactions"].strings
    }

    var action: JSON { payload["action"] }
    var actionType: String { action["type"].string }
    var ok: Bool? { payload["ok"].boolOrNil }
    var error: String { payload["error"].string }
    var pendingId: String { payload["pending_id"].string }
    var credentialRequestId: String { payload["credential_request_id"].string }
    var screenshotId: String { payload["screenshot_id"].string }
    var host: String { payload["host"].string }
    var purpose: String { payload["purpose"].stringOrNil ?? "sign_in" }
    var retry: Bool { payload["retry"].bool }
    var fromName: String { payload["from"]["name"].string }
    var fromBotId: String { payload["from_bot_id"].string }
    var fromBotName: String { payload["from_bot_name"].string }
    var routine: String { payload["routine"].string }
    var fields: [CredentialField] {
        payload["fields"].array.filter(\.isObject).map { CredentialField(key: $0["key"].string, kind: $0["kind"].string, label: $0["label"].string) }
    }
    var savedLogins: [(id: String, label: String)] {
        payload["saved"].array.filter(\.isObject).map { ($0["id"].string, $0["label"].string) }
    }
    var attachments: [Attachment] { payload["attachments"].array.filter(\.isObject).map(Attachment.init) }
}

struct MessagePage {
    var messages: [BotMessage]
    var pending: Set<String>
    var asking: Set<String>
    var working: Bool
    var conversationId: String?
    /// Every card the bot waits on, in any of its conversations.
    var cards: [PendingCard]
    /// The person's messages waiting behind a turn for another agent.
    var queued: [String]
    /// The agent whose request the bot's turn is on.
    var workingFor: String?
    init(_ j: JSON) {
        messages = j["messages"].array.map(BotMessage.init)
        pending = Set(j["pending"].strings); asking = Set(j["credential_requests"].strings)
        working = j["working"].bool; conversationId = j["conversation_id"].stringOrNil
        cards = j["cards"].array.map(PendingCard.init); queued = j["queued"].strings
        workingFor = j["working_for"].stringOrNil
    }
}

/// A card the bot waits on; `origin` says whose work it is when it is not in this chat.
struct PendingCard: Identifiable, Hashable {
    var id, kind: String
    var conversationId: String?
    var here: Bool
    var origin: String?
    init(_ j: JSON) {
        id = j["id"].string; kind = j["kind"].string; conversationId = j["conversation_id"].stringOrNil
        here = j["here"].bool; origin = j["origin"].stringOrNil
    }
}

/// One of a bot's conversations: a `chat` with its person, or its `inner` one.
struct ChatSummary: Identifiable, Hashable {
    var id, kind, title: String
    /// A `peer` thread's other agent.
    var peerName: String? = nil
    var peerBotId: String? = nil
    var messages: Int
    var last: String
    var current: Bool
    var updatedAt: Date
    init(_ j: JSON) {
        id = j["id"].string; kind = j["kind"].string; title = j["title"].string; messages = j["messages"].int
        last = j["last"].string; current = j["current"].bool; updatedAt = j["updated_at"].date ?? .now
        peerName = j["peer_name"].stringOrNil; peerBotId = j["peer_bot_id"].stringOrNil
    }
}

struct ChatHistory {
    var chats: [ChatSummary]
    var inner: ChatSummary?
    /// One thread per agent the bot works with, latest first.
    var peers: [ChatSummary]
    init(_ j: JSON) {
        chats = j["conversations"].array.map(ChatSummary.init)
        inner = j["inner"].isObject ? ChatSummary(j["inner"]) : nil
        peers = j["peers"].array.map(ChatSummary.init)
    }
    /// The threads to list: `peers`, or on an older server its one `inner`.
    var threads: [ChatSummary] { peers.isEmpty ? (inner.map { [$0] } ?? []) : peers }
}

struct Sent {
    var admitted: Bool
    var refusalReason: String?
    /// Waiting for a turn the bot is doing for another agent.
    var queued: Bool
    init(_ j: JSON) {
        admitted = j["admitted"].boolOrNil != false; refusalReason = j["refusal_reason"].stringOrNil
        queued = j["queued"].bool
    }
}

// MARK: agents working together

/// Something across the person's agents that needs them (`/v1/inbox`).
struct InboxItem: Identifiable, Hashable {
    var id, kind, title, detail, botName: String
    var botId, projectId, projectName, conversationId: String?
    var since: Date
    var actions: [String]
    /// A task's item: the task's number on its project's board.
    var taskNumber: Int?
    init(_ j: JSON) {
        id = j["id"].string; kind = j["kind"].string; title = j["title"].string; detail = j["detail"].string
        botName = j["bot_name"].string; botId = j["bot_id"].stringOrNil; projectId = j["project_id"].stringOrNil
        projectName = j["project_name"].stringOrNil; conversationId = j["conversation_id"].stringOrNil
        since = j["since"].date ?? .now; actions = j["actions"].strings; taskNumber = j["task_number"].intOrNil
    }
}

/// An ask from one agent to another, and where it stands (`/v1/requests`).
struct AgentRequest: Identifiable, Hashable {
    var id, kind, state, stateReason, summary, toBotId: String
    var fromBotId, fromName, toName: String?
    var open: Bool
    var createdAt: Date
    /// When its state last changed: for a working one, when the work started.
    var updatedAt: Date
    var finishedAt: Date?
    var projectId: String?
    init(_ j: JSON) {
        id = j["id"].string; kind = j["kind"].string; state = j["state"].string
        stateReason = j["state_reason"].string; summary = j["summary"].string; toBotId = j["to_bot_id"].string
        fromBotId = j["from_bot_id"].stringOrNil; fromName = j["from_name"].stringOrNil; toName = j["to_name"].stringOrNil
        open = j["open"].bool; createdAt = j["created_at"].date ?? .now
        updatedAt = j["updated_at"].date ?? createdAt; finishedAt = j["finished_at"].date; projectId = j["project_id"].stringOrNil
    }

    var stateWords: String {
        switch state {
        case "queued": "waiting"
        case "waiting_person": "waiting for you"
        case "owned": "owned by \(toName ?? "them")"
        default: state
        }
    }
    var canRetry: Bool { ["dropped", "failed", "cancelled"].contains(state) }
}

/// A project's, or the main agent's, collaboration settings and where each value came from.
struct CollabSettings {
    var settings: JSON
    var source: [String: String]
    init(_ j: JSON) {
        settings = j["settings"]
        source = j["source"].object.mapValues(\.string)
    }
    var notify: Set<String> { Set(settings["notify"].strings) }
}

/// One line of a project's timeline.
struct TimelineEvent: Identifiable, Hashable {
    var id: String { "\(at.timeIntervalSince1970)-\(text)" }
    var at: Date
    var kind, text: String
    init(_ j: JSON) { at = j["at"].date ?? .now; kind = j["kind"].string; text = j["text"].string }
}

/// A voice style for calls: Kokoro's own voice, or one of the robots made from it.
struct VoiceStyle: Identifiable, Hashable {
    var id, name, about: String

    /// The styles, as the server offers them (and the phone's own voice copies them).
    static let all = [
        VoiceStyle(id: "natural", name: "Natural", about: "The voice as it is"),
        VoiceStyle(id: "droid", name: "Droid", about: "Its pitch hops between notes"),
        VoiceStyle(id: "ai", name: "AI robot", about: "One steady pitch, a soft chorus"),
        VoiceStyle(id: "scifi", name: "Sci-fi droid", about: "Hopping notes through a phaser"),
        VoiceStyle(id: "retro", name: "Retro computer", about: "One steady pitch, a little crunch"),
    ]
    static let natural = "natural"
}

/// The server's voice for calls (`GET /bots/{id}/voice`): Kokoro's voices, the voice
/// styles, and the relays the call's audio may go through.
struct ServerVoice {
    struct Relay { var urls: [String]; var username: String?; var credential: String? }
    var available: Bool
    var voices: [VoiceChoice]
    var defaultVoice: String?
    var styles: [VoiceStyle]
    var defaultStyle: String
    var relays: [Relay]

    init(_ j: JSON) {
        available = j["available"].bool
        voices = j["voices"].array.map {
            VoiceChoice(id: $0["id"].string, name: $0["name"].string, locale: $0["accent"].string,
                        group: $0["gender"].string == "male" ? "Male voices" : "Female voices")
        }
        defaultVoice = j["default_voice"].stringOrNil
        let offered = j["styles"].array.map { VoiceStyle(id: $0["id"].string, name: $0["name"].string, about: $0["about"].string) }
        styles = offered.isEmpty ? VoiceStyle.all : offered
        defaultStyle = j["default_style"].stringOrNil ?? VoiceStyle.natural
        relays = j["ice_servers"].array.map {
            let urls = $0["urls"].stringOrNil.map { [$0] } ?? $0["urls"].strings
            return Relay(urls: urls, username: $0["username"].stringOrNil, credential: $0["credential"].stringOrNil)
        }
    }
}

struct SearchResult {
    var bots: [Bot]
    var messages: [(botId: String, botName: String, message: BotMessage)]
    init(_ j: JSON) {
        bots = j["bots"].array.map(Bot.init)
        messages = j["messages"].array.map { ($0["bot_id"].string, $0["bot_name"].string, BotMessage($0)) }
    }
}

struct BriefRevision: Identifiable, Hashable {
    var rev: Int
    var brief: JSON
    /// person | self | parent
    var editorKind, editorName, reason: String
    var changed: [String]
    var createdAt: Date
    var id: Int { rev }
    init(_ j: JSON) {
        rev = j["rev"].int; brief = j["brief"]; editorKind = j["editor_kind"].string; editorName = j["editor_name"].string
        reason = j["reason"].string; changed = j["changed"].strings; createdAt = j["created_at"].date ?? .now
    }
}

/// preference | person | fact | skill | episode
let memoryKinds = ["preference", "person", "fact", "skill", "episode"]

struct Memory: Identifiable, Hashable {
    var id, handle, kind, content: String
    var importance: Int
    var pinned: Bool
    /// self | person | parent | system
    var sourceKind, sourceName: String
    var recallCount: Int
    var updatedAt: Date
    init(_ j: JSON) {
        id = j["id"].string; handle = j["handle"].string; kind = j["kind"].string; content = j["content"].string
        importance = j["importance"].int; pinned = j["pinned"].bool; sourceKind = j["source_kind"].string
        sourceName = j["source_name"].string; recallCount = j["recall_count"].int; updatedAt = j["updated_at"].date ?? .now
    }
}

struct Rule: Identifiable, Hashable {
    var id, actionType, host: String
    /// ask | allow | deny
    var decision: String
    init(_ j: JSON) { id = j["id"].string; actionType = j["action_type"].string; host = j["host"].string; decision = j["decision"].string }
}

/// A file in a team's shared drive. Listings carry no `content`; one file does.
struct TeamFile: Identifiable, Hashable {
    var id, path, name, folder: String
    var version: Int
    var locked: Bool
    var updatedByKind, updatedByName: String
    var updatedAt: Date
    var deletedAt: Date?
    var mediaType: String
    var bytes: Int
    var binary: Bool
    /// text | image | PDF | Word document | spreadsheet | presentation | file
    var kind: String
    var content: String?
    var snippet: String?
    init(_ j: JSON) {
        id = j["id"].string; path = j["path"].string; name = j["name"].string; folder = j["folder"].string
        version = j["version"].int; locked = j["locked"].bool; updatedByKind = j["updated_by_kind"].string
        updatedByName = j["updated_by_name"].string; updatedAt = j["updated_at"].date ?? .now
        deletedAt = j["deleted_at"].date; mediaType = j["media_type"].string; bytes = j["bytes"].int
        binary = j["binary"].bool; kind = j["kind"].string; content = j["content"].stringOrNil; snippet = j["snippet"].stringOrNil
    }
}

struct TeamFiles {
    var members: [(id: String, name: String)]
    var files: [TeamFile]
    var trash: [TeamFile]
    /// Only when searched.
    var matches: [TeamFile]?
    init(_ j: JSON) {
        members = j["team"]["members"].array.map { ($0["id"].string, $0["name"].string) }
        files = j["files"].array.map(TeamFile.init); trash = j["trash"].array.map(TeamFile.init)
        matches = j["matches"].isNull ? nil : j["matches"].array.map(TeamFile.init)
    }
}

struct RoutineRun: Identifiable, Hashable {
    var id: String
    /// schedule | event | test
    var trigger: String
    /// queued | started | refused | skipped | missed
    var status: String
    var detail: String
    var createdAt: Date
    init(_ j: JSON) { id = j["id"].string; trigger = j["trigger"].string; status = j["status"].string; detail = j["detail"].string; createdAt = j["created_at"].date ?? .now }
}

struct Routine: Identifiable, Hashable {
    var id, name, instruction: String
    /// schedule | event
    var kind: String
    var cron: String?
    var timezone: String
    /// The schedule as a person says it ("Weekdays at 08:00"); empty for an event routine.
    var schedule: String
    /// webhook | github | slack, for an event routine.
    var source: String?
    var hookUrl: String?
    var matchEvents: [String]
    var matchContains: String
    var matchActor: String
    var hasSecret, needsSecret: Bool
    /// default | drafts
    var approval: String
    var active: Bool
    var nextFireAt, lastFiredAt: Date?
    var fireCount: Int
    var lastRun: RoutineRun?
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; instruction = j["instruction"].string; kind = j["kind"].string
        cron = j["cron"].stringOrNil; timezone = j["timezone"].string; schedule = j["schedule"].string
        source = j["source"].stringOrNil; hookUrl = j["hook_url"].stringOrNil
        matchEvents = j["match"]["events"].strings; matchContains = j["match"]["contains"].string; matchActor = j["match"]["actor"].string
        hasSecret = j["has_secret"].bool; needsSecret = j["needs_secret"].bool; approval = j["approval"].string
        active = j["active"].bool; nextFireAt = j["next_fire_at"].date; lastFiredAt = j["last_fired_at"].date
        fireCount = j["fire_count"].int; lastRun = j["last_run"].isObject ? RoutineRun(j["last_run"]) : nil
    }
}

struct Skill: Identifiable, Hashable {
    var id: String
    /// Called as `/name` in a message.
    var name, title: String
    /// When to use it.
    var when, inputs: String
    var steps: [String]
    var checks, output, approvals: String
    /// A draft is not offered to bots until a person marks it ready.
    var status: String
    /// person | bot | demonstration | marketplace | template
    var source: String
    var useCount: Int
    var updatedByName: String
    var updatedAt: Date
    /// The agents it is for; empty means every agent.
    var botIds: [String]
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; title = j["title"].string; when = j["when"].string
        inputs = j["inputs"].string; steps = j["steps"].strings; checks = j["checks"].string; output = j["output"].string
        approvals = j["approvals"].string; status = j["status"].string; source = j["source"].string
        useCount = j["use_count"].int; updatedByName = j["updated_by_name"].string
        updatedAt = j["updated_at"].date ?? .now; botIds = j["bot_ids"].strings
    }
    func isFor(_ botId: String) -> Bool { botIds.isEmpty || botIds.contains(botId) }
}

struct MarketSkill: Identifiable, Hashable {
    var key, name, title, category, blurb: String
    var installed: Bool
    var id: String { key }
    init(_ j: JSON) { key = j["key"].string; name = j["name"].string; title = j["title"].string; category = j["category"].string; blurb = j["blurb"].string; installed = j["installed"].bool }
}

struct CalendarPage {
    var occurrences: [CalOccurrence]
    var events: [String: CalEvent]
    var label: String
    init(_ j: JSON) {
        var events: [String: CalEvent] = [:]
        for (k, v) in j["events"].object { events[k] = CalEvent(v) }
        self.events = events
        label = j["space"]["label"].string
        occurrences = j["occurrences"].array.compactMap { o in
            guard let e = events[o["event_id"].string], let s = o["start"].date, let en = o["end"].date else { return nil }
            return CalOccurrence(event: e, start: s, end: en)
        }
    }
}

/// One time an event happens.
struct CalOccurrence: Identifiable, Hashable {
    var event: CalEvent
    var start: Date
    var end: Date
    var id: String { "\(event.id)@\(start.timeIntervalSince1970)" }
}

struct CalAttendee: Hashable {
    /// `person` or `agent` — an agent attending is woken when the event starts.
    var kind, name, id, email: String
    init(kind: String, name: String, id: String = "", email: String = "") { self.kind = kind; self.name = name; self.id = id; self.email = email }
    init(_ j: JSON) { kind = j["kind"].string == "agent" ? "agent" : "person"; name = j["name"].string; id = j["id"].string; email = j["email"].string }
    var json: JSON { ["kind": .string(kind), "name": .string(name), "id": .string(id), "email": .string(email)] }
}

/// An event, or a repeating series of them.
struct CalEvent: Identifiable, Hashable {
    var id: String
    var projectId: String?
    var title: String
    var start, end: Date
    var timezone: String
    var allDay: Bool
    /// The repeat as an RRULE (empty for none), and in words.
    var `repeat`, repeatText: String
    var location, notes: String
    var attendees: [CalAttendee]
    /// Minutes before each occurrence when the phone reminds.
    var reminders: [Int]
    var createdBy, updatedBy: String
    init(_ j: JSON) {
        id = j["id"].string; projectId = j["project_id"].stringOrNil; title = j["title"].string
        start = j["start"].date ?? .now; end = j["end"].date ?? .now; timezone = j["timezone"].string
        allDay = j["all_day"].bool; `repeat` = j["repeat"].string; repeatText = j["repeat_text"].string
        location = j["location"].string; notes = j["notes"].string; attendees = j["attendees"].array.map(CalAttendee.init)
        reminders = j["reminders"].array.map(\.int); createdBy = j["created_by"].string; updatedBy = j["updated_by"].string
    }
    var repeats: Bool { !`repeat`.isEmpty }
}

/// How an app looks in a list: its brand mark (one SVG path on a 24×24 canvas), drawn
/// white on its colour, or with no mark its initial.
struct AppIcon: Hashable {
    var mark: String?
    /// `#rrggbb`
    var color: String
    var letter: String
    init(_ j: JSON, title: String) {
        mark = j["mark"].stringOrNil
        color = j["color"].string.count == 7 ? j["color"].string : "#4B5563"
        letter = !j["letter"].string.isEmpty ? j["letter"].string : (title.isEmpty ? "?" : String(title.prefix(1)).uppercased())
    }
}

struct ConnectorTool: Hashable {
    var name, description: String
    /// Runs without asking; anything else asks the person first.
    var readOnly: Bool
    init(_ j: JSON) { name = j["name"].string; description = j["description"].string; readOnly = j["read_only"].bool }
}

/// An app the organization connected: agents call its tools directly.
struct Connector: Identifiable, Hashable {
    var id, name, title, url: String
    /// `ok`, or `error` with `lastError` saying why.
    var status, lastError: String
    var enabled, hasToken: Bool
    var catalogKey: String?
    var builtIn: Bool
    /// `oauth` (signed in), `login` (a form) or `token`.
    var connect: String
    var icon: AppIcon
    var tools: [ConnectorTool]
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; title = j["title"].string; url = j["url"].string
        status = j["status"].string; lastError = j["last_error"].string; enabled = j["enabled"].bool
        hasToken = j["has_token"].bool; catalogKey = j["catalog_key"].stringOrNil; builtIn = j["built_in"].bool
        connect = j["connect"].string; icon = AppIcon(j["icon"], title: j["title"].string); tools = j["tools"].array.map(ConnectorTool.init)
    }
    var ok: Bool { status == "ok" }
}

/// One field of a login app's form (a mailbox's address and app password, …).
struct ConnectorField: Hashable {
    var key, label: String
    var secret, optional: Bool
    var placeholder, help: String
    init(_ j: JSON) { key = j["key"].string; label = j["label"].string; secret = j["secret"].bool; optional = j["optional"].bool; placeholder = j["placeholder"].string; help = j["help"].string }
}

struct MarketConnector: Identifiable, Hashable {
    var key, title, category, blurb: String
    /// `oauth`, `login`, `token` or `none`.
    var connect: String
    var builtIn: Bool
    var icon: AppIcon
    var keyHelp: String
    var needsToken: Bool
    var fields: [ConnectorField]
    /// False for a sign-in app this server's admin has not set up yet (`setup` says how).
    var ready: Bool
    var setup: String
    var installed: Bool
    var id: String { key }
    init(_ j: JSON) {
        key = j["key"].string; title = j["title"].string; category = j["category"].string; blurb = j["blurb"].string
        connect = j["connect"].string; builtIn = j["built_in"].bool; icon = AppIcon(j["icon"], title: j["title"].string)
        keyHelp = j["key_help"].string; needsToken = j["needs_token"].bool; fields = j["fields"].array.map(ConnectorField.init)
        ready = j["ready"].boolOrNil != false; setup = j["setup"].string; installed = j["installed"].bool
    }
}

struct VaultEntry: Identifiable, Hashable {
    var id, host, label: String
    var kinds: [String]
    var autoUse: Bool
    var useCount: Int
    var lastUsedAt: Date?
    init(_ j: JSON) { id = j["id"].string; host = j["host"].string; label = j["label"].string; kinds = j["kinds"].strings; autoUse = j["auto_use"].bool; useCount = j["use_count"].int; lastUsedAt = j["last_used_at"].date }
}

struct GroupMember: Identifiable, Hashable {
    var id, name, label: String
    var working: Bool
    init(_ j: JSON) { id = j["id"].string; name = j["name"].string; label = j["label"].string; working = j["working"].bool }
}

struct GroupMessage: Identifiable, Hashable {
    var id: String
    var seq: Int
    /// person | bot | system
    var authorKind: String
    var authorBotId: String?
    var authorName, content: String
    var payload: JSON
    /// Set on a reply in a thread: the message the thread hangs off.
    var threadRoot: String?
    var createdAt: Date
    var reactions: [String]
    init(_ j: JSON) {
        id = j["id"].string; seq = j["seq"].int; authorKind = j["author_kind"].string; authorBotId = j["author_bot_id"].stringOrNil
        authorName = j["author_name"].string; content = j["content"].string; payload = j["payload"]
        threadRoot = j["thread_root"].stringOrNil; createdAt = j["created_at"].date ?? .now; reactions = j["reactions"].strings
    }
}

struct ChatGroup: Identifiable, Hashable {
    var id, name: String
    /// Answers a message that names nobody.
    var leadBotId: String?
    var members: [GroupMember]
    var unread: Bool
    var updatedAt: Date
    var lastMessage: GroupMessage?
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; leadBotId = j["lead_bot_id"].stringOrNil
        members = j["members"].array.map(GroupMember.init); unread = j["unread"].bool
        updatedAt = j["updated_at"].date ?? .now; lastMessage = j["last_message"].isObject ? GroupMessage(j["last_message"]) : nil
    }
    var working: Bool { members.contains(where: \.working) }
    var lastActive: Date { lastMessage?.createdAt ?? updatedAt }
}

/// A person's bot teams gathered around one piece of ongoing work.
struct Project: Identifiable, Hashable {
    var id, name, description: String
    /// What every bot in it works under, alongside its own brief.
    var instructions: String
    var pinned: Bool
    var bots: [ProjectBot]
    var groups: [String]
    var lastActive: Date
    /// What each role may do here: role → its permissions.
    var permissions: [String: [String]]
    /// What each permission means, in words.
    var permissionNames: [String: String]
    /// What each role is for, in words.
    var roles: [String: String]
    var tasksOpen: Int
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; description = j["description"].string; instructions = j["instructions"].string
        pinned = j["pinned"].bool; bots = j["bots"].array.map(ProjectBot.init); groups = j["groups"].strings
        lastActive = j["last_active"].date ?? j["updated_at"].date ?? .now
        permissions = j["permissions"].object.mapValues(\.strings)
        permissionNames = j["permission_names"].object.mapValues(\.string)
        roles = j["roles"].object.mapValues(\.string); tasksOpen = j["tasks_open"].int
    }
    var working: Bool { bots.contains(where: \.working) }
    var needsAttention: Bool { bots.contains(where: \.needsAttention) }
    var unread: Bool { bots.contains(where: \.unread) }
    /// Each team's lead (or, where its lead is not visible, its first bot).
    var leads: [ProjectBot] { bots.filter { b in b.parentBotId == nil || !bots.contains { $0.id == b.parentBotId } } }
}

struct ProjectBot: Identifiable, Hashable {
    var id, name, label: String
    var parentBotId: String?
    /// Lead, member or reviewer: what it is in the project.
    var role: String
    var appearance: JSON
    var unread, needsAttention, working: Bool
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; label = j["label"].string; parentBotId = j["parent_bot_id"].stringOrNil
        appearance = j["appearance"].isObject ? j["appearance"] : [:]; unread = j["unread"].bool
        needsAttention = j["needs_attention"].bool; working = j["working"].bool
        role = j["role"].string.isEmpty ? "member" : j["role"].string
    }
}

/// One team's drive in a project: its lead, and its files (opened through the lead).
struct ProjectDrive: Identifiable {
    var leadId, leadName: String
    var files: [TeamFile]
    var id: String { leadId }
    init(_ j: JSON) { leadId = j["lead"]["id"].string; leadName = j["lead"]["name"].string; files = j["files"].array.map(TeamFile.init) }
}

/// A model in the organisation's catalog, as an admin added it.
struct AiModel: Identifiable, Hashable {
    var id, name, description, provider: String
    /// The provider's own name for it: its version.
    var model: String
    var efforts: [String]
    var defaultEffort: String
    var isDefault: Bool
    /// Offered to people; an admin can keep one in the catalog but out of the picker.
    var enabled: Bool
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; description = j["description"].string; provider = j["provider"].string
        model = j["model"].string; efforts = j["efforts"].array.map(\.display); defaultEffort = j["default_effort"].string
        isDefault = j["is_default"].bool; enabled = j["enabled"].boolOrNil != false
    }
}

/// One thing a project's agents know together: about something, by whom, and when.
struct TeamFact: Hashable, Identifiable {
    var about, aspect, content, author: String
    var createdAt: Date
    var id: String { "\(about)|\(aspect)|\(createdAt.timeIntervalSince1970)" }
    init(_ j: JSON) { about = j["about"].string; aspect = j["aspect"].string; content = j["content"].string; author = j["author"].string; createdAt = j["created_at"].date ?? .now }
}

/// A task on a project's board.
struct ProjectTask: Identifiable, Hashable {
    var id: String
    var number: Int
    var title, detail: String
    /// todo, doing, review, done or blocked.
    var status: String
    var ownerId, ownerName: String?
    var createdBy: String
    /// Its log: one "who: what" line per note, oldest first.
    var notes: String
    var due: Date?
    var updatedAt: Date
    init(_ j: JSON) {
        id = j["id"].string; number = j["number"].int; title = j["title"].string; detail = j["detail"].string
        status = j["status"].string.isEmpty ? "todo" : j["status"].string; ownerId = j["owner_bot_id"].stringOrNil
        ownerName = j["owner_name"].stringOrNil; createdBy = j["created_by"].string; notes = j["notes"].string
        due = j["due_at"].date; updatedAt = j["updated_at"].date ?? .now
    }
}

// --- sheets ------------------------------------------------------------------------

/// Where a sheet lives: a project, or (no `projectId`) the person's main space.
struct SheetSpace: Hashable {
    var projectId: String?
    /// "main", or the project's name.
    var label: String
    init(_ j: JSON) { projectId = j["project_id"].stringOrNil; label = j["label"].string }
}

/// A sheet in a listing: its name, its tabs' names, and who changed it last.
struct SheetBrief: Identifiable, Hashable {
    var id, name: String
    var projectId: String?
    var tabs: [String]
    /// Goes up with every change; an open sheet refetches when it has moved on.
    var version: Int
    var createdBy, updatedBy: String
    var createdAt, updatedAt: Date
    init(_ j: JSON) {
        id = j["id"].string; name = j["name"].string; projectId = j["project_id"].stringOrNil
        tabs = j["tabs"].array.map { $0.stringOrNil ?? $0["name"].string }
        version = j["version"].int; createdBy = j["created_by"].string; updatedBy = j["updated_by"].string
        createdAt = j["created_at"].date ?? .now; updatedAt = j["updated_at"].date ?? .now
    }
}

/// A whole sheet: its listing, and each tab's cells as the grid shows them.
struct SheetFull {
    var brief: SheetBrief
    var tabs: [SheetTab]
    init(_ j: JSON) { brief = SheetBrief(j); tabs = j["tabs"].array.filter(\.isObject).map(SheetTab.init) }
    var id: String { brief.id }
    var name: String { brief.name }
    var version: Int { brief.version }
}

/// One cell: what it works out to (`value`), how it shows (`text`), and for a formula
/// or forced text, what was typed (`raw`).
struct SheetCell: Hashable {
    /// A number, text, true/false, null, or `{error: "#REF!"}`.
    var value: JSON
    var text: String
    var raw: String?
    init(_ j: JSON) { value = j["v"]; text = j["t"].string; raw = j["r"].stringOrNil }
    var isNumber: Bool { if case .number = value { return true }; return false }
    var isError: Bool { value.isObject }
    /// What to edit: the formula, or the number unformatted, or the text.
    var input: String {
        if let raw { return raw }
        switch value {
        case .number: return value.display
        case .bool(let b): return b ? "TRUE" : "FALSE"
        default: return text
        }
    }
}

/// How a cell is drawn: a number format, and bold, italic, alignment and colours.
struct CellFormat: Hashable {
    var json: JSON
    /// general | number | percent | currency | date | datetime | time | text
    var numFormat: String { json["num"].string }
    var bold: Bool { json["b"].bool }
    var italic: Bool { json["i"].bool }
    var underline: Bool { json["u"].bool }
    /// left | center | right, or empty: numbers right, everything else left.
    var align: String { json["align"].string }
    var color: String { json["color"].string }
    var fill: String { json["fill"].string }
}

/// One tab of a sheet.
struct SheetTab: Hashable {
    var name: String
    /// By address: `B5`.
    var cells: [String: SheetCell]
    var formats: [String: CellFormat]
    /// Pixels, by column letter: only the columns someone resized.
    var widths: [String: Double]
    var freezeRows, freezeCols: Int
    /// How far the filled cells reach (1-based counts).
    var rows, cols: Int
    init(_ j: JSON) {
        name = j["name"].string
        cells = j["cells"].object.filter { $0.value.isObject }.mapValues(SheetCell.init)
        formats = j["formats"].object.filter { $0.value.isObject }.mapValues(CellFormat.init)
        widths = j["widths"].object.compactMapValues(\.doubleOrNil)
        freezeRows = j["freeze"][0].int; freezeCols = j["freeze"][1].int
        rows = j["rows"].int; cols = j["cols"].int
    }
}

/// What the calculator worked out: `text` is what to show.
struct CalcResult: Hashable {
    var expression: String
    var value: JSON
    var text: String
    init(_ j: JSON) { expression = j["expression"].string; value = j["value"]; text = j["text"].string }
    /// `#DIV/0!` and the like: a result, but not a number to go on with.
    var isError: Bool { value.isObject }
}

// --- billing -----------------------------------------------------------------------
// Money is integer cents in a lowercase currency code; a nil limit is unlimited.

struct PlanLimits: Hashable {
    var maxAgents, maxMembers: Int?
    /// AI spend a month on the platform's keys.
    var monthlyAiCents: Int?
    /// Whether the organization may add its own AI keys.
    var byok: Bool
    init(_ j: JSON) { maxAgents = j["max_agents"].intOrNil; maxMembers = j["max_members"].intOrNil; monthlyAiCents = j["monthly_ai_cents"].intOrNil; byok = j["byok"].bool }
}

struct Plan: Identifiable, Hashable {
    var id, code, name, description: String
    var priceCents: Int
    /// Zero when it isn't sold yearly.
    var yearlyPriceCents: Int
    var currency: String
    var trialDays: Int
    var limits: PlanLimits
    /// False on a reseller's plan, which gives what its base plan gives.
    var hasLimits: Bool
    var features: [String]
    var position: Int
    init(_ j: JSON) {
        id = j["id"].string; code = j["code"].string; name = j["name"].string; description = j["description"].string
        priceCents = j["price_cents"].int; yearlyPriceCents = j["yearly_price_cents"].int
        currency = j["currency"].string.isEmpty ? "usd" : j["currency"].string; trialDays = j["trial_days"].int
        limits = PlanLimits(j["limits"]); hasLimits = !j["limits"].object.isEmpty; features = j["features"].strings; position = j["position"].int
    }
    var free: Bool { priceCents == 0 && yearlyPriceCents == 0 }
}

struct Subscription: Hashable {
    var id, planId: String
    /// `pending`, `trialing`, `active`, `past_due`, `canceled` or `expired`.
    var status: String
    /// `month` or `year`.
    var interval: String
    /// `stripe`, `razorpay`, `revenuecat` or `manual`.
    var provider: String
    var currentPeriodEnd: Date?
    var cancelAtPeriodEnd: Bool
    init(_ j: JSON) { id = j["id"].string; planId = j["plan_id"].string; status = j["status"].string; interval = j["interval"].string; provider = j["provider"].string; currentPeriodEnd = j["current_period_end"].date; cancelAtPeriodEnd = j["cancel_at_period_end"].bool }
}

struct Usage: Hashable {
    var agents, members: Int
    /// This month's AI spend on the platform's keys.
    var aiCents: Int
    /// Providers the organization has its own key for.
    var ownKeys: [String]
    var limits: PlanLimits
    init(_ j: JSON) { agents = j["agents"].int; members = j["members"].int; aiCents = j["ai_cents"].int; ownKeys = j["own_keys"].strings; limits = PlanLimits(j["limits"]) }
}

struct Payment: Identifiable, Hashable {
    var id, provider: String
    var amountCents: Int
    var currency, status, description: String
    var occurredAt: Date?
    init(_ j: JSON) { id = j["id"].string; provider = j["provider"].string; amountCents = j["amount_cents"].int; currency = j["currency"].string; status = j["status"].string; description = j["description"].string; occurredAt = j["occurred_at"].date }
}

/// The App Store / Play product ids for in-app purchase through RevenueCat.
struct AppStoreBilling: Hashable {
    var iosKey, androidKey: String
    /// By plan code: `{apple: ..., google: ...}`.
    var products: [String: [String: String]]
    init(_ j: JSON) {
        iosKey = j["ios_key"].string; androidKey = j["android_key"].string
        products = j["products"].object.mapValues { $0.object.compactMapValues(\.stringOrNil) }
    }
}

/// The organization's Billing page (`GET /billing`).
struct Billing {
    /// `self_hosted` or `saas`.
    var edition: String
    var plan: Plan?
    var subscription: Subscription?
    var plans: [Plan]
    /// The card processors set up on the server: `stripe`, `razorpay`.
    var providers: [String]
    var usage: Usage
    var payments: [Payment]
    /// A card is on file with Stripe, so its portal can be opened.
    var canManage: Bool
    /// Owners and admins.
    var canChange: Bool
    /// `active` or `suspended`.
    var status: String
    var suspendedReason: String
    /// The reseller's brand name, for a reseller's customer.
    var soldBy: String?
    var appStore: AppStoreBilling
    init(_ j: JSON) {
        edition = j["edition"].string; plan = j["plan"].isObject ? Plan(j["plan"]) : nil
        subscription = j["subscription"].isObject ? Subscription(j["subscription"]) : nil
        plans = j["plans"].array.filter(\.isObject).map(Plan.init).sorted { $0.position < $1.position }
        providers = j["providers"].strings; usage = Usage(j["usage"]); payments = j["payments"].array.filter(\.isObject).map(Payment.init)
        canManage = j["can_manage"].bool; canChange = j["can_change"].bool
        status = j["status"].string.isEmpty ? "active" : j["status"].string; suspendedReason = j["suspended_reason"].string
        soldBy = j["sold_by"].string.isEmpty ? nil : j["sold_by"].string; appStore = AppStoreBilling(j["app_store"])
    }
}

struct CheckoutResult {
    var done: Bool
    var url: String?
    /// Down to a free plan: it starts when what was paid for runs out.
    var atPeriodEnd: Bool
    init(_ j: JSON) { done = j["done"].bool; url = j["url"].string.isEmpty ? nil : j["url"].string; atPeriodEnd = j["at_period_end"].bool }
}

/// One AI provider and whether the organization, or its plan, has a key for it.
struct AIProvider: Identifiable, Hashable {
    var name, label, signupUrl: String
    /// What a key looks like: `sk-ant-…`.
    var keyHint: String
    var needsKey: Bool
    /// The provider takes an address of its own (a self-hosted or compatible server).
    var customUrl: Bool
    var defaultUrl: String
    /// The organization saved its own key; `hint` is its last four characters.
    var set: Bool
    var hint, baseUrl: String
    /// The platform has a key for it, so the plan covers it.
    var included: Bool
    var id: String { name }
    init(_ j: JSON) {
        name = j["name"].string; label = j["label"].string.isEmpty ? j["name"].string : j["label"].string
        signupUrl = j["signup_url"].string; keyHint = j["key_hint"].string; needsKey = j["needs_key"].boolOrNil != false
        customUrl = j["custom_url"].bool; defaultUrl = j["default_url"].string; set = j["set"].bool
        hint = j["hint"].string; baseUrl = j["base_url"].string; included = j["included"].bool
    }
}

struct AIKeys {
    var providers: [AIProvider]
    /// Whether the plan lets the organization add its own keys.
    var byok: Bool
    init(_ j: JSON) { providers = j["providers"].array.filter(\.isObject).map(AIProvider.init); byok = j["byok"].boolOrNil != false }
}

struct KeyTest {
    var ok: Bool
    var error: String
    var models: [String]
    init(_ j: JSON) { ok = j["ok"].bool; error = j["error"].string; models = j["models"].strings }
}

struct ResellerAccess: Identifiable, Hashable {
    var id, name, code: String
    /// `owner` or `staff`.
    var role: String
    init(_ j: JSON) { id = j["id"].string; name = j["name"].string; code = j["code"].string; role = j["role"].string }
}

struct PlatformAccess {
    /// `self_hosted` or `saas`; empty from a server from before plans.
    var edition: String
    var platformAdmin: Bool
    var resellers: [ResellerAccess]
    init(_ j: JSON) { edition = j["edition"].string; platformAdmin = j["platform_admin"].bool; resellers = j["resellers"].array.filter(\.isObject).map(ResellerAccess.init) }
    var saas: Bool { edition == "saas" }
}
