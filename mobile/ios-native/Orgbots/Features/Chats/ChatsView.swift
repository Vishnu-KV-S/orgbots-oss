import SwiftUI

/// The rules the Chats and Agents tabs read the same way as the web (`ui/features/bots/
/// lib/chats.ts`): which line a chat shows, which chats come first, how long something has
/// been going, and what counts as a problem for the Agents tab.
enum ChatLines {
    enum Tone { case ask, live, wait, stopped, plain }

    struct Line {
        var text: String
        var tone: Tone
        /// The stopped turn, when the line offers to resume it.
        var stopped: InboxItem?
    }

    /// Inbox kinds that are a chat waiting on its person.
    static let asksPerson: Set<String> = ["approval", "sign_in", "question", "stopped"]
    /// Inbox kinds the Agents tab lists as a problem to deal with there.
    static let attention: Set<String> = ["request", "stopped", "budget", "allowance"]
    /// Inbox kinds about a task: the Agents tab only links to the task on its board.
    static let task: Set<String> = ["blocked", "overdue", "review"]

    /// The Agents tab's badge: the problems its "Needs attention" lists.
    static func attentionCount(_ items: [InboxItem]) -> Int {
        items.filter { attention.contains($0.kind) || task.contains($0.kind) }.count
    }

    static func waiting(_ bot: Bot, _ items: [InboxItem]) -> [InboxItem] {
        items.filter { $0.botId == bot.id && asksPerson.contains($0.kind) }
    }

    /// The one line under a chat's name, the first that applies: it needs your OK, it asked
    /// you something, it works for another agent, your message waits, it stopped — or else
    /// its last message.
    static func line(_ bot: Bot, items: [InboxItem], requests: [AgentRequest], now: Date = .now) -> Line {
        let mine = waiting(bot, items)
        if mine.contains(where: { $0.kind == "approval" || $0.kind == "sign_in" }) {
            return Line(text: "Needs your OK…", tone: .ask)
        }
        if let q = mine.first(where: { $0.kind == "question" }) {
            let said = preview(q.detail)
            return Line(text: said.isEmpty ? "Asked you…" : "Asked you: \(said)", tone: .ask)
        }
        if bot.working, let who = bot.workingFor {
            let job = requests.first { $0.toBotId == bot.id && $0.state == "working" }
            return Line(text: "Working for \(who)\(job.map { " · \(since($0.updatedAt, now: now))" } ?? "")", tone: .live)
        }
        if bot.queued > 0, let last = bot.lastMessage, last.role == "user", last.fromBotId.isEmpty, last.fromBotName.isEmpty {
            return Line(text: "Your message is queued", tone: .wait)
        }
        if let stopped = mine.first(where: { $0.kind == "stopped" }) {
            return Line(text: "Stopped · Resume", tone: .stopped, stopped: stopped)
        }
        guard let last = bot.lastMessage else {
            return Line(text: bot.label.isEmpty ? (bot.description.isEmpty ? "Say hello" : bot.description) : bot.label, tone: .plain)
        }
        if last.role == "approval" { return Line(text: "Waiting for approval", tone: .plain) }
        let who = last.role == "user" ? (last.fromBotName.isEmpty ? "You: " : "\(last.fromBotName): ") : ""
        return Line(text: who + preview(last.content), tone: .plain)
    }

    /// How long since, short: "now", "2m", "1h 5m".
    static func since(_ date: Date, now: Date = .now) -> String {
        let m = Int(max(0, now.timeIntervalSince(date)) / 60)
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    /// What an agent is doing now, in a few words.
    static func doingNow(_ bot: Bot, now: Date = .now) -> String {
        if bot.needsAttention { return "Needs you" }
        if bot.working, let who = bot.workingFor { return "Working for \(who)" }
        if bot.working { return "Working" }
        if bot.queued > 0 { return "\(bot.queued) waiting for it" }
        if let at = bot.nextCheckAt { return "Checks back at \(at.formatted(date: .omitted, time: .shortened))" }
        guard let last = bot.lastMessage?.createdAt else { return "Idle" }
        let ago = since(last, now: now)
        return ago == "now" ? "Idle · active just now" : "Idle · last active \(ago) ago"
    }
}

/// A chat in the list: an agent or a group.
enum ChatEntry: Identifiable, Hashable {
    case bot(Bot)
    case group(ChatGroup)
    var id: String {
        switch self {
        case .bot(let b): "b:\(b.id)"
        case .group(let g): "g:\(g.id)"
        }
    }
    var at: Date {
        switch self {
        case .bot(let b): b.lastActive
        case .group(let g): g.lastActive
        }
    }
    var name: String {
        switch self {
        case .bot(let b): b.name
        case .group(let g): g.name
        }
    }
    var pinned: Bool { if case .bot(let b) = self { return b.pinned }; return false }
}

/// The Chats tab, laid out like a messaging app: "Needs you" at the top when something
/// waits, a search over chats and messages, filters (All, Unread, Needs you, Groups), then
/// one list — the main agent pinned first, then every other agent and group, the newest
/// message first. Swipe a row to mark it read or unread, pin it, archive or delete it;
/// hold it for everything; select several to do it to them all. Archived chats have a
/// list of their own.
struct ChatsView: View {
    @Environment(Session.self) private var session
    @Environment(ShellState.self) private var shell
    @Environment(\.openDrawer) private var openDrawer
    @State private var bots: [Bot]?
    @State private var groups: [ChatGroup] = []
    @State private var inbox: [InboxItem] = []
    @State private var requests: [AgentRequest] = []
    @State private var muted: Set<String> = []
    @State private var projects: [Project] = []
    /// The folded sections (a project's agents, the helpers) open now, kept across launches.
    @AppStorage("chats.openSections") private var openSections = ""
    @State private var error: String?
    @State private var query = ""
    @State private var found: SearchResult?
    @State private var filter = 0
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var showInbox = false
    @State private var newBot = false
    @State private var newGroup = false
    @State private var editGroup: ChatGroup?
    @State private var openBot: Bot?
    @State private var openGroup: ChatGroup?
    @State private var openInfo: Bot?
    @State private var showArchived = false
    @State private var confirm: Confirm?
    @State private var under = false
    /// The one live 3D layer the list's heads are drawn by.
    @State private var heads = HeadStage()

