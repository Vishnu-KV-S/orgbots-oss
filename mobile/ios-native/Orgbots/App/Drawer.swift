import UserNotifications
import SwiftUI

/// Everything recent, under the page: where to go (Chats, the Control center, Projects,
/// Files, Calendar, Apps); what is pinned; every chat, newest first, agents and groups;
/// the shown main agent's earlier chats; and at the foot the account, a search over the
/// drawer, and New.
struct DrawerPanel: View {
    @Environment(Session.self) private var session
    @Environment(ShellState.self) private var shell
    var onMain: (Bot) -> Void
    var onBot: (Bot) -> Void
    var onGroup: (ChatGroup) -> Void
    var onChat: (String, String?) async -> Void
    var onTab: (AppTab) -> Void
    var onRoute: (ShellRoute) -> Void
    var onClose: () -> Void

    @State private var bots: [Bot] = []
    @State private var groups: [ChatGroup] = []
    @State private var pinnedProjects: [Project] = []
    @State private var chats: [ChatSummary] = []
    /// Whose earlier chats `chats` are.
    @State private var chatsOf: String?
    @State private var inbox: [InboxItem] = []
    @State private var pinnedOpen = true
    @State private var more = false
    @State private var query = ""
    @State private var newBot = false
    @State private var newProject = false
    @State private var newGroup = false

    private enum Entry: Identifiable {
        case bot(Bot), group(ChatGroup)
        var id: String { switch self { case .bot(let b): "b\(b.id)"; case .group(let g): "g\(g.id)" } }
        var name: String { switch self { case .bot(let b): b.name; case .group(let g): g.name } }
        var at: Date { switch self { case .bot(let b): b.lastActive; case .group(let g): g.lastActive } }
    }

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = bots.filter { !$0.hidden }
        let entries = (visible.map(Entry.bot) + groups.map(Entry.group))
            .filter { q.isEmpty || $0.name.lowercased().contains(q) }
            .sorted { $0.at > $1.at }
        let pinnedBots = visible.filter(\.pinned)
        let shown = more || !q.isEmpty ? entries : Array(entries.prefix(12))

        ZStack(alignment: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(ShellTabBarRows.rows, id: \.title) { row in
                        DrawerRow(title: row.title, icon: row.icon, selected: shell.tab == row.tab && shell.rooted) { onTab(row.tab) }
                    }
                    DrawerRow(title: "Calendar", icon: .calendar) { onRoute(.calendar) }
                    DrawerRow(title: "Apps", icon: .apps) { onRoute(.apps) }

                    if q.isEmpty && (!pinnedProjects.isEmpty || !pinnedBots.isEmpty) {
                        DrawerHeading("Pinned", open: pinnedOpen) { withAnimation(.smooth) { pinnedOpen.toggle() } }
                        if pinnedOpen {
                            ForEach(pinnedProjects) { p in DrawerRow(title: p.name, icon: .projects) { onRoute(.project(p)) } }
                            ForEach(pinnedBots) { b in
                                DrawerRow(title: b.name, icon: .chat, working: b.working, unread: b.unread, waiting: waiting(b),
                                          selected: shell.openChat == b.id) { open(b) }
                            }
                        }
                    }

                    DrawerHeading(q.isEmpty ? "Recents" : "Matching")
                    if shown.isEmpty {
                        Text(q.isEmpty ? "Nothing yet." : "Nothing matches “\(query)”.")
                            .font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                            .padding(.horizontal, 22).padding(.top, 6)
                    }
                    ForEach(shown) { e in
                        switch e {
                        case .bot(let b):
                            let selected = shell.openChat == b.id
                            DrawerRow(title: b.name, working: b.working, unread: b.unread, waiting: waiting(b), selected: selected) { open(b) }
                            // Only the chat open now shows its earlier chats, under it.
                            if selected && chatsOf == b.id && q.isEmpty { history(b) }
                        case .group(let g):
                            DrawerRow(title: g.name, working: g.working, unread: g.unread, selected: shell.openChat == "g:\(g.id)") { onGroup(g) }
                        }
                    }
                    if !more && q.isEmpty && entries.count > shown.count {
                        Button("Show more") { withAnimation(.smooth) { more = true } }
                            .font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                            .padding(.horizontal, 22).padding(.vertical, 10)
                    }
                }
                .padding(.top, 70)
                .padding(.bottom, 110)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollIndicators(.hidden)

