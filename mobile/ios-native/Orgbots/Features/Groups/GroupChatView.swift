import Observation
import SwiftUI
import UIKit

/// The reactions a message can take, as on the web.
let groupChatReactions = ["👍", "👎", "❤️", "🎉", "✅", "👀", "😂", "🙏"]

/// A group's transcript, polled with a cursor like a bot's (`Conversation`): fast while
/// any member works, slow otherwise. The view runs `run()` only while the app is active,
/// so a pocketed phone does not keep polling.
@Observable
final class GroupChatConversation {
    let api: API
    let groupId: String

    private(set) var messages: [GroupMessage] = []
    private(set) var working: Set<String> = []
    private(set) var loaded = false
    private(set) var error: String?

    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var poked = false

    init(api: API, groupId: String) {
        self.api = api
        self.groupId = groupId
    }

    /// Messages in the main conversation, not in a thread.
    var main: [GroupMessage] { messages.filter { $0.threadRoot == nil } }

    func replies(_ root: String) -> [GroupMessage] { messages.filter { $0.threadRoot == root } }

    /// Poll until cancelled.
    func run() async {
        while !Task.isCancelled {
            let next = await tick()
            // Sleep in short steps so a poke (after sending) fetches at once.
            var slept: Duration = .zero
            poked = false
            while slept < next, !poked, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                slept += .milliseconds(100)
            }
        }
    }

    /// Fetch now, outside the timer.
    func poke() { poked = true }

    private func tick() async -> Duration {
        do {
            let page = try await api.groupMessages(groupId, after: cursor)
            if let last = page.messages.last {
                cursor = last.seq
                let seen = Set(messages.map(\.id))
                messages.append(contentsOf: page.messages.filter { !seen.contains($0.id) })
            }
            working = page.working
            error = nil
            loaded = true
            return working.isEmpty ? .seconds(3) : .milliseconds(1200)
        } catch is CancellationError {
            return .seconds(3)
        } catch {
            if (error as? URLError)?.code == .cancelled { return .seconds(3) }
            self.error = error.localizedDescription
            return .seconds(3)
        }
    }
}

/// A group chat: the person and two to six bots. `@Name` gives a bot the request,
/// `@everyone` gives it to all of them, and a message naming nobody goes to the lead.
/// The members' heads sit in the header and think while they work; replies hang off a
/// message in a thread.
struct GroupChatView: View {
    let group: ChatGroup
    /// Every bot, for the members' looks and to open one's own chat.
    var bots: [Bot] = []

    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var current: ChatGroup
    @State private var convo: GroupChatConversation?
    @State private var reacted: [String: [String]] = [:]
    @State private var seen = -1
    @State private var sendError: String?
    @State private var thread: GroupMessage?
    @State private var showMembers = false
    @State private var openChat: Bot?
    @State private var editingMembers = false
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismissGroup
    @Environment(ShellState.self) private var shell: ShellState?
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var reactionTick = 0
    /// The height of the composer floating over the conversation's foot.
    @State private var foot: CGFloat = 80

    init(group: ChatGroup, bots: [Bot] = []) {
        self.group = group
        self.bots = bots
        _current = State(initialValue: group)
    }

    private func botFor(_ id: String, _ name: String) -> Bot {
        bots.first { $0.id == id } ?? Bot(["id": .string(id), "name": .string(name)])
    }

    private var working: Set<String> { convo?.working ?? [] }

    private var workingNames: [String] { current.members.filter { working.contains($0.id) }.map(\.name) }

    private var status: String {
        let names = workingNames
        if names.isEmpty { return "\(current.members.count) agents" }
        if names.count == 1 { return "\(names[0]) is working…" }
        return "\(names.count) are working…"
    }

