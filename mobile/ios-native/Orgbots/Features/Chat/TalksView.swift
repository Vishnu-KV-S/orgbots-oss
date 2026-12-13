import SwiftUI

/// Every bot the person has, by id and by name, for showing who a bot talked to: a
/// helper is named in a step by its name and, when the server knew it, its id. Loaded
/// once, and again only when asked for a bot it does not know — at most every half minute.
@Observable
final class Roster {
    static let shared = Roster()
    private var byId: [String: Bot] = [:]
    private var byName: [String: Bot] = [:]
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var loading = false

    func find(id: String = "", name: String = "", api: API) -> Bot? {
        let hit = byId[id] ?? byName[name.trimmingCharacters(in: .whitespaces).lowercased()]
        if hit == nil && (!id.isEmpty || !name.isEmpty) { Task { await load(api) } }
        return hit
    }

    private func load(_ api: API) async {
        if loading || (loadedAt.map { Date.now.timeIntervalSince($0) < 30 } ?? false) { return }
        loading = true
        defer { loading = false; loadedAt = .now }
        guard let bots = try? await api.listBots(level: "all") else { return }
        byId = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        byName = Dictionary(bots.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    }
}

/// Turns with other bots as one quiet line, as the work line is (Flutter's `TalksView`):
/// their faces, small and overlapping, and what happened — "Asked Researcher · 1m 12s ›",
/// or "Worked with Researcher and Writer" for several back to back. Shimmering while one
/// still works. Tapped, one turn opens to the thread with that bot; several open to a
/// list of them.
struct TalksRow: View {
    @Environment(Session.self) private var session
    var item: TalksItem
    var bot: Bot
    var conversation: Conversation
    @State private var route: TalkRoute?

    struct Other: Identifiable { var id: String; var bot: Bot?; var name: String }

    private func others() -> [Other] {
        var seen = Set<String>()
        var out: [Other] = []
        for t in item.talks where seen.insert(t.botName.lowercased()).inserted {
            let b = Roster.shared.find(id: t.botId, name: t.botName, api: session.api)
            out.append(Other(id: b?.id ?? t.botName.lowercased(), bot: b, name: b?.name ?? (t.botName.isEmpty ? "a helper" : t.botName)))
        }
        return out
    }

