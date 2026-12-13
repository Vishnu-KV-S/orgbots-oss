import SwiftUI

/// The brief's fields, in order, and what they are called.
let botBriefFields: [(key: String, name: String)] = [
    ("mission", "Mission"),
    ("duties", "Responsibilities"),
    ("boundaries", "Boundaries"),
    ("style", "Working style"),
    ("escalation", "When to ask"),
    ("notes", "Standing notes"),
]

/// Fields kept as a list of lines.
private let botBriefLists: Set<String> = ["duties", "boundaries"]

/// The bot's primary instruction. It reads this before every step and it outranks
/// everything else you tell it. The bot itself, and the bot that created it, may revise
/// it as the job changes; every revision — theirs or yours — is listed with who made it
/// and why, and can be restored.
struct BotBriefView: View {
    @Environment(Session.self) private var session
    @State private var bot: Bot
    @State private var text: [String: String]
    @State private var revisions: [BriefRevision]?
    @State private var busy = false
    @State private var error: String?
    @State private var restoring: BriefRevision?

    init(bot: Bot) {
        _bot = State(initialValue: bot)
        _text = State(initialValue: Self.texts(bot.brief))
    }

    /// Lines are edited as text so a new, still-empty line survives typing; blank lines
    /// are dropped when it saves.
    private static func value(_ brief: JSON, _ field: String) -> String {
        let v = brief[field]
        if case .array = v { return v.strings.joined(separator: "\n") }
        return v.string
    }

    private static func texts(_ brief: JSON) -> [String: String] {
        Dictionary(uniqueKeysWithValues: botBriefFields.map { ($0.key, value(brief, $0.key)) })
    }

    private var form: JSON {
        var out: Json = [:]
        for f in botBriefFields.map(\.key) {
            let t = text[f] ?? ""
            if botBriefLists.contains(f) {
                out[f] = JSON(t.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            } else {
                out[f] = .string(t.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return .object(out)
    }

    private var dirty: Bool {
        let now = form
        return botBriefFields.contains { Self.value(now, $0.key) != Self.value(bot.brief, $0.key).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var body: some View {
        BotDetailsPage("Brief") {
            Text("\(bot.name) reads this before every step, and it outranks everything else you tell it.\(bot.briefLocked ? "" : " It can revise it as the job changes; every change is kept below.")")
                .font(.system(size: 14.5)).lineSpacing(4)
                .foregroundStyle(Palette.textDim)
            field("mission", "e.g. Keep my travel organised: find, compare and hold bookings.")
            field("duties", "e.g. Find flights and hotels", lines: 3)
            field("boundaries", "e.g. Never pay for anything without asking me", lines: 3)
            field("style", "e.g. Short answers, lead with the result")
            field("escalation", "e.g. Before spending over $100")
            field("notes", "", lines: 3)
            BotDetailsRowGroup {
                BotDetailsSwitchRow(
                    title: "Only I can change this brief", detail: "The agent is refused if it tries to revise it.",
                    isOn: Binding(get: { bot.briefLocked }, set: { lock($0) }), disabled: busy
                )
            }
            .padding(.top, 14)
            if let error {
                BotDetailsNotice(error).padding(.top, 16)
            }
            BotDetailsPill(label: "Save brief", busy: busy, enabled: dirty) { Task { await save() } }
                .padding(.top, error == nil ? 16 : 12)
            BotDetailsLabel("History")
            if let revisions {
                if revisions.isEmpty {
                    Text("No changes yet.").font(.system(size: 14.5)).foregroundStyle(Palette.textFaint)
                } else {
                    BotDetailsRowGroup(inset: 16) {
                        ForEach(Array(revisions.enumerated()), id: \.element.id) { i, r in
                            revisionRow(r, current: i == 0)
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(16)
            }
        }
        .task { await loadRevisions() }
        .sensoryFeedback(.success, trigger: revisions?.first?.rev)
        .confirmationDialog("Restore revision \(restoring?.rev ?? 0)?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), titleVisibility: .visible) {
            Button("Restore") { if let r = restoring { restore(r) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It becomes the brief again, as a new revision. Nothing is lost.")
        }
    }

    @ViewBuilder private func field(_ key: String, _ hint: String, lines: Int = 2) -> some View {
        let name = botBriefFields.first { $0.key == key }?.name ?? key
        BotDetailsLabel(botBriefLists.contains(key) ? "\(name) · one per line" : name)
        TextField(name, text: Binding(get: { text[key] ?? "" }, set: { text[key] = $0 }), prompt: botDetailsHint(hint), axis: .vertical)
            .lineLimit(lines...10)
            .lineSpacing(4)
            .botDetailsField()
    }

    private func revisionRow(_ r: BriefRevision, current: Bool) -> some View {
        let detail = [
            r.changed.isEmpty ? nil : "Changed " + r.changed.map { c in (botBriefFields.first { $0.key == c }?.name ?? c).lowercased() }.joined(separator: ", "),
            r.reason.isEmpty ? nil : "“\(r.reason)”",
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(editor(r)) · \(timeAgo(r.createdAt))").font(.system(size: 15)).foregroundStyle(Palette.text).lineLimit(2)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The newest is what the brief is now.
            if current {
                Text("Current").font(.system(size: 13)).foregroundStyle(Palette.textFaint)
            } else {
                Button("Restore") {
                    Haptic.tap()
                    restoring = r
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.text)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(busy)
            }
        }
        .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 10)
        .frame(minHeight: 56)
    }

    private func editor(_ r: BriefRevision) -> String {
        switch r.editorKind {
        case "person": r.editorName.isEmpty ? "You" : r.editorName
        case "self": "\(r.editorName.isEmpty ? "The agent" : r.editorName) (itself)"
        default: "\(r.editorName.isEmpty ? "Its parent agent" : r.editorName) (parent)"
        }
    }

    // MARK: actions

    private func loadRevisions() async {
        do {
            revisions = try await session.api.listRevisions(bot.id)
        } catch is CancellationError {} catch {
            revisions = []
        }
    }

    private func fill(_ b: Bot) {
        bot = b
        text = Self.texts(b.brief)
    }

    private func run(_ action: () async throws -> Void) async {
        busy = true
        error = nil
        do { try await action() } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        busy = false
    }

    private func save() async {
        await run {
            try await session.api.updateBot(bot.id, ["brief": form])
            fill(try await session.api.getBot(bot.id))
            await loadRevisions()
            session.say("Brief saved")
        }
    }

    private func lock(_ locked: Bool) {
        bot.briefLocked = locked
        Task {
            await run {
                try await session.api.updateBot(bot.id, ["brief_locked": .bool(locked)])
                bot = try await session.api.getBot(bot.id)
            }
            if error != nil, let b = try? await session.api.getBot(bot.id) { bot = b }
        }
    }

    private func restore(_ r: BriefRevision) {
        Task {
            await run {
                fill(try await session.api.restoreRevision(bot.id, rev: r.rev))
                await loadRevisions()
            }
        }
    }
}
