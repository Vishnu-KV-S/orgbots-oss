import SwiftUI

/// One item of a conversation as it is drawn: your message in a bubble, the bot's reply
/// full width as Claude's read, a run of steps, a turn with other bots, an approval or a
/// sign-in, an error, a system line.
struct ItemRow: View {
    var item: Item
    var bot: Bot
    var conversation: Conversation
    var live: Bool

    var body: some View {
        switch item {
        case .work(let w): WorkBlockView(item: w, live: live, botId: bot.id)
        case .talks(let t): TalksRow(item: t, bot: bot, conversation: conversation)
        case .message(let m): MessageRow(message: m, bot: bot, conversation: conversation)
        }
    }
}

struct MessageRow: View {
    /// The message whose question card is up (its lines are on the card, not here).
    @Environment(\.askingId) private var askingId
    /// Answer a message's questions (nil where nobody can answer: a read-only chat).
    @Environment(\.answerAsk) private var answerAsk
    /// What the person sent after a message, oldest first.
    @Environment(\.askReplies) private var askReplies

    /// A reply's own words, without the question lines the runtime appends for anywhere
    /// that shows only the text — the question card asks them here.
    static func intro(_ m: BotMessage, asking: String?) -> String {
        guard m.id == asking, m.payload["kind"].string == "ask_user" else { return m.content }
        let asked = Set(m.payload["questions"].array.map { "- \($0["question"].string)" })
        guard !asked.isEmpty else { return m.content }
        return m.content.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !asked.contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Environment(Session.self) private var session
    var message: BotMessage
    var bot: Bot
    var conversation: Conversation
    @State private var reactions: [String]?
    @State private var thread = false

    private static let quickReactions = ["👍", "👎", "❤️", "🎉"]

    var body: some View {
        let m = message
        switch m.role {
        case "user" where !m.fromBotName.isEmpty:
            fromBot(m)
        case "user":
            userBubble(m)
        case "bot":
            VStack(alignment: .leading, spacing: 8) {
                botReply(m)
                // Out of steps, or stopped making progress: Continue with one press.
                ResumeButton(botId: bot.id, message: m) { conversation.poke() }
            }
        case "approval":
            ApprovalCard(botId: bot.id, message: m, live: conversation.pending.contains(m.pendingId), onDecided: conversation.poke)
        case "credentials":
            CredentialCard(botId: bot.id, botName: bot.name, message: m, live: conversation.asking.contains(m.credentialRequestId), onDone: conversation.poke)
        case "error":
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Icon(.errorOutline, size: 19).foregroundStyle(Palette.text)
                    Text(m.content).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // A stopped turn carries on with one press (F1).
                ResumeButton(botId: bot.id, message: m) { conversation.poke() }
                    .padding(.leading, 29)
            }
            .padding(12)
            .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
            .overlay(RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.lineStrong))
        default:
            if m.content.isEmpty {
                EmptyView()
            } else if m.payload["voice_call"].isObject {
                // A voice chat ended: its turns are the messages above; this frames them.
                HStack(spacing: 8) {
                    Icon(.graphicEq, size: 17)
                    Text(m.content).font(.system(size: 13.5))
                }
                .foregroundStyle(Palette.textDim)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Palette.surface, in: .capsule)
                .overlay(Capsule().strokeBorder(Palette.line))
                .frame(maxWidth: .infinity)
            } else {
                Text(m.content).font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                    .multilineTextAlignment(.center).padding(.horizontal, 24).frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: yours

    private func userBubble(_ m: BotMessage) -> some View {
        // Who sent it is not shown: in your chat it is you, and the name the server
        // gives is often an email address.
        let label: String? = !m.routine.isEmpty ? "Routine · \(m.routine)"
            : m.payload["voice"].bool ? "Said in a voice chat" : nil
        return VStack(alignment: .trailing, spacing: 6) {
            if let label { Text(label).font(.system(size: 11.5)).foregroundStyle(Palette.textFaint).padding(.trailing, 8) }
            if !m.attachments.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(m.attachments) { a in
                        HStack(spacing: 6) {
                            Icon(a.isImage ? .imageOutlined : .descriptionOutlined, size: 15).foregroundStyle(Palette.textDim)
                            Text(a.name).font(.system(size: 13)).foregroundStyle(Palette.text).lineLimit(1)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: 220)
                        .background(Palette.bubble, in: .rect(cornerRadius: Radii.md))
                    }
                }
            }
            if !m.content.isEmpty {
                Text(m.content)
                    .font(.system(size: 17)).lineSpacing(3).foregroundStyle(Palette.text)
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(Palette.bubble, in: .rect(cornerRadius: 22))
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: 22))
                    .contextMenu { menu(m) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 56)
    }

    /// Hold a message: react, or copy its text (Flutter's long-press sheet).
    @ViewBuilder private func menu(_ m: BotMessage) -> some View {
        ControlGroup {
            ForEach(Self.quickReactions, id: \.self) { e in
                Button(e) { react(m, e) }.accessibilityLabel("React \(e)")
            }
        }
        Button { UIPasteboard.general.string = m.content } label: {
            Label { Text("Copy text") } icon: { Icon(.copyRounded) }
        }
    }

    // MARK: the bot's

    private func botReply(_ m: BotMessage) -> some View {
        let shown = reactions ?? m.reactions
        return VStack(alignment: .leading, spacing: 10) {
            // Full-width text with no name over it, as Claude's replies read: the header
            // already says who is talking.
            ChatText(Self.intro(m, asking: askingId))
            if m.id != askingId, m.payload["kind"].string == "ask_user" {
                let qs = AskQuestion.list(m.payload["questions"])
                if !qs.isEmpty {
                    let given = AskQuestion.answers(qs, replies: askReplies?(m.id) ?? [])
                    AskHistory(questions: qs, answers: given,
                               onAnswer: answerAsk.map { f in { f(m, qs.indices.filter { given[$0] == nil }) } })
                }
            }
            if !m.attachments.isEmpty { ReplyFiles(botId: bot.id, files: m.attachments).padding(.top, 6) }
            if !m.screenshotId.isEmpty { ScreenshotThumb(botId: bot.id, screenshotId: m.screenshotId) }
            if !shown.isEmpty {
                HStack(spacing: 6) {
                    ForEach(shown, id: \.self) { e in
                        Button { react(m, e) } label: {
                            Text(e).padding(.horizontal, 10).padding(.vertical, 4).background(Palette.raised, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove reaction \(e)")
                    }
                }
            }
            // The reply's own toolbar, under it, as in a chat app.
            // Small faint icons, the first under the text's left edge, as Claude's are.
            HStack(spacing: 0) {
                ChatCopyButton(text: m.content, size: 18, frame: CGSize(width: 30, height: 36))
                toolButton(shown.contains("👍") ? .thumbUpAltRounded : .thumbUpAltOutlined, "Good response") { react(m, "👍") }
                toolButton(shown.contains("👎") ? .thumbDownAltRounded : .thumbDownAltOutlined, "Bad response") { react(m, "👎") }
            }
            .offset(x: -6)
            .padding(.top, 2)
        }
        .contentShape(.rect)
        .contextMenu { menu(m) }
    }

    private func toolButton(_ icon: Ic, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            Icon(icon, size: 18).foregroundStyle(Palette.textFaint).frame(width: 30, height: 36).contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.85))
        .accessibilityLabel(label)
    }

    private func react(_ m: BotMessage, _ emoji: String) {
        let current = reactions ?? m.reactions
        let on = !current.contains(emoji)
        reactions = on ? current + [emoji] : current.filter { $0 != emoji }
        Haptic.tap()
        Task {
            do {
                reactions = try await session.api.react(botId: bot.id, messageId: m.id, emoji: emoji, on: on)
            } catch {
                // A reaction that did not save just does not show.
                reactions = current
            }
        }
    }

    // MARK: another bot's

    /// A message another bot sent this one — a question, a task handed over, or its
    /// answer — on the bots' side, under that bot's small face and name. Tapped, the
    /// whole conversation between the two bots opens.
    private func fromBot(_ m: BotMessage) -> some View {
        let other = Roster.shared.find(id: m.fromBotId, name: m.fromBotName, api: session.api)
        let what = m.payload["handoff"].bool ? "handed this over" : (m.payload["in_reply_to"].isNull ? "wrote" : "replied")
        return TapButton {
            Haptic.tap()
            thread = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TalkFace(bot: other, size: 22)
                    (Text(other?.name ?? m.fromBotName).fontWeight(.semibold).foregroundStyle(Palette.textDim)
                        + Text(" \(what)").foregroundStyle(Palette.textFaint))
                        .font(.system(size: 13.5)).lineLimit(1)
                    Icon(.chevronRightRounded, size: 17).foregroundStyle(Palette.textFaint)
                }
                ChatText(m.content).padding(.leading, 30).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .solidSheet(isPresented: $thread) {
            TalkThreadSheet(conversation: conversation, asker: bot, botId: m.fromBotId, botName: m.fromBotName)
        }
    }
}

