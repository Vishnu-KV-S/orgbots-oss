import Foundation
import Observation
import UIKit

/// One bot's transcript, kept current by polling with a cursor — the web app's
/// contract: `seq` only grows, so each poll asks for what follows the last row it has.
/// Fast while the bot works, slow when idle, and paused while the app is in the
/// background so a pocketed phone does not keep the radio awake.
///
/// It follows the person's current chat with the bot — starting over when that changes,
/// here or on another device — or, with `conversationId`, one conversation for good.
@Observable
final class Conversation {
    let api: API
    let botId: String
    let conversationId: String?

    /// The conversation on screen, as the server last said.
    private(set) var shown: String?
    private(set) var messages: [BotMessage] = []
    private(set) var pending: Set<String> = []
    private(set) var asking: Set<String> = []
    private(set) var working = false
    private(set) var loaded = false
    /// Every card the bot waits on, in any of its conversations (its work for another agent too).
    private(set) var cards: [PendingCard] = []
    /// The person's messages waiting behind a turn for another agent.
    private(set) var queued: [String] = []
    /// The agent whose request the bot is working on now.
    private(set) var workingFor: String?
    /// The reply the bot is writing right now, as it grows; nil when it is not writing.
    private(set) var draft: String?
    /// Replies that took a draft's place on screen: drawn where the draft was, at once.
    private(set) var landed: Set<String> = []
    private(set) var error: String?
    /// The transcript folded into what the screen draws.
    private(set) var items: [Item] = []

    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var letGo: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    var waiting: Int { pending.count + asking.count }

    init(api: API, botId: String, conversationId: String? = nil) {
        self.api = api
        self.botId = botId
        self.conversationId = conversationId
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setActive(false) }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setActive(true) }
        })
        start()
    }

    /// Stop polling for good: the screen is gone.
    func close() {
        loop?.cancel(); sleeper?.cancel(); draftTask?.cancel(); letGo?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let next = await self.tick()
                // Sleep until the next poll, or until poked (which cancels the sleep).
                let nap = Task { _ = try? await Task.sleep(for: next) }
                self.sleeper = nap
                await nap.value
            }
        }
    }

    /// Fetch now, outside the timer — after sending, so the message appears at once.
    func poke() { sleeper?.cancel() }

    /// Start over, after a new chat or an earlier one was opened.
    func restart() {
        messages = []; items = []; cursor = 0; shown = nil; loaded = false
        poke()
    }

    /// A reaction changed: keep the message as the server now has it.
    func update(_ message: BotMessage) {
        guard let i = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[i] = message
        items = Item.group(messages)
    }

    private func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on { start() } else {
            loop?.cancel(); sleeper?.cancel()
            draftTask?.cancel(); draftTask = nil
        }
    }

    private func tick() async -> Duration {
        do {
            let page = try await api.fetchMessages(botId, after: cursor, conversation: conversationId)
            if let shown, let now = page.conversationId, now != shown {
                // The current chat changed elsewhere: read the new one from its start, now.
                messages = []; items = []; cursor = 0; self.shown = now; loaded = false
                return .zero
            }
            if shown == nil { shown = page.conversationId }
            if let last = page.messages.last {
                cursor = last.seq
                let seen = Set(messages.map(\.id))
                let fresh = page.messages.filter { !seen.contains($0.id) }
                if !fresh.isEmpty {
                    messages += fresh
                    // The reply has landed: it takes the draft's place, where the draft was.
                    if draft != nil, let reply = fresh.last(where: { $0.role == "bot" }) {
                        landed.insert(reply.id)
                        draft = nil
                        letGo?.cancel()
                    }
                    items = Item.group(messages)
                }
            }
            if pending != page.pending { pending = page.pending }
            if asking != page.asking { asking = page.asking }
            if working != page.working { working = page.working }
            if cards != page.cards { cards = page.cards }
            if queued != page.queued { queued = page.queued }
            if workingFor != page.workingFor { workingFor = page.workingFor }
            follow(page.working)
            error = nil
            loaded = true
            return page.working ? .seconds(1) : .seconds(3)
        } catch is CancellationError {
            return .seconds(3)
        } catch {
            self.error = error.localizedDescription
            return .seconds(3)
        }
    }

    /// Follow the reply as it is written while the bot works; stop when it does not.
    private func follow(_ on: Bool) {
        if on && active && draftTask == nil {
            let stream = api.draftStream(botId)
            draftTask = Task { [weak self] in
                for await event in stream {
                    guard let self else { return }
                    let text = event["text"].string
                    if !text.isEmpty {
                        self.letGo?.cancel()
                        self.draft = text
                    } else if self.draft != nil {
                        // The draft went away: the message has landed — fetch it now. The
                        // draft stays until the message is here to take its place.
                        self.poke()
                        self.dropDraftSoon()
                    }
                }
                self?.draftTask = nil
            }
        } else if !on, let task = draftTask {
            task.cancel()
            draftTask = nil
            if draft != nil { dropDraftSoon() }
        }
    }

    private func dropDraftSoon() {
        letGo?.cancel()
        letGo = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            self?.draft = nil
        }
    }
}