    /// Something to delete, asked about first: none of it can be undone.
    enum Confirm: Identifiable {
        case deleteOptions(Bot)
        case deleteChat(Bot)
        case clearChats(Bot)
        case deleteAgent(Bot)
        case deleteGroup(ChatGroup)
        case bulk([ChatEntry])
        var id: String {
            switch self {
            case .deleteOptions(let b): "o\(b.id)"
            case .deleteChat(let b): "c\(b.id)"
            case .clearChats(let b): "a\(b.id)"
            case .deleteAgent(let b): "d\(b.id)"
            case .deleteGroup(let g): "g\(g.id)"
            case .bulk(let e): "b\(e.map(\.id).joined())"
            }
        }
    }

    private static let filters = ["All", "Unread", "Needs you", "Groups"]

    /// What waits on the person in their chats; the Control center's problems have its badge.
    private var needsCount: Int { inbox.filter { ChatLines.asksPerson.contains($0.kind) }.count }

    private var archived: [Bot] { (bots ?? []).filter(\.hidden) }

    private func waiting(_ b: Bot) -> Int { ChatLines.waiting(b, inbox).count }

    private var entries: [ChatEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = (bots ?? []).filter { b in
            q.isEmpty ? !b.hidden : (b.name.lowercased().contains(q) || b.label.lowercased().contains(q))
        }.filter { b in
            switch filter {
            case 1: b.unread || waiting(b) > 0
            case 2: waiting(b) > 0 || b.needsAttention
            case 3: false
            default: true
            }
        }
        let shownGroups = groups.filter { g in
            q.isEmpty || g.name.lowercased().contains(q) || g.members.contains { $0.name.lowercased().contains(q) }
        }.filter { g in
            switch filter {
            case 1: g.unread
            case 2: false
            default: true
            }
        }
        let order: (ChatEntry, ChatEntry) -> Bool = { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return a.at > b.at
        }
        let isMain = { (b: Bot) in b.isMain && b.parentBotId == nil }
        let mains = shown.filter(isMain).map(ChatEntry.bot).sorted(by: order)
        let rest = (shown.filter { !isMain($0) }.map(ChatEntry.bot) + shownGroups.map(ChatEntry.group)).sorted(by: order)
        return mains + rest
    }

    var body: some View {
        list
            .scrollContentBackground(.hidden)
            .background(Palette.bg.ignoresSafeArea())
            .softEdges(bottom: 0)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { _, now in
                withAnimation(.easeOut(duration: 0.15)) { under = now }
            }
            .refreshable { await load() }
            .scrollDismissesKeyboard(.interactively)
            .toolbarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { selectionBar } }
            .environment(\.headStage, heads)
            .overlay { LiveHeadsLayer(stage: heads).ignoresSafeArea() }
            .onChange(of: query) { heads.hush() }
            .onChange(of: filter) { heads.hush() }
            .onChange(of: selecting) { _, on in
                shell.covering = max(0, shell.covering + (on ? 1 : -1))
                if !on { selected = [] }
            }
            .onDisappear { if selecting { selecting = false } }
            .task {
                // Only the page in view polls; leaving it cancels this.
                var n = 0
                while !Task.isCancelled {
                    await load()
                    if n % 8 == 0, let m = try? await session.api.mutedAgents() { muted = m }
                    n += 1
                    try? await Task.sleep(for: .seconds(4))
                }
            }
            .task(id: query) {
                // Messages too, after a pause in typing.
                let q = query.trimmingCharacters(in: .whitespaces)
                guard q.count >= 2 else { found = nil; return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                if let result = try? await session.api.search(q), !Task.isCancelled { withAnimation(.smooth) { found = result } }
            }
            .navigationDestination(item: $openBot) { ChatView(bot: $0) }
            .navigationDestination(item: $openGroup) { GroupChatView(group: $0, bots: bots ?? []) }
            .navigationDestination(item: $openInfo) { BotDetailsView(bot: $0) }
            .navigationDestination(isPresented: $showArchived) {
                ArchivedChatsView(bots: archived, inbox: inbox, requests: requests,
                                  onOpen: { open($0) }, onUnarchive: { setHidden($0, false) })
            }
            .solidSheet(isPresented: $showInbox, onDismiss: { Task { await load() } }) {
                NavigationStack { InboxView() }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .solidSheet(isPresented: $newBot) {
                NewBotView(level: "main") { b in
                    newBot = false
                    Task { await load(); openBot = b }
                }
            }
            .solidSheet(isPresented: $newGroup) {
                NavigationStack {
                    NewGroupView(bots: bots ?? []) { g in
                        newGroup = false
                        Task { await load(); openGroup = g }
                    }
                }
            }
            .solidSheet(item: $editGroup) { g in
                NavigationStack {
                    NewGroupView(bots: bots ?? [], group: g) { _ in
                        editGroup = nil
                        Task { await load() }
                    }
                }
            }
            .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                titleVisibility: .visible, presenting: confirm) { c in
                confirmButtons(c)
            } message: { c in
                Text(confirmMessage(c))
            }
    }