            // The name and the close button stay put while the list scrolls under them.
            HStack {
                Text("Orgbots").font(.system(size: 26, weight: .semibold)).tracking(-0.4).foregroundStyle(Palette.text)
                Spacer()
                Button(action: onClose) { Icon(.close, size: 20, weight: .regular).frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Close")
            }
            .padding(.leading, 22).padding(.trailing, 14).padding(.top, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { foot }
        .background(Palette.drawer)
        .task { await load() }
        .onChange(of: shell.openChat) { Task { await load() } }
        // Fresh each time it opens, and the moment chats are deleted, made or reopened
        // elsewhere: never a chat that is gone.
        .onChange(of: ClipClock.shared.drawer) { _, out in if out { Task { await load() } } }
        .onReceive(NotificationCenter.default.publisher(for: .chatsChanged)) { _ in Task { await load() } }
        .solidSheet(isPresented: $newBot) {
            NewBotView(level: "main") { b in
                newBot = false
                onMain(b)
            }
        }
        .solidSheet(isPresented: $newProject) {
            EditProjectView { p in
                newProject = false
                onRoute(.project(p))
            }
        }
        .solidSheet(isPresented: $newGroup) {
            NavigationStack {
                NewGroupView(bots: bots) { g in newGroup = false; onGroup(g) }
            }
        }
    }

    /// The foot: the account, a search over the drawer, and a new conversation.
    private var foot: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    onClose()
                    shell.settings = true
                } label: {
                    SwiftUI.Group {
                        if let me = session.me {
                            Text(me.initial).font(.system(size: 17, weight: .semibold))
                        } else {
                            Icon(.settingsOutlined)
                        }
                    }
                    .foregroundStyle(Palette.text)
                    .frame(width: 46, height: 46)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Account")

                TextField("Search", text: $query)
                    .font(.system(size: 16))
                    .submitLabel(.search)
                    .padding(.horizontal, 20).padding(.vertical, 14)
                    .glassEffect(.regular, in: .capsule)

                Menu {
                    if shell.mainShown != nil {
                        Button { Task { await onChat(shell.mainShown!, nil) } } label: { Label { Text("New chat") } icon: { Icon(.newChat) } }
                    }
                    Button { newBot = true } label: { Label { Text("New main agent") } icon: { Icon(.bots) } }
                    Button { newProject = true } label: { Label { Text("New project") } icon: { Icon(.projects) } }
                    Button { newGroup = true } label: { Label { Text("New group chat") } icon: { Icon(.forumOutlined) } }
                } label: {
                    Icon(.newChat, size: 21, weight: .regular)
                        .foregroundStyle(Palette.onAccent)
                        .frame(width: 48, height: 48)
                        .background(Palette.accent, in: .circle)
                }
                .menuOrder(.fixed)
                .accessibilityLabel("New")
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 10)
    }

    /// How many things wait on the person in this agent's chat.
    private func waiting(_ b: Bot) -> Int { ChatLines.waiting(b, inbox).count }

    /// The open agent's earlier chats, tucked under its row: a new one first.
    @ViewBuilder private func history(_ b: Bot) -> some View {
        DrawerSubRow(title: "New chat", icon: .newChat) { Task { await onChat(b.id, nil) } }
        ForEach(chats.prefix(8)) { c in
            DrawerSubRow(title: c.title.isEmpty ? "Chat" : c.title, current: c.current) { Task { await onChat(b.id, c.id) } }
        }
    }

    /// A main agent becomes the one the drawer lists earlier chats for; any other opens.
    private func open(_ b: Bot) {
        if b.isMain && b.parentBotId == nil { onMain(b) } else { onBot(b) }
    }

    private func load() async {
        let api = session.api
        async let all = api.listBots(level: "all")
        async let g = api.listGroups()
        async let p = api.listProjects()
        bots = (try? await all) ?? bots
        groups = (try? await g) ?? groups
        // The app's badge: the agents waiting on the person, as the server counts it.
        try? await UNUserNotificationCenter.current().setBadgeCount(bots.filter(\.needsAttention).count)
        // The Lock Screen agrees: a "Needs you" for an agent that no longer waits (answered
        // on the web, say) goes, and each agent's face is there for the next one.
        if !bots.isEmpty {
            await LiveActivities.settle(waiting: Set(bots.filter(\.needsAttention).map(\.id)))
            LiveActivities.keepFaces(bots)
        }
        if let p = try? await p { pinnedProjects = p.filter(\.pinned) }
        if let i = try? await api.inbox() { inbox = i }
        // Earlier chats only for the agent whose chat is open.
        if let id = shell.openChat, !id.hasPrefix("g:"), let h = try? await api.conversations(id) {
            withAnimation(.smooth) { chats = h.chats; chatsOf = id }
        } else {
            chats = []
            chatsOf = nil
        }
    }
}