/// Consecutive activity rows fold into one "worked" block, as on the web; a turn with
/// another bot — asking a helper, messaging a bot, making one — keeps its question and
/// answer together, and turns with bots back to back share one line of their faces.
enum Item: Identifiable, Hashable {
    case message(BotMessage)
    case work(WorkItem)
    case talks(TalksItem)

    var id: String {
        switch self {
        case .message(let m): m.id
        case .work(let w): w.id
        case .talks(let t): t.id
        }
    }

    var start: Date {
        switch self {
        case .message(let m): m.createdAt
        case .work(let w): w.steps.first!.createdAt
        case .talks(let t): t.talks.first!.ask.createdAt
        }
    }

    var end: Date {
        switch self {
        case .message(let m): m.createdAt
        case .work(let w): w.steps.last!.createdAt
        case .talks(let t): (t.talks.last!.answer ?? t.talks.last!.ask).createdAt
        }
    }

    static let talkActions: Set<String> = ["ask_bot", "message_bot", "create_bot", "bot_answer"]

    static func group(_ messages: [BotMessage]) -> [Item] {
        var items: [Item] = []
        for m in messages {
            if m.role == "activity" && talkActions.contains(m.actionType) {
                // An answer — or a refusal, which comes as a failed ask — closes the open
                // ask to the same bot.
                let closes = m.actionType == "bot_answer" || (m.actionType == "ask_bot" && m.ok == false)
                var closed = false
                if closes {
                    let name = m.action["bot"].string.lowercased()
                    outer: for i in items.indices.reversed() {
                        guard case .talks(var g) = items[i] else { continue }
                        for t in g.talks.indices.reversed() where g.talks[t].open && g.talks[t].botName.lowercased() == name {
                            g.talks[t].answer = m
                            items[i] = .talks(g)
                            closed = true
                            break outer
                        }
                    }
                }
                if closed { continue }
                if case .talks(var g) = items.last {
                    g.talks.append(TalkItem(ask: m))
                    items[items.count - 1] = .talks(g)
                } else {
                    items.append(.talks(TalksItem(talks: [TalkItem(ask: m)])))
                }
            } else if m.role == "activity" {
                if case .work(var w) = items.last {
                    w.steps.append(m)
                    items[items.count - 1] = .work(w)
                } else {
                    items.append(.work(WorkItem(id: m.id, steps: [m])))
                }
            } else {
                items.append(.message(m))
            }
        }
        for i in items.indices {
            guard case .work(var w) = items[i] else { continue }
            if i > 0 { w.startedAt = items[i - 1].end }
            if i < items.count - 1 { w.endedAt = items[i + 1].start }
            items[i] = .work(w)
        }
        return items
    }
}

struct WorkItem: Hashable {
    var id: String
    var steps: [BotMessage]
    /// When the work began: the end of what came before it.
    var startedAt: Date?
    /// When what followed the block began; nil while it is the last thing.
    var endedAt: Date?
}

/// Turns with other bots, back to back.
struct TalksItem: Hashable {
    var talks: [TalkItem]
    var id: String { talks.first!.id }
    var open: Bool { talks.contains(where: \.open) }
}

/// One turn with another bot: what was asked, and what came back.
struct TalkItem: Hashable, Identifiable {
    /// `ask_bot`, `message_bot`, `create_bot` — or a `bot_answer` with no ask before it.
    var ask: BotMessage
    /// The helper's answer, or the note that it could not take the task.
    var answer: BotMessage?
    var id: String { ask.id }
    var kind: String { ask.actionType }
    var botName: String { ask.action["bot"].string }
    var botId: String {
        for k in ["helper_id", "recipient_id", "bot_id"] {
            let v = ask.payload[k].string
            if !v.isEmpty { return v }
            if let a = answer?.payload[k].string, !a.isEmpty { return a }
        }
        return ""
    }
    /// Still waiting on the helper: asked, accepted, and not yet answered.
    var open: Bool { kind == "ask_bot" && ask.ok != false && answer == nil }
}