    var body: some View {
        let talks = item.talks
        let live = item.open && conversation.working
        let others = others()
        let failed = talks.contains { $0.ask.ok == false || $0.answer?.ok == false }
        let summary = summary(talks: talks, others: others, live: live)
        TapButton {
            Haptic.tap()
            if talks.count == 1, let t = talks.first {
                route = .thread(botId: t.botId, botName: t.botName)
            } else {
                route = .list
            }
        } label: {
            HStack(spacing: 0) {
                TalkFaces(bots: others.map(\.bot), working: live)
                Text(summary).font(.system(size: 15.5)).lineLimit(1).chatShimmer(live)
                    .padding(.leading, 9)
                if live {
                    Elapsed(since: talks.first!.ask.createdAt, size: 13).padding(.leading, 8)
                } else if failed {
                    Icon(.errorOutline, size: 15).foregroundStyle(Palette.textFaint).padding(.leading, 6)
                }
                Icon(.chevronRightRounded, size: 18).foregroundStyle(Palette.textFaint).padding(.leading, 2)
            }
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityAddTraits(.isButton)
        .solidSheet(item: $route) { r in
            switch r {
            case .list:
                TalkListSheet(item: item, conversation: conversation) { t in
                    route = .thread(botId: t.botId, botName: t.botName)
                }
            case .thread(let id, let name):
                TalkThreadSheet(conversation: conversation, asker: bot, botId: id, botName: name)
            }
        }
    }

    private func summary(talks: [TalkItem], others: [Other], live: Bool) -> String {
        if talks.count == 1, let t = talks.first, let o = others.first {
            var parts = [live ? "Asking \(o.name)" : Self.lines(t, o.name).title]
            if !live, let a = t.answer {
                let took = a.createdAt.timeIntervalSince(t.ask.createdAt)
                if took >= 0 { parts.append(WorkSummary.span(took)) }
            }
            return parts.joined(separator: " · ")
        }
        let names = others.map(\.name)
        let who = names.count <= 2 ? names.joined(separator: " and ") : "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) more"
        return "\(live ? "Working with" : "Worked with") \(who)"
    }

    /// The row's two lines: who, and what about.
    static func lines(_ item: TalkItem, _ name: String) -> (title: String, detail: String) {
        let task = item.ask.action["text"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = item.ask.ok == false || item.answer?.ok == false
        let label = item.ask.action["label"].string
        switch item.kind {
        case "ask_bot" where failed: return ("Couldn’t reach \(name)", (item.answer ?? item.ask).error)
        case "ask_bot" where item.answer != nil: return ("\(name) answered", task)
        case "ask_bot": return ("Asked \(name)", task)
        case "message_bot" where failed: return ("Couldn’t message \(name)", item.ask.error)
        case "message_bot" where item.ask.action["handoff"].bool: return ("Handed off to \(name)", task)
        case "message_bot": return ("Messaged \(name)", task)
        case "create_bot" where failed: return ("Couldn’t make \(name)", item.ask.error)
        case "create_bot" where !item.ask.action["project"].string.isEmpty: return ("Hired \(name) into “\(item.ask.action["project"].string)”", label)
        case "create_bot": return ("Made a helper: \(name)", label)
        default: return ("\(name) answered", preview(item.ask.content))
        }
    }
}

/// What a talks line opens: the list of its turns, or the thread with one bot.
enum TalkRoute: Identifiable, Hashable {
    case list
    case thread(botId: String, botName: String)
    var id: String {
        switch self {
        case .list: "list"
        case .thread(let id, let name): "thread:\(id):\(name)"
        }
    }
}

/// Small faces overlapping, as a group's avatars: up to three, then "+2".
private struct TalkFaces: View {
    var bots: [Bot?]
    var working: Bool
    private let size: CGFloat = 22
    private let step: CGFloat = 14

    var body: some View {
        let shown = Array(bots.prefix(3))
        let more = bots.count - shown.count
        ZStack(alignment: .leading) {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, b in
                // A ring in the page's colour, so overlapping faces stay apart.
                TalkFace(bot: b, size: size - 2, working: working)
                    .padding(1)
                    .background(Palette.bg, in: .circle)
                    .offset(x: CGFloat(i) * step)
            }
            if more > 0 {
                Text("+\(more)").font(.system(size: 9.5)).foregroundStyle(Palette.textDim)
                    .frame(width: size, height: size)
                    .background(Palette.raised, in: .circle)
                    .overlay(Circle().strokeBorder(Palette.bg))
                    .offset(x: CGFloat(shown.count) * step)
            }
        }
        .frame(width: size + step * CGFloat(max(shown.count - 1, 0)) + (more > 0 ? step + 4 : 0), height: size, alignment: .leading)
    }
}

/// Another bot's face, small: its moving head when the roster knows it, a plain robot
/// otherwise.
struct TalkFace: View {
    var id: String
    var appearance: JSON
    var known = true
    var working = false
    var size: CGFloat = 28

    init(id: String, appearance: JSON, working: Bool = false, size: CGFloat = 28) {
        self.id = id
        self.appearance = appearance
        self.working = working
        self.size = size
    }

    init(bot: Bot?, size: CGFloat, working: Bool = false) {
        id = bot?.id ?? ""
        appearance = bot?.appearance ?? [:]
        known = bot != nil
        self.working = working
        self.size = size
    }

    var body: some View {
        if known {
            BotAvatar(botId: id, appearance: appearance, mood: working ? "thinking" : "idle", size: size, working: working)
        } else {
            Icon(.smartToyOutlined, size: size * 0.52).foregroundStyle(Palette.textDim)
                .frame(width: size, height: size)
                .background(Palette.raised, in: .circle)
        }
    }
}

/// Several turns with bots, one row each; a row opens that turn.
struct TalkListSheet: View {
    @Environment(Session.self) private var session
    var item: TalksItem
    var conversation: Conversation
    var onOpen: (TalkItem) -> Void