    // MARK: the page

    private var list: some View {
        List {
            SwiftUI.Group {
                Text("Chats")
                    .font(.system(size: 30, weight: .semibold)).tracking(-0.6)
                    .foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 22).padding(.top, 4)
                VStack(spacing: 12) {
                    if needsCount > 0 && query.isEmpty && !selecting { needsStrip }
                    GlassSearchField(prompt: "Search chats and messages", text: $query)
                    Segments(labels: Self.filters, selected: $filter,
                             dots: [false, (bots ?? []).contains { !$0.hidden && $0.unread } || groups.contains(where: \.unread), needsCount > 0, false])
                    if session.status == .offline {
                        Notice(text: "Can’t reach your server right now.")
                    } else if let error, bots != nil {
                        Notice(text: error)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)
            }
            .plainRow()

            if bots == nil {
                VStack {
                    if let error {
                        Notice(text: error)
                        PillButton(label: "Try again", kind: .secondary) { Task { await load() } }
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity).padding(.top, 80).padding(.horizontal, 16)
                .plainRow()
            } else {
                if filter == 0 && query.isEmpty && !archived.isEmpty && !selecting {
                    archivedRow.plainRow()
                }
                let shown = entries
                if shown.isEmpty {
                    Text(emptyText)
                        .font(.system(size: 16)).foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity).padding(.top, 48)
                        .plainRow()
                }
                let looks = Dictionary((bots ?? []).map { ($0.id, $0.appearance) }, uniquingKeysWith: { a, _ in a })
                let now = Date.now
                if filter == 0 && query.isEmpty {
                    sections(shown, looks: looks, now: now)
                } else {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, entry in
                        row(entry, index: i, looks: looks, now: now)
                    }
                }
                if let found, !found.messages.isEmpty, !selecting {
                    SectionLabel("Messages").plainRow()
                    ForEach(found.messages, id: \.message.id) { hit in messageRow(hit).plainRow() }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
    }

    // MARK: sections

    /// The home list in sections: the main agent always first, then group chats, your own
    /// agents, each project's agents folded under its name, and helpers folded away.
    @ViewBuilder private func sections(_ all: [ChatEntry], looks: [String: JSON], now: Date) -> some View {
        let isMain = { (b: Bot) in b.isMain && b.parentBotId == nil }
        let agents = all.compactMap { e -> Bot? in if case .bot(let b) = e { return b } else { return nil } }
        let mains = agents.filter(isMain)
        let groupRows = all.filter { if case .group = $0 { return true } else { return false } }
        let others = agents.filter { !isMain($0) }
        let own = others.filter { $0.projectId == nil && $0.parentBotId == nil }
        let helpers = others.filter { $0.projectId == nil && $0.parentBotId != nil }
        let inProjects = Dictionary(grouping: others.filter { $0.projectId != nil }, by: { $0.projectId! })
        let projectOrder = inProjects.keys.sorted { a, b in
            (inProjects[a]?.map(\.lastActive).max() ?? .distantPast) > (inProjects[b]?.map(\.lastActive).max() ?? .distantPast)
        }

        if !mains.isEmpty {
            SectionLabel(mains.count == 1 ? "Main agent" : "Main agents").plainRow()
            ForEach(Array(mains.enumerated()), id: \.element.id) { i, b in row(.bot(b), index: i, looks: looks, now: now) }
        }
        if !groupRows.isEmpty {
            SectionLabel("Groups").plainRow()
            ForEach(Array(groupRows.enumerated()), id: \.element.id) { i, e in row(e, index: i, looks: looks, now: now) }
        }
        if !own.isEmpty {
            SectionLabel("Agents").plainRow()
            ForEach(Array(own.enumerated()), id: \.element.id) { i, b in row(.bot(b), index: i, looks: looks, now: now) }
        }
        if !projectOrder.isEmpty {
            SectionLabel("Projects").plainRow()
            ForEach(projectOrder, id: \.self) { pid in
                let members = inProjects[pid] ?? []
                folder("p:\(pid)", title: projects.first { $0.id == pid }?.name ?? "Project", icon: .projects, members: members)
                if isOpen("p:\(pid)") {
                    ForEach(Array(members.enumerated()), id: \.element.id) { i, b in row(.bot(b), index: i + 1, looks: looks, now: now) }
                }
            }
        }
        if !helpers.isEmpty {
            folder("helpers", title: "Helpers", icon: .group, members: helpers)
            if isOpen("helpers") {
                ForEach(Array(helpers.enumerated()), id: \.element.id) { i, b in row(.bot(b), index: i + 1, looks: looks, now: now) }
            }
        }
    }

    private func isOpen(_ key: String) -> Bool { openSections.split(separator: ",").contains { $0 == key } }

    private func toggle(_ key: String) {
        var keys = Set(openSections.split(separator: ",").map(String.init))
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        withAnimation(.smooth) { openSections = keys.sorted().joined(separator: ",") }
    }

    /// A folded section's row: its name, how many agents, and what is going on in them.
    private func folder(_ key: String, title: String, icon: Ic, members: [Bot]) -> some View {
        let open = isOpen(key)
        return Button {
            Haptic.tap()
            toggle(key)
        } label: {
            HStack(spacing: 12) {
                Icon(icon, size: 22, weight: .regular).foregroundStyle(Palette.textDim)
                    .frame(width: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text("\(members.count) agent\(members.count == 1 ? "" : "s")").font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
                }
                Spacer(minLength: 8)
                if !open {
                    DrawerStatus(working: members.contains(where: \.working), unread: members.contains(where: \.unread),
                                 waiting: members.map(waiting).reduce(0, +))
                }
                Icon(.expandMore, size: 17, weight: .regular).foregroundStyle(Palette.textFaint)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .plainRow()
        .accessibilityHint(open ? "Folds its agents away" : "Shows its agents")
    }

    private var emptyText: String {
        if !query.isEmpty { return "No chats match “\(query)”." }
        switch filter {
        case 1: return "Nothing unread."
        case 2: return "Nothing needs you."
        case 3: return "No group chats yet."
        default: return "No chats yet."
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if selecting {
                Button("Done") { withAnimation(.smooth) { selecting = false } }
            } else {
                Button { openDrawer?() } label: { Icon(.menu) }
                    .accessibilityLabel("Menu")
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            Text(selecting ? "\(selected.count) selected" : "Chats").font(.system(size: 17, weight: .semibold)).tracking(-0.4).lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .opacity(under || selecting ? 1 : 0)
                .accessibilityHidden(!(under || selecting))
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !selecting {
                Button {
                    Haptic.tap()
                    withAnimation(.smooth) { selecting = true }
                } label: { Icon(.checkCircleOutline) }
                .accessibilityLabel("Select chats")
                Menu {
                    Button { newBot = true } label: { Label { Text("New main agent") } icon: { Icon(.bots) } }
                    if (bots ?? []).count >= 2 {
                        Button { newGroup = true } label: { Label { Text("New group chat") } icon: { Icon(.forumOutlined) } }
                    }
                } label: { Icon(.editSquare) }
                .accessibilityLabel("New chat")
            }
        }
    }

    /// "Needs you · N": only there when something waits. It opens the Inbox as a sheet.
    private var needsStrip: some View {
        Button {
            Haptic.tap()
            showInbox = true
        } label: {
            HStack(spacing: 12) {
                StatusDot(color: Palette.signal, pulsing: true)
                Text("Needs you · \(needsCount)").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer(minLength: 0)
                Icon(.chevronRightRounded, size: 18).foregroundStyle(Palette.textFaint)
            }
            .padding(.horizontal, 18).padding(.vertical, 13)
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityHint("Opens the Inbox")
    }

    /// "Archived · N", above the chats, as a messaging app keeps it.
    private var archivedRow: some View {
        Button {
            Haptic.tap()
            showArchived = true
        } label: {
            HStack(spacing: 12) {
                Icon(.archive, size: 22).foregroundStyle(Palette.textDim)
                    .frame(width: 56)
                Text("Archived").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
                Text("\(archived.count)").font(.system(size: 14)).foregroundStyle(Palette.textFaint)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: rows

    @ViewBuilder private func row(_ entry: ChatEntry, index i: Int, looks: [String: JSON], now: Date) -> some View {
        let picked = selected.contains(entry.id)
        HStack(spacing: 0) {
            if selecting {
                Icon(picked ? .checkBoxOn : .checkBox, size: 24, weight: picked ? .fill : .regular)
                    .foregroundStyle(picked ? Palette.accent : Palette.textFaint)
                    .padding(.leading, 16)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            switch entry {
            case .bot(let bot):
                ChatRow(bot: bot, line: ChatLines.line(bot, items: inbox, requests: requests, now: now), waiting: waiting(bot),
                        divider: i > 0, muted: muted.contains(bot.id))
            case .group(let g):
                GroupChatRow(group: g, looks: looks, divider: i > 0)
            }
        }
        .riseIn(i)
        .contentShape(.rect)
        .onTapGesture { tap(entry) }
        .plainRow()
        // All on the trailing side: a swipe right on the Chats page opens the drawer, so a
        // leading set would open under it at the same time.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { if !selecting { trailingSwipe(entry); leadingSwipe(entry) } }
        .contextMenu { if !selecting { menu(entry) } }
    }

    private func messageRow(_ hit: (botId: String, botName: String, message: BotMessage)) -> some View {
        Button {
            if let b = bots?.first(where: { $0.id == hit.botId }) { open(b) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(hit.botName).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Text(timeAgo(hit.message.createdAt)).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                }
                Text(highlighted(preview(hit.message.content))).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineLimit(2)
            }
            .padding(.horizontal, 22).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func highlighted(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty, let r = a.range(of: q, options: .caseInsensitive) {
            a[r].foregroundColor = Palette.text
            a[r].font = .system(size: 14, weight: .semibold)
        }
        return a
    }

    @ViewBuilder private func leadingSwipe(_ entry: ChatEntry) -> some View {
        switch entry {
        case .bot(let b):
            Button { setUnread(b, !b.unread) } label: {
                Label { Text(b.unread ? "Read" : "Unread") } icon: { Icon(b.unread ? .envelopeOpen : .envelopeUnread) }
            }
            .tint(.blue)
            Button { pin(b) } label: { Label { Text(b.pinned ? "Unpin" : "Pin") } icon: { Icon(b.pinned ? .pinSlash : .pushPin) } }
                .tint(.gray)
        case .group(let g):
            if g.unread {
                Button { markGroupRead(g) } label: { Label { Text("Read") } icon: { Icon(.envelopeOpen) } }
                    .tint(.blue)
            }
        }
    }

    @ViewBuilder private func trailingSwipe(_ entry: ChatEntry) -> some View {
        switch entry {
        case .bot(let b):
            Button { confirm = .deleteOptions(b) } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
                .tint(.red)
            Button { setHidden(b, true) } label: { Label { Text("Archive") } icon: { Icon(.archive) } }
                .tint(.indigo)
        case .group(let g):
            Button { confirm = .deleteGroup(g) } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
                .tint(.red)
            Button { editGroup = g } label: { Label { Text("Edit") } icon: { Icon(.editOutlined) } }
                .tint(.gray)
        }
    }

    @ViewBuilder private func menu(_ entry: ChatEntry) -> some View {
        switch entry {
        case .bot(let bot):
            let line = ChatLines.line(bot, items: inbox, requests: requests)
            if let stopped = line.stopped {
                Button { resume(stopped) } label: { Label { Text("Resume") } icon: { Icon(.playArrowRounded) } }
            }
            Button { pin(bot) } label: { Label { Text(bot.pinned ? "Unpin" : "Pin to top") } icon: { Icon(bot.pinned ? .pushPinOutlined : .pushPin) } }
            Button { setUnread(bot, !bot.unread) } label: {
                Label { Text(bot.unread ? "Mark as read" : "Mark as unread") } icon: { Icon(bot.unread ? .envelopeOpen : .envelopeUnread) }
            }
            Button { setMuted(bot, !muted.contains(bot.id)) } label: {
                Label { Text(muted.contains(bot.id) ? "Unmute" : "Mute") } icon: { Icon(muted.contains(bot.id) ? .bell : .bellSlash) }
            }
            Button { setHidden(bot, true) } label: { Label { Text("Archive") } icon: { Icon(.archive) } }
            Button { openInfo = bot } label: { Label { Text("Chat info") } icon: { Icon(.infoOutline) } }
            Divider()
            Button(role: .destructive) { confirm = .deleteChat(bot) } label: { Label { Text("Delete this chat") } icon: { Icon(.deleteOutline) } }
            Button(role: .destructive) { confirm = .clearChats(bot) } label: { Label { Text("Clear all chats") } icon: { Icon(.clearAll) } }
            Button(role: .destructive) { confirm = .deleteAgent(bot) } label: { Label { Text("Delete \(bot.name)") } icon: { Icon(.removeAgent) } }
        case .group(let g):
            if g.unread {
                Button { markGroupRead(g) } label: { Label { Text("Mark as read") } icon: { Icon(.envelopeOpen) } }
            }
            Button { editGroup = g } label: { Label { Text("Rename or edit group") } icon: { Icon(.editOutlined) } }
            Divider()
            Button(role: .destructive) { confirm = .deleteGroup(g) } label: { Label { Text("Delete group") } icon: { Icon(.deleteOutline) } }
        }
    }

    // MARK: selecting

    private var selectionBar: some View {
        let picked = entries.filter { selected.contains($0.id) }
        let pickedBots = picked.compactMap { if case .bot(let b) = $0 { return b } else { return nil } }
        let allPinned = !pickedBots.isEmpty && pickedBots.allSatisfy(\.pinned)
        return GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                barButton(allPinned ? "Unpin" : "Pin", allPinned ? .pinSlash : .pushPin, enabled: !pickedBots.isEmpty) {
                    for b in pickedBots where b.pinned == allPinned { pin(b, quiet: true) }
                    done("\(allPinned ? "Unpinned" : "Pinned") \(pickedBots.count)")
                }
                barButton("Read", .envelopeOpen, enabled: !picked.isEmpty) {
                    for e in picked {
                        switch e {
                        case .bot(let b) where b.unread: setUnread(b, false, quiet: true)
                        case .group(let g) where g.unread: markGroupRead(g)
                        default: break
                        }
                    }
                    done("Marked as read")
                }
                barButton("Archive", .archive, enabled: !pickedBots.isEmpty) {
                    for b in pickedBots { setHidden(b, true, quiet: true) }
                    done("Archived \(pickedBots.count)")
                }
                barButton("Delete", .deleteOutline, enabled: !picked.isEmpty, danger: true) { confirm = .bulk(picked) }
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
    }

    private func barButton(_ label: String, _ icon: Ic, enabled: Bool, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            VStack(spacing: 3) {
                Icon(icon, size: 21)
                Text(label).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(danger ? Palette.danger : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18, style: .continuous))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func done(_ said: String) {
        session.say(said)
        withAnimation(.smooth) { selecting = false }
    }

    // MARK: deleting

    private var confirmTitle: String {
        switch confirm {
        case .deleteOptions(let b): "Delete what of \(b.name)?"
        case .deleteChat: "Delete this chat?"
        case .clearChats(let b): "Clear all chats with \(b.name)?"
        case .deleteAgent(let b): "Delete \(b.name)?"
        case .deleteGroup(let g): "Delete “\(g.name)”?"
        case .bulk(let e): "Delete \(e.count) chat\(e.count == 1 ? "" : "s")?"
        case nil: ""
        }
    }

    private func confirmMessage(_ c: Confirm) -> String {
        switch c {
        case .deleteOptions: "The chat open now, every chat with it, or the agent itself. None of these can be undone."
        case .deleteChat(let b): "The chat \(b.name) has open with you now and everything said in it. What it learned stays in its memory. This can’t be undone."
        case .clearChats(let b): "Every chat with \(b.name) and everything said in them. A chat it is working in is kept. This can’t be undone."
        case .deleteAgent: "Its chats, memory and routines go with it. Helpers move up a level. This can’t be undone."
        case .deleteGroup: "The group and its messages. Its agents and their own chats stay. This can’t be undone."
        case .bulk: "For an agent, every chat with it (a chat it is working in is kept); the agent stays. A group is deleted with its messages. This can’t be undone."
        }
    }

    @ViewBuilder private func confirmButtons(_ c: Confirm) -> some View {
        switch c {
        case .deleteOptions(let b):
            Button("Delete this chat", role: .destructive) { deleteChat(b) }
            Button("Clear all chats", role: .destructive) { clearChats(b) }
            Button("Delete \(b.name)", role: .destructive) { deleteAgent(b) }
        case .deleteChat(let b):
            Button("Delete chat", role: .destructive) { deleteChat(b) }
        case .clearChats(let b):
            Button("Clear all chats", role: .destructive) { clearChats(b) }
        case .deleteAgent(let b):
            Button("Delete \(b.name)", role: .destructive) { deleteAgent(b) }
        case .deleteGroup(let g):
            Button("Delete group", role: .destructive) { deleteGroup(g) }
        case .bulk(let e):
            Button("Delete", role: .destructive) { deleteBulk(e) }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func deleteChat(_ b: Bot) {
        Task {
            await attempt(session, "Couldn’t delete the chat") {
                guard let current = try await session.api.conversations(b.id).chats.first(where: \.current) else { return }
                try await session.api.deleteConversation(b.id, current.id)
                NotificationCenter.default.post(name: .chatsChanged, object: b.id)
                Haptic.success()
                session.say("Chat deleted")
                await load()
            }
        }
    }

    private func clearChats(_ b: Bot) {
        Task {
            await attempt(session, "Couldn’t clear the chats") {
                let (deleted, kept) = try await session.api.deleteConversations(b.id)
                NotificationCenter.default.post(name: .chatsChanged, object: b.id)
                Haptic.success()
                session.say(kept != nil ? "Deleted \(deleted). The chat \(b.name) is working in is kept." : "Deleted \(deleted) chat\(deleted == 1 ? "" : "s")")
                await load()
            }
        }
    }

    private func deleteAgent(_ b: Bot) {
        Task {
            await attempt(session, "Couldn’t delete \(b.name)") {
                try await session.api.deleteBot(b.id)
                Haptic.success()
                withAnimation(.smooth) { bots?.removeAll { $0.id == b.id } }
                session.say("\(b.name) deleted")
                await load()
            }
        }
    }

    private func deleteGroup(_ g: ChatGroup) {
        Task {
            await attempt(session, "Couldn’t delete the group") {
                try await session.api.deleteGroup(g.id)
                Haptic.success()
                withAnimation(.smooth) { groups.removeAll { $0.id == g.id } }
                session.say("“\(g.name)” deleted")
                await load()
            }
        }
    }

    private func deleteBulk(_ picked: [ChatEntry]) {
        Task {
            var failed = 0
            for e in picked {
                do {
                    switch e {
                    case .bot(let b): _ = try await session.api.deleteConversations(b.id)
                    case .group(let g): try await session.api.deleteGroup(g.id)
                    }
                } catch {
                    failed += 1
                }
            }
            NotificationCenter.default.post(name: .chatsChanged, object: nil)
            if failed == 0 { Haptic.success() }
            done(failed == 0 ? "Deleted" : "Deleted all but \(failed)")
            await load()
        }
    }

    // MARK: actions with undo

    private func tap(_ entry: ChatEntry) {
        if selecting {
            Haptic.tap()
            if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
            return
        }
        switch entry {
        case .bot(let b): open(b)
        case .group(let g):
            Haptic.tap()
            openGroup = g
        }
    }

    private func open(_ bot: Bot) {
        Haptic.tap()
        // The drawer lists the chats of the main agent last opened.
        if bot.isMain && bot.parentBotId == nil { shell.mainShown = bot.id; session.setMainAgent(bot.id) }
        openBot = bot
    }

    private func change(_ b: Bot, _ edit: (inout Bot) -> Void) {
        if let i = bots?.firstIndex(where: { $0.id == b.id }) { withAnimation(.smooth) { edit(&bots![i]) } }
    }

    private func pin(_ b: Bot, quiet: Bool = false) {
        Haptic.tap()
        let on = !b.pinned
        change(b) { $0.pinned = on }
        Task {
            await attempt(session, "Couldn’t change") { try await session.api.updateBot(b.id, ["pinned": .bool(on)]) }
        }
        if !quiet {
            session.say(on ? "Pinned \(b.name)" : "Unpinned \(b.name)", action: .init(label: "Undo") { pin(Bot.with(b) { $0.pinned = on }, quiet: true) })
        }
    }

    private func setHidden(_ b: Bot, _ hidden: Bool, quiet: Bool = false) {
        Haptic.tap()
        change(b) { $0.hidden = hidden }
        Task {
            await attempt(session, "Couldn’t change") { try await session.api.updateBot(b.id, ["hidden": .bool(hidden)]) }
        }
        if !quiet {
            session.say(hidden ? "Archived \(b.name)" : "\(b.name) is back in Chats",
                        action: .init(label: "Undo") { setHidden(b, !hidden, quiet: true) })
        }
    }

    private func setUnread(_ b: Bot, _ unread: Bool, quiet: Bool = false) {
        Haptic.tap()
        change(b) { $0.unread = unread }
        Task {
            await attempt(session, "Couldn’t change") { try await session.api.setUnread(b.id, unread) }
        }
        if !quiet {
            session.say(unread ? "Marked as unread" : "Marked as read", action: .init(label: "Undo") { setUnread(b, !unread, quiet: true) })
        }
    }

    private func setMuted(_ b: Bot, _ on: Bool, quiet: Bool = false) {
        Haptic.tap()
        withAnimation(.smooth) { if on { muted.insert(b.id) } else { muted.remove(b.id) } }
        Task {
            await attempt(session, "Couldn’t change") { try await session.api.setMuted(b.id, on) }
        }
        if !quiet {
            session.say(on ? "Muted \(b.name) on this phone" : "Unmuted \(b.name)", action: .init(label: "Undo") { setMuted(b, !on, quiet: true) })
        }
    }

    private func markGroupRead(_ g: ChatGroup) {
        if let i = groups.firstIndex(where: { $0.id == g.id }) { withAnimation(.smooth) { groups[i].unread = false } }
        Task { await attempt(session, "Couldn’t change") { try await session.api.markGroupRead(g.id) } }
    }

    private func resume(_ item: InboxItem) {
        Task {
            await attempt(session, "Couldn’t carry on") {
                try await session.api.actOnInbox(item.id, action: item.actions.contains("continue") ? "continue" : "retry")
                Haptic.success()
                await load()
            }
        }
    }

    // MARK: loading

    private func load() async {
        let api = session.api
        async let b = api.listBots(level: "all")
        async let g = api.listGroups()
        async let i = api.inbox()
        async let r = api.listRequests()
        do {
            let found = try await b
            withAnimation(.smooth) { bots = found }
            error = nil
            keepMainAgent(found)
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        if let g = try? await g { withAnimation(.smooth) { groups = g } }
        if let i = try? await i { inbox = i }
        if let r = try? await r { requests = r }
        // Project names for the sections: again only when an agent is in one not known yet.
        let known = Set(projects.map(\.id))
        if (bots ?? []).contains(where: { $0.projectId.map { !known.contains($0) } ?? false }),
           let p = try? await api.listProjects() { projects = p }
    }

    /// The main agent the drawer lists chats for: the one picked last (kept across
    /// launches), while it still exists; else the first. A deleted one is let go.
    private func keepMainAgent(_ found: [Bot]) {
        let mains = Set(found.filter { $0.isMain && $0.parentBotId == nil }.map(\.id))
        if let picked = session.mainAgent, !mains.contains(picked) { session.setMainAgent(nil) }
        if let shown = shell.mainShown, mains.contains(shown) { return }
        let next = session.mainAgent ?? found.first { $0.isMain && $0.parentBotId == nil }?.id
        if shell.mainShown != next { shell.mainShown = next }
    }
}

extension Bot {
    /// A copy with one thing changed.
    static func with(_ b: Bot, _ edit: (inout Bot) -> Void) -> Bot {
        var copy = b
        edit(&copy)
        return copy
    }
}

extension View {
    /// A list row drawn edge to edge with nothing of the list's own: no inset, separator
    /// or background (the rows draw their own hairlines).
    func plainRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// The archived chats: agents put away from the list. Tap one to open it; swipe or hold
/// to bring it back. A new message doesn't bring it back on its own.
struct ArchivedChatsView: View {
    var bots: [Bot]
    var inbox: [InboxItem]
    var requests: [AgentRequest]
    var onOpen: (Bot) -> Void
    var onUnarchive: (Bot) -> Void
    @State private var gone: Set<String> = []
    @State private var heads = HeadStage()

    var body: some View {
        let shown = bots.filter { !gone.contains($0.id) }.sorted { $0.lastActive > $1.lastActive }
        List {
            Text("Swipe or hold a chat to bring it back.")
                .font(.system(size: 14)).foregroundStyle(Palette.textDim)
                .padding(.horizontal, 22).padding(.vertical, 8)
                .plainRow()
            if shown.isEmpty {
                Text("Nothing archived.").font(.system(size: 16)).foregroundStyle(Palette.textFaint)
                    .frame(maxWidth: .infinity).padding(.top, 48)
                    .plainRow()
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                ChatRow(bot: b, line: ChatLines.line(b, items: inbox, requests: requests), waiting: ChatLines.waiting(b, inbox).count, divider: i > 0)
                    .onTapGesture { onOpen(b) }
                    .plainRow()
                    .swipeActions(edge: .trailing) {
                        Button { unarchive(b) } label: { Label { Text("Unarchive") } icon: { Icon(.unarchive) } }
                            .tint(.indigo)
                    }
                    .contextMenu {
                        Button { unarchive(b) } label: { Label { Text("Unarchive") } icon: { Icon(.unarchive) } }
                    }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .background(Palette.bg.ignoresSafeArea())
        .navigationTitle("Archived")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.headStage, heads)
        .overlay { LiveHeadsLayer(stage: heads).ignoresSafeArea() }
    }

    private func unarchive(_ b: Bot) {
        withAnimation(.smooth) { _ = gone.insert(b.id) }
        onUnarchive(b)
    }
}

/// One agent's chat in the list: its face, name and time; its one line; and how many
/// things wait on you in it (or a dot when it is only unread).
struct ChatRow: View {
    var bot: Bot
    var line: ChatLines.Line
    var waiting: Int
    var divider = false
    /// Its pushes are muted on this phone.
    var muted = false

    var body: some View {
        let ask = line.tone == .ask
        RowFrame(divider: divider) {
            HStack(spacing: 12) {
                LiveHead(botId: bot.id, appearance: bot.appearance, mood: Look.mood(of: bot), size: 56, working: bot.working)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(bot.name).font(.system(size: 16, weight: bot.unread || waiting > 0 ? .bold : .semibold))
                            .foregroundStyle(Palette.text).lineLimit(1)
                        if bot.pinned { Icon(.pushPin, size: 13).foregroundStyle(Palette.textFaint) }
                        if muted { Icon(.bellSlash, size: 13).foregroundStyle(Palette.textFaint) }
                        Spacer(minLength: 6)
                        if let last = bot.lastMessage { Text(timeAgo(last.createdAt)).font(.system(size: 13)).foregroundStyle(Palette.textFaint) }
                    }
                    HStack(spacing: 6) {
                        Text(line.text)
                            .font(.system(size: 14, weight: ask ? .semibold : .regular))
                            .foregroundStyle(ask || bot.unread ? Palette.text : Palette.textDim)
                            .lineLimit(1)
                            .chatShimmer(line.tone == .live)
                        Spacer(minLength: 0)
                        if waiting > 0 {
                            Text("\(waiting)").font(.system(size: 13, weight: .heavy)).foregroundStyle(Palette.onAccent)
                                .padding(.horizontal, waiting > 9 ? 5 : 0)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(Palette.accent, in: .capsule)
                        } else if bot.unread {
                            Circle().fill(Palette.accent).frame(width: 9, height: 9)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(waiting > 0 ? "\(waiting) waiting on you" : "")
    }
}