    var body: some View {
        content
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .pageBackground()
            .onAppear { shell?.openChat = "g:\(current.id)" }
            .navigationTitle(current.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { header }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showMembers = true } label: { Icon(.groupOutlined) }
                        .accessibilityLabel("Members")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                footer.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foot = $0 }
            }
            .task(id: scenePhase == .active) {
                let c = convo ?? GroupChatConversation(api: session.api, groupId: group.id)
                if convo == nil { convo = c }
                guard scenePhase == .active else { return }
                await c.run()
            }
            .onChange(of: convo?.messages.count ?? -1) { _, count in
                guard let convo, convo.loaded, count != seen else { return }
                seen = count
                Task { try? await session.api.markGroupRead(current.id) }
            }
            .onChange(of: convo?.loaded ?? false) { _, loaded in
                guard loaded, let convo, convo.messages.count != seen else { return }
                seen = convo.messages.count
                Task { try? await session.api.markGroupRead(current.id) }
            }
            .solidSheet(item: $thread) { root in
                GroupChatThreadSheet(
                    root: root, members: current.members, convo: convo, sendError: $sendError,
                    row: { m in row(m, inThread: true) },
                    onSend: { text in await post(text, threadRoot: root.id) }
                )
            }
            .solidSheet(isPresented: $showMembers) { membersSheet }
            .navigationDestination(item: $openChat) { ChatView(bot: $0) }
            .navigationDestination(isPresented: $editingMembers) {
                NewGroupView(bots: bots, group: current, closable: false) { saved in
                    current = saved
                    editingMembers = false
                }
            }
            .sensoryFeedback(.selection, trigger: reactionTick)
    }

    // MARK: header

    private var header: some View {
        Button {
            Haptic.tap()
            showMembers = true
        } label: {
            HStack(spacing: 8) {
                // The members' heads, overlapping, each thinking while it works.
                let heads = Array(current.members.prefix(3))
                ZStack(alignment: .leading) {
                    ForEach(Array(heads.enumerated()), id: \.element.id) { i, m in
                        BotAvatar(
                            botId: m.id, appearance: botFor(m.id, m.name).appearance,
                            mood: working.contains(m.id) ? "thinking" : "idle", size: 36
                        )
                        .offset(x: CGFloat(i) * 22)
                    }
                }
                .frame(width: 36 + CGFloat(max(heads.count - 1, 0)) * 22, height: 40, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Text(current.name).font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text(status).font(.system(size: 12)).lineLimit(1).chatShimmer(!workingNames.isEmpty)
                }
            }
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Members of \(current.name)")
        .accessibilityValue(status)
        .accessibilityAddTraits(.isButton)
    }

    // MARK: the conversation

    @ViewBuilder private var content: some View {
        if let convo, convo.loaded {
            let items = convo.main
            if items.isEmpty {
                ScrollView {
                    Text("Ask the whole group, or name who owns it: @\(current.members.first?.name ?? "Name"), @everyone. A message that names nobody goes to the lead.")
                        .font(.system(size: 15.5))
                        .lineSpacing(5)
                        .foregroundStyle(Palette.textDim)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32).padding(.vertical, 48)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(TapGesture().onEnded { hideKeyboard() })
                .softEdges(top: 54, bottom: foot)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(items) { m in
                            row(m, inThread: false).id(m.id)
                        }
                        if !workingNames.isEmpty {
                            ChatThinkingRow(label: status)
                                .transition(.offset(y: 10).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .animation(.smooth, value: items.count)
                    .animation(.smooth, value: workingNames)
                }
                .scrollPosition($position)
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(TapGesture().onEnded { hideKeyboard() })
                .softEdges(top: 54, bottom: foot)
            }
        } else if let error = convo?.error {
            ChatNotice(error).padding(24).frame(maxHeight: .infinity)
        } else {
            LoadingState()
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let sendError {
                Button { withAnimation { self.sendError = nil } } label: { ChatNotice(sendError) }
                    .buttonStyle(.plain)
            }
            GroupChatComposer(members: current.members, hint: "Message · @ to name an agent") { text in
                await post(text, threadRoot: nil)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    @ViewBuilder private func row(_ m: GroupMessage, inThread: Bool) -> some View {
        let author = botFor(m.authorBotId ?? "", m.authorName)
        GroupChatMessageRow(
            message: m,
            reactions: reacted[m.id] ?? m.reactions,
            replyCount: inThread ? 0 : (convo?.replies(m.id).count ?? 0),
            author: author,
            authorWorking: working.contains(author.id),
            inThread: inThread,
            onReact: { emoji in Task { await react(m, emoji) } },
            onThread: { thread = m }
        )
    }

    // MARK: members

    private var membersSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(current.name).font(.system(size: 18, weight: .bold)).foregroundStyle(Palette.text).lineLimit(2)
                    .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
                ForEach(current.members) { m in
                    let busy = working.contains(m.id)
                    let line = [
                        m.id == current.leadBotId ? "Lead" : nil,
                        busy ? "Working…" : nil,
                        m.label.isEmpty ? nil : m.label,
                    ].compactMap { $0 }.joined(separator: " · ")
                    GroupChatSheetRow(title: m.name, subtitle: line) {
                        BotAvatar(botId: m.id, appearance: botFor(m.id, m.name).appearance,
                                  mood: busy ? "thinking" : "idle", size: 40, working: busy)
                    } trailing: {
                        Icon(.chevronRight).foregroundStyle(Palette.textFaint)
                    } action: {
                        showMembers = false
                        openChat = botFor(m.id, m.name)
                    }
                }
                GroupChatSheetRow(title: "Rename or edit members", subtitle: "Its name, its agents, and its lead") {
                    Icon(.groupAddOutlined).foregroundStyle(Palette.text).frame(width: 40, height: 40)
                } trailing: {
                    EmptyView()
                } action: {
                    showMembers = false
                    editingMembers = true
                }
                GroupChatSheetRow(title: "Delete group", subtitle: "Its messages go; its agents and their own chats stay") {
                    Icon(.deleteOutline).foregroundStyle(Palette.danger).frame(width: 40, height: 40)
                } trailing: {
                    EmptyView()
                } action: {
                    confirmDelete = true
                }
            }
            .padding(.bottom, 12)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("Delete “\(current.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) {
                Task {
                    await attempt(session, "Couldn’t delete the group") {
                        try await session.api.deleteGroup(current.id)
                        Haptic.success()
                        showMembers = false
                        session.say("“\(current.name)” deleted")
                        dismissGroup()
                    }
                }
            }
        } message: {
            Text("The group and its messages. This can’t be undone.")
        }
    }

    // MARK: actions

    private func post(_ text: String, threadRoot: String?) async -> Bool {
        sendError = nil
        do {
            try await session.api.postToGroup(current.id, text: text, threadRoot: threadRoot)
            convo?.poke()
            if threadRoot == nil { withAnimation(.smooth) { position.scrollTo(edge: .bottom) } }
            return true
        } catch {
            withAnimation { sendError = error.localizedDescription }
            return false
        }
    }

    private func react(_ m: GroupMessage, _ emoji: String) async {
        let mine = reacted[m.id] ?? m.reactions
        reactionTick += 1
        // A reaction that did not save just does not show.
        if let result = try? await session.api.reactInGroup(current.id, messageId: m.id, emoji: emoji, on: !mine.contains(emoji)) {
            withAnimation(.snappy) { reacted[m.id] = result }
        }
    }
}

/// A row of a sheet's list, as Flutter's `ListTile`: something to look at, a title and a
/// quieter line, and what is at its end.
private struct GroupChatSheetRow<Leading: View, Trailing: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 16) {
                leading()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16)).foregroundStyle(Palette.text).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 14)).foregroundStyle(Palette.textFaint).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing()
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// One message in a group: the person's in a bubble on the right, a bot's under its
/// head and name, the system's as a faint line in the middle.
struct GroupChatMessageRow: View {
    var message: GroupMessage
    var reactions: [String]
    var replyCount: Int
    var author: Bot
    var authorWorking: Bool
    var inThread: Bool
    var onReact: (String) -> Void
    var onThread: () -> Void