    var body: some View {
        let talks = conversation.items.compactMap { i -> TalksItem? in
            if case .talks(let t) = i, t.id == item.id { return t }
            return nil
        }.first?.talks ?? item.talks
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(talks.count) turns with other agents")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Palette.text)
                    .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 8)
                ForEach(talks) { t in
                    let other = Roster.shared.find(id: t.botId, name: t.botName, api: session.api)
                    let name = other?.name ?? (t.botName.isEmpty ? "a helper" : t.botName)
                    let lines = TalksRow.lines(t, name)
                    Button {
                        Haptic.tap()
                        onOpen(t)
                    } label: {
                        HStack(spacing: 16) {
                            TalkFace(bot: other, size: 34, working: t.open && conversation.working)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lines.title).font(.system(size: 16)).foregroundStyle(Palette.text).lineLimit(1)
                                if !lines.detail.isEmpty {
                                    Text(lines.detail).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Icon(.chevronRightRounded).foregroundStyle(Palette.textFaint)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 8)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// One line of a thread between two bots.
private struct TalkSaid: Identifiable {
    let id: String
    /// Said by the bot whose conversation this is, not the other one.
    var mine: Bool
    var text: String
    var at: Date
    /// Why it reached out, from its own reasoning: behind a "Why?".
    var why = ""
    /// A line in place of a message: "Couldn't reach Assistant", "Made Assistant".
    var note = ""
}

/// Everything this bot and another said to each other, as a chat between the two: the
/// other bot on the left under its face, this one on the right, the newest at the foot,
/// and over it where things stand — waiting, answered, handed over.
struct TalkThreadSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    var conversation: Conversation
    var asker: Bot
    var botId: String
    var botName: String
    @State private var chat: Bot?

    var body: some View {
        let other = Roster.shared.find(id: botId, name: botName, api: session.api)
        let name = other?.name ?? (botName.isEmpty ? "Helper" : botName)
        let id = other?.id ?? botId
        let said = Self.thread(conversation.messages, id: id, name: name)
        let waiting = conversation.items.flatMap { i -> [TalkItem] in
            if case .talks(let t) = i { return t.talks }
            return []
        }.last { $0.open && ($0.botId == id || $0.botName.lowercased() == name.lowercased()) }
        let live = waiting != nil && conversation.working
        let about = other.map { $0.label.isEmpty ? $0.description : $0.label } ?? ""

        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    TalkFace(bot: other, size: 52, working: live)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.system(size: 19, weight: .semibold)).tracking(-0.3).foregroundStyle(Palette.text)
                        if !about.isEmpty {
                            Text(about).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Button { dismiss() } label: {
                        Icon(.close, size: 20).foregroundStyle(Palette.textDim).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                .padding(.leading, 20).padding(.trailing, 12).padding(.top, 20).padding(.bottom, 6)
                TalkStatus(said: said, live: live, since: waiting?.ask.createdAt, name: name, asker: asker.name)
                    .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 10)
                Rectangle().fill(Palette.line).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(said.enumerated()), id: \.element.id) { i, s in
                            TalkBubble(said: s, first: i == 0 || said[i - 1].mine != s.mine,
                                       face: s.mine ? asker : other, known: s.mine || other != nil,
                                       name: s.mine ? asker.name : name)
                        }
                        if live {
                            HStack(spacing: 8) {
                                TalkFace(bot: other, size: 24, working: true)
                                ChatThinkingDots()
                            }
                            .padding(.top, 10).padding(.leading, 2)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
                }
                .defaultScrollAnchor(.bottom)
                if let other {
                    ChatPill(label: "Chat with \(name)", icon: .chatBubbleOutlineRounded, kind: .secondary) { chat = other }
                        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
                }
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(item: $chat) { ChatView(bot: $0) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// The thread with one bot, read out of the conversation. A bot is told apart by its
    /// id where the step has one — two bots can share a name — and by name otherwise.
    fileprivate static func thread(_ messages: [BotMessage], id: String, name: String) -> [TalkSaid] {
        let lower = name.trimmingCharacters(in: .whitespaces).lowercased()
        func isThem(_ otherId: String, _ otherName: String) -> Bool {
            !id.isEmpty && !otherId.isEmpty ? otherId == id : otherName.trimmingCharacters(in: .whitespaces).lowercased() == lower
        }
        func idOf(_ m: BotMessage) -> String {
            for k in ["helper_id", "recipient_id"] where !m.payload[k].string.isEmpty { return m.payload[k].string }
            return ""
        }
        var said: [TalkSaid] = []
        for m in messages {
            if m.role == "user" && !m.fromBotName.isEmpty {
                if isThem(m.fromBotId, m.fromBotName) { said.append(TalkSaid(id: m.id, mine: false, text: m.content, at: m.createdAt)) }
                continue
            }
            guard m.role == "activity", Item.talkActions.contains(m.actionType), isThem(idOf(m), m.action["bot"].string) else { continue }
            let text = m.action["text"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            switch m.actionType {
            case "ask_bot" where m.ok == false, "message_bot" where m.ok == false:
                said.append(TalkSaid(id: m.id, mine: true, text: "", at: m.createdAt, note: talkPlain(m.error)))
            case "ask_bot", "message_bot":
                said.append(TalkSaid(id: m.id, mine: true, text: text, at: m.createdAt, why: talkPlain(m.content),
                                     note: m.action["handoff"].bool ? "Handed the task over" : ""))
            case "bot_answer":
                said.append(TalkSaid(id: m.id, mine: false, text: m.content, at: m.createdAt))
            case "create_bot":
                said.append(TalkSaid(id: m.id, mine: true, text: "", at: m.createdAt, note: "Made \(name) a helper"))
            default: break
            }
        }
        return said
    }
}

/// A bot's reasoning, for a person: without the ids it uses to tell bots apart.
private func talkPlain(_ s: String) -> String {
    s.replacingOccurrences(of: "\\s*\\[[0-9a-f]{6,}\\]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
}

/// Where the thread stands, in a word and a sign: waiting, answered, handed over.
private struct TalkStatus: View {
    var said: [TalkSaid]
    var live: Bool
    var since: Date?
    var name: String
    var asker: String

    var body: some View {
        let last = said.last
        let lastAsk = said.lastIndex { $0.mine && !$0.text.isEmpty }
        let reply = lastAsk.flatMap { i in said[(i + 1)...].first { !$0.mine } }
        let answered = reply != nil
        let took = reply.flatMap { r in lastAsk.map { r.at.timeIntervalSince(said[$0].at) } }
        let (icon, text): (Ic, String) = {
            if live { return (.hourglassEmpty, "\(name) is working on it") }
            if let n = last?.note, !n.isEmpty, n != "Handed the task over", !answered { return (.errorOutline, n) }
            if answered { return (.checkCircleOutline, took.map { $0 < 0 ? "Replied" : "Replied in \(WorkSummary.span($0))" } ?? "Replied") }
            if last?.note == "Handed the task over" { return (.swapHoriz, "\(name) owns the task now") }
            if last?.mine == true { return (.sendOutlined, "Sent — the reply comes back to \(asker)") }
            return (.chatBubbleOutline, "No messages yet")
        }()
        HStack(spacing: 7) {
            Icon(icon, size: 15).foregroundStyle(Palette.textDim)
            Text(text).font(.system(size: 13.5)).chatShimmer(live, color: Palette.textDim)
            if live, let since {
                Spacer(minLength: 0)
                Elapsed(since: since, size: 12.5)
            }
        }
    }
}

/// One message in the thread: a bubble on its sender's side, with the sender's face and
/// name over the first of a run, and the reason it was sent a tap away.
private struct TalkBubble: View {
    var said: TalkSaid
    var first: Bool
    var face: Bot?
    var known: Bool
    var name: String
    @State private var why = false

    var body: some View {
        let s = said
        let align: HorizontalAlignment = s.mine ? .trailing : .leading
        let frame: Alignment = s.mine ? .trailing : .leading
        if s.text.isEmpty {
            // A note, not a message: centred and quiet.
            Text(s.note).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
        } else {
            VStack(alignment: align, spacing: 5) {
                if first {
                    HStack(spacing: 6) {
                        TalkFace(bot: known ? face : nil, size: 20)
                        Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.textDim)
                        Text(s.at.formatted(date: .omitted, time: .shortened)).font(.system(size: 12)).foregroundStyle(Palette.textFaint)
                    }
                }
                SwiftUI.Group {
                    if s.mine {
                        Text(s.text).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Palette.text).textSelection(.enabled)
                    } else {
                        ChatText(s.text)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(s.mine ? Palette.bubble : Palette.surface, in: .rect(cornerRadius: 18))
                .overlay { if !s.mine { RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.line) } }
                .padding(s.mine ? .leading : .trailing, 60)
                .fixedSize(horizontal: false, vertical: true)
                if !s.note.isEmpty || !s.why.isEmpty {
                    HStack(spacing: 10) {
                        if !s.note.isEmpty { Text(s.note).font(.system(size: 12)).foregroundStyle(Palette.textFaint) }
                        if !s.why.isEmpty {
                            Button {
                                Haptic.tap()
                                withAnimation(.smooth(duration: 0.25)) { why.toggle() }
                            } label: {
                                Text(why ? "Hide why" : "Why?").font(.system(size: 12)).foregroundStyle(Palette.textDim)
                                    .underline(color: Palette.textFaint).padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if why {
                    Text(s.why).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Palette.textFaint)
                        .multilineTextAlignment(s.mine ? .trailing : .leading)
                        .padding(.bottom, 4)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: frame)
            .padding(.top, first ? 14 : 4)
        }
    }
}