private enum ShellTabBarRows {
    static let rows: [(tab: AppTab, icon: Ic, title: String)] = [(.chat, .chat, "Chats"), (.agents, .settingsOutlined, "Control center"), (.projects, .projects, "Projects"), (.files, .files, "Files")]
}

private struct DrawerHeading: View {
    var text: String
    var open: Bool?
    var onTap: (() -> Void)?
    init(_ text: String, open: Bool? = nil, onTap: (() -> Void)? = nil) {
        self.text = text
        self.open = open
        self.onTap = onTap
    }

    var body: some View {
        Button { onTap?() } label: {
            HStack {
                Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textFaint)
                Spacer()
                if let open {
                    Icon(.expandLess, size: 17, weight: .regular).foregroundStyle(Palette.textFaint)
                        .rotationEffect(.degrees(open ? 0 : 180))
                }
            }
            .padding(.leading, 22).padding(.trailing, 22).padding(.top, 26).padding(.bottom, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
    }
}

/// One row: an optional icon, the name, and at its end what is going on — a thin spinner
/// while it works, a count of what waits on you, or a dot when it is only unread. The row
/// open now sits on a rounded wash, inset from the drawer's edges.
private struct DrawerRow: View {
    var title: String
    var icon: Ic?
    var working = false
    var unread = false
    var waiting = 0
    var selected = false
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 14) {
                if let icon { Icon(icon, size: 22, weight: .regular).foregroundStyle(Palette.text) }
                Text(title).font(.system(size: 17)).tracking(-0.3)
                    .foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 8)
                DrawerStatus(working: working, unread: unread, waiting: waiting)
            }
            .padding(.leading, 12).padding(.trailing, 14)
            .frame(minHeight: 46)
            .background {
                if selected { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.text.opacity(0.06)) }
            }
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(DrawerPress())
        .padding(.horizontal, 10)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// An earlier chat of the open agent, under its row.
private struct DrawerSubRow: View {
    var title: String
    var icon: Ic?
    var current = false
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 10) {
                if let icon { Icon(icon, size: 17, weight: .regular).foregroundStyle(Palette.textDim) }
                Text(title).font(.system(size: 15, weight: current ? .medium : .regular))
                    .foregroundStyle(current ? Palette.text : Palette.textDim).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 12).padding(.trailing, 14)
            .frame(minHeight: 38)
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(DrawerPress(radius: 12))
        .padding(.leading, 30).padding(.trailing, 10)
    }
}

/// What is going on in a chat: working, waiting on you, or unread.
struct DrawerStatus: View {
    var working: Bool
    var unread: Bool
    var waiting: Int

    var body: some View {
        if working {
            DrawerSpinner()
        } else if waiting > 0 {
            Text("\(waiting)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, waiting > 9 ? 5 : 0)
                .frame(minWidth: 20, minHeight: 20)
                .background(Palette.signal, in: .capsule)
                .accessibilityLabel("\(waiting) waiting on you")
        } else if unread {
            Circle().fill(Palette.signal).frame(width: 9, height: 9)
                .accessibilityLabel("Unread")
        }
    }
}

/// A thin arc turning, as a chat at work shows.
struct DrawerSpinner: View {
    @State private var turning = false
    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(Palette.textDim, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: 17, height: 17)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityLabel("Working")
    }
}

private struct DrawerPress: ButtonStyle {
    var radius: CGFloat = 14
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.text.opacity(configuration.isPressed ? 0.06 : 0))
        }
    }
}