/// Lays children out in rows, wrapping, right-aligned (attachments over your message).
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(Subviews.Element, CGSize)]] = [[]]
        var x: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > bounds.width { rows.append([]); x = 0 }
            rows[rows.count - 1].append((s, size))
            x += size.width + spacing
        }
        var y = bounds.minY
        for row in rows {
            let total = row.map(\.1.width).reduce(0, +) + spacing * CGFloat(max(0, row.count - 1))
            var cx = bounds.maxX - total
            let height = row.map(\.1.height).max() ?? 0
            for (s, size) in row {
                s.place(at: CGPoint(x: cx, y: y), proposal: ProposedViewSize(size))
                cx += size.width + spacing
            }
            y += height + spacing
        }
    }
}


private struct AskingIdKey: EnvironmentKey { static let defaultValue: String? = nil }

private struct AnswerAskKey: EnvironmentKey { static let defaultValue: ((BotMessage, [Int]) -> Void)? = nil }
private struct AskRepliesKey: EnvironmentKey { static let defaultValue: ((String) -> [String])? = nil }

extension EnvironmentValues {
    /// Answer a message's questions still open (by their places).
    var answerAsk: ((BotMessage, [Int]) -> Void)? {
        get { self[AnswerAskKey.self] }
        set { self[AnswerAskKey.self] = newValue }
    }
    var askReplies: ((String) -> [String])? {
        get { self[AskRepliesKey.self] }
        set { self[AskRepliesKey.self] = newValue }
    }

    /// The id of the bot message whose questions the chat's card is asking right now.
    var askingId: String? {
        get { self[AskingIdKey.self] }
        set { self[AskingIdKey.self] = newValue }
    }
}