    var body: some View {
        switch message.authorKind {
        case "system":
            Text(message.content)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        case "person":
            VStack(alignment: .trailing, spacing: 0) {
                Text(message.content)
                    .font(.system(size: 16)).lineSpacing(4)
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Palette.bubble, in: .rect(cornerRadius: Radii.lg))
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: Radii.lg))
                    .contextMenu { menu }
                extras
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
        default:
            HStack(alignment: .top, spacing: 10) {
                BotAvatar(botId: author.id, appearance: author.appearance, mood: authorWorking ? "thinking" : "idle", size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(message.authorName).font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.text).lineLimit(1)
                            Text(timeAgo(message.createdAt)).font(.system(size: 12)).foregroundStyle(Palette.textFaint)
                        }
                        ChatText(message.content)
                    }
                    .contentShape(.rect)
                    .contextMenu { menu }
                    extras
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var extras: some View {
        if !reactions.isEmpty {
            HStack(spacing: 6) {
                ForEach(reactions, id: \.self) { e in
                    Button { onReact(e) } label: {
                        Text(e).font(.system(size: 15))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Palette.raised, in: .capsule)
                            .frame(minWidth: 48, minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove reaction \(e)")
                }
            }
        }
        if replyCount > 0 {
            Button(action: onThread) {
                HStack(spacing: 8) {
                    Icon(.forumOutlined, size: 16)
                    Text("\(replyCount) \(replyCount == 1 ? "reply" : "replies")").font(.system(size: 14, weight: .medium))
                }
                .foregroundStyle(Palette.textDim)
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var menu: some View {
        ControlGroup {
            ForEach(groupChatReactions.prefix(4), id: \.self) { e in
                Button(e) { onReact(e) }.accessibilityLabel("React \(e)")
            }
        }
        ControlGroup {
            ForEach(groupChatReactions.suffix(4), id: \.self) { e in
                Button(e) { onReact(e) }.accessibilityLabel("React \(e)")
            }
        }
        if !inThread {
            Button { onThread() } label: { Label { Text("Reply in thread") } icon: { Icon(.replyRounded) } }
        }
        Button { UIPasteboard.general.string = message.content } label: { Label { Text("Copy text") } icon: { Icon(.copyRounded) } }
    }
}

/// A thread: the message it hangs off, its replies, and a box to reply in.
struct GroupChatThreadSheet<Row: View>: View {
    var root: GroupMessage
    var members: [GroupMember]
    var convo: GroupChatConversation?
    @Binding var sendError: String?
    @ViewBuilder var row: (GroupMessage) -> Row
    var onSend: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let replies = convo?.replies(root.id) ?? []
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Icon(.replyRounded, size: 18).foregroundStyle(Palette.textFaint)
                Text("Thread").font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.text)
                Spacer()
                Button { dismiss() } label: {
                    Icon(.close, size: 20).foregroundStyle(Palette.textDim).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.leading, 20).padding(.trailing, 10).padding(.top, 14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(root)
                    Text(replies.isEmpty ? "No replies yet" : "\(replies.count) \(replies.count == 1 ? "reply" : "replies")")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textFaint)
                        .padding(.vertical, 10)
                    ForEach(replies) { r in
                        row(r).padding(.bottom, 14)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .animation(.smooth, value: replies.count)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if let sendError {
                        Button { self.sendError = nil } label: { ChatNotice(sendError) }.buttonStyle(.plain)
                    }
                    GroupChatComposer(members: members, hint: "Reply in thread", onSend: onSend)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .presentationDetents([.fraction(0.8), .large])
        .presentationDragIndicator(.visible)
    }
}

/// A message box that offers the members by name after an `@`.
struct GroupChatComposer: View {
    var members: [GroupMember]
    var hint: String
    /// True when it was sent, so the box can clear.
    var onSend: (String) async -> Bool

    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var busy = false
    @State private var sent = 0
    @FocusState private var focused: Bool

    /// The `@name` being typed before the caret: what follows the `@`, and where the `@` is.
    private var typing: (query: String, at: String.Index)? {
        var caret = text.endIndex
        if let selection, case .selection(let range) = selection.indices,
           range.lowerBound >= text.startIndex, range.lowerBound <= text.endIndex {
            caret = range.lowerBound
        }
        let before = text[..<caret]
        guard let at = before.lastIndex(of: "@") else { return nil }
        let query = before[before.index(after: at)...]
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        if at > before.startIndex, !before[before.index(before: at)].isWhitespace { return nil }
        return (String(query), at)
    }

    private var options: [String] {
        guard let t = typing else { return [] }
        let q = t.query.lowercased()
        return (members.map(\.name) + ["everyone"]).filter { $0.lowercased().hasPrefix(q) }
    }

    private func pick(_ name: String) {
        guard let t = typing else { return }
        let end = text.index(t.at, offsetBy: 1 + t.query.count, limitedBy: text.endIndex) ?? text.endIndex
        let before = String(text[..<t.at]) + "@\(name) "
        let after = String(text[end...])
        text = before + after
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: before.count))
        focused = true
    }

    private func send() async {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !busy else { return }
        Haptic.tap()
        busy = true
        let ok = await onSend(message)
        busy = false
        if ok {
            text = ""
            selection = nil
            sent += 1
        }
    }

    var body: some View { content.keepsKeyboard() }

    @ViewBuilder private var content: some View {
        VStack(spacing: 8) {
            let options = options
            if !options.isEmpty {
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(options, id: \.self) { name in
                                Button { pick(name) } label: {
                                    Text("@\(name)").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.text)
                                        .padding(.horizontal, 14).frame(minHeight: 40)
                                }
                                .buttonStyle(PressScale(scale: 0.95))
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .frame(minHeight: 48)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // A capsule of glass: the field, and the send button inside its end.
            HStack(alignment: .bottom, spacing: 0) {
                TextField(text: $text, selection: $selection, axis: .vertical) {
                    Text(hint).foregroundStyle(Palette.textFaint)
                }
                .lineLimit(1...6)
                .font(.system(size: 16)).lineSpacing(4)
                .foregroundStyle(Palette.text)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.send)
                .focused($focused)
                .padding(.leading, 15).padding(.trailing, 8)
                .padding(.vertical, 14)
                .frame(minHeight: 48)
                // Return sends and puts the keyboard away; long messages still wrap.
                .onChange(of: text) { old, new in
                    guard new.count == old.count + 1, new.hasSuffix("\n") else { return }
                    text = old
                    focused = false
                    Task { await send() }
                }
                Button {
                    Task { await send() }
                } label: {
                    ZStack {
                        Circle().fill(Palette.accent)
                        if busy {
                            ProgressView().tint(Palette.onAccent).controlSize(.small)
                        } else {
                            Icon(.arrowUpwardRounded).foregroundStyle(Palette.onAccent)
                        }
                    }
                    .frame(width: 48, height: 48)
                    .contentShape(.circle)
                }
                .buttonStyle(PressScale(scale: 0.88))
                .accessibilityLabel("Send")
            }
            .padding(3)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
        }
        .animation(.smooth(duration: 0.2), value: options)
        .sensoryFeedback(.success, trigger: sent)
    }
}

/// A line that glows softly while something works, as the Flutter app's `Shimmer`. The
/// content takes its colour from here.
struct GroupChatShimmer<Content: View>: View {
    var active: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        content().chatShimmer(active)
    }
}
