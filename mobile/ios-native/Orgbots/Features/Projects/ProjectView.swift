import SwiftUI
import QuickLook

/// Where a project's screen goes next.
enum ProjectsRoute: Hashable {
    case chat(Bot)
    case group(ChatGroup)
    case file(lead: Bot, file: TeamFile)
    case details(Bot)
    case roles
    case inbox, agentsAtWork, timeline, collab
    case calendar
    case sheets
}

enum ProjectsTab: String, CaseIterable, Identifiable {
    case chats = "Chats", tasks = "Tasks", files = "Files", team = "Team"
    var id: String { rawValue }
    var icon: Ic {
        switch self {
        case .chats: .chatBubbleOutline
        case .tasks: .assignmentOutlined
        case .files: .folderOutlined
        case .team: .groupOutlined
        }
    }
}

let projectsRoleWords = ["lead": "Lead", "member": "Member", "reviewer": "Reviewer"]
let projectsRoles = ["lead", "member", "reviewer"]

/// One project: its name in the header (tap it for what the project is, its
/// instructions and what the team knows), and Chats, Tasks, Files and Team as pages to
/// swipe between, chosen too from a glass bar floating at the foot.
struct ProjectView: View {
    let project: Project

    /// `startTab`: the page it opens on — Tasks, for a link to a task on its board.
    init(project: Project, startTab: ProjectsTab = .chats) {
        self.project = project
        _tab = State(initialValue: startTab)
    }

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var current: Project?
    @State private var bots: [Bot] = []
    @State private var groups: [ChatGroup] = []
    @State private var drives: [ProjectDrive]?
    @State private var knowledge: [TeamFact] = []
    @State private var tab: ProjectsTab = .chats
    @State private var error: String?
    @State private var route: ProjectsRoute?
    @State private var adding = false
    @State private var newAgent = false
    @State private var newGroupMembers: [Bot] = []
    @State private var newGroup = false
    @State private var picking: [Bot] = []
    @State private var pickingBots = false
    @State private var editing = false
    @State private var deleting = false
    @State private var removing: ProjectBot?
    /// The agent asked about before it is deleted outright (not just taken out).
    @State private var deletingBot: (id: String, name: String)?
    @State private var roleFor: ProjectBot?
    @State private var aboutOpen = false
    /// Which way the last change went, for the page to come in from that side.
    @State private var swipeDir: CGFloat = 1

    private var p: Project { current ?? project }

    var body: some View {
        // One page that scrolls under the header and the bar and goes soft there (a pager
        // clips each page at its own edge: a hard line under the header).
        page(tab)
            .id(tab)
            .transition(.opacity.combined(with: .offset(x: swipeDir * 24)))
            // Soft down through the header and the bar under it (inside the bar's inset,
            // so the blur measures both).
            .softEdges(top: 54, bottom: 0)
            // Pinned under the header, the content passing under it: the pages' own bar.
            .safeAreaInset(edge: .top, spacing: 0) { tabBar }
            .background(Palette.bg.ignoresSafeArea())

        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { titleButton }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu { addActions } label: { Icon(.add) }
                    .accessibilityLabel("Add agents")
                Menu {
                    Button { aboutOpen = true } label: { Label { Text("About this project") } icon: { Icon(.infoOutline) } }
                    Button { pin() } label: { Label { Text(p.pinned ? "Unpin" : "Pin") } icon: { Icon(p.pinned ? .pushPinOutlined : .pushPin) } }
                    Button { editing = true } label: { Label { Text("Edit project") } icon: { Icon(.editOutlined) } }
                    Divider()
                    Button { route = .inbox } label: { Label { Text("Needs you") } icon: { Icon(.assignmentTurnedInOutlined) } }
                    Button { route = .agentsAtWork } label: { Label { Text("Agents at work") } icon: { Icon(.swapHoriz) } }
                    Button { route = .timeline } label: { Label { Text("Timeline") } icon: { Icon(.history) } }
                    Button { route = .collab } label: { Label { Text("How agents work") } icon: { Icon(.filter) } }
                    Divider()
                    Button { route = .calendar } label: { Label { Text("Calendar") } icon: { Icon(.calendar) } }
                    Button { route = .sheets } label: { Label { Text("Sheets") } icon: { Icon(.sheets) } }
                    Button { route = .roles } label: { Label { Text("Roles & permissions") } icon: { Icon(.lockOutline) } }
                    Divider()
                    Button(role: .destructive) { deleting = true } label: { Label { Text("Delete project") } icon: { Icon(.deleteOutline) } }
                } label: { Icon(.more) }
                    .accessibilityLabel("More")
            }
        }
        .solidSheet(isPresented: $aboutOpen) { aboutSheet }
        .task {
            // Only while in view: a pushed screen cancels it, coming back restarts it.
            while !Task.isCancelled {
                await load(quiet: current != nil)
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .navigationDestination(item: $route) { r in destination(r) }
        .confirmationDialog("Add to \(p.name)", isPresented: $adding, titleVisibility: .visible) { addActions }
        .solidSheet(isPresented: $newAgent) {
            NewBotView(level: "project", projectId: p.id) { bot in
                newAgent = false
                Task { await load(); route = .chat(bot) }
            }
        }
        .solidSheet(isPresented: $newGroup) {
            NavigationStack {
                NewGroupView(bots: newGroupMembers) { g in
                    newGroup = false
                    Task { await keepGroup(g) }
                }
            }
        }
        .solidSheet(isPresented: $pickingBots) {
            ProjectsPickBots(bots: picking) { ids in
                Task {
                    await attempt(session, "Couldn’t add") {
                        current = try await session.api.updateProject(p.id, ["add_bots": JSON(ids)])
                    }
                    await load()
                }
            }
            .presentationDetents([.medium, .large])
        }
        .solidSheet(isPresented: $editing) {
            EditProjectView(project: p) { saved in
                current = saved
                Task { await load() }
            }
        }
        .confirmationDialog("Delete \(p.name)?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
        } message: {
            Text("Its agents, chats and files stay; they are just no longer in a project.")
        }
        .confirmationDialog("Take \(removing?.name ?? "") out?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Take out", role: .destructive) { if let b = removing { remove(b) } }
        } message: {
            Text("Its whole team leaves the project with it. Nothing is deleted.")
        }
        .confirmationDialog("Delete \(deletingBot?.name ?? "")?", isPresented: Binding(get: { deletingBot != nil }, set: { if !$0 { deletingBot = nil } }),
                            titleVisibility: .visible) {
            Button("Delete agent", role: .destructive) { if let b = deletingBot { deleteBot(b.id) } }
        } message: {
            Text("Its chats, memory and routines are deleted with it, and its helpers move up a level. This can’t be undone.")
        }
        .confirmationDialog("\(roleFor?.name ?? "")’s role", isPresented: Binding(get: { roleFor != nil }, set: { if !$0 { roleFor = nil } }), titleVisibility: .visible) {
            if let b = roleFor {
                ForEach(projectsRoles, id: \.self) { r in
                    Button("\(projectsRoleWords[r] ?? r)\(b.role == r ? "  ✓" : "")") { setRole(b, r) }
                }
            }
        }
    }

    @ViewBuilder private var addActions: some View {
        Button { newAgent = true } label: { Label { Text("New project agent") } icon: { Icon(.add) } }
        Button { startGroup() } label: { Label { Text("New group chat") } icon: { Icon(.forumOutlined) } }
        Button { addBots() } label: { Label { Text("Bring in existing agents") } icon: { Icon(.bots) } }
    }

    @ViewBuilder private func destination(_ r: ProjectsRoute) -> some View {
        switch r {
        case .chat(let b): ChatView(bot: b)
        case .group(let g): GroupChatView(group: g, bots: bots)
        case .file(let lead, let f): ProjectsFileView(lead: lead, file: f)
        case .details(let b): BotDetailsView(bot: b)
        case .roles: ProjectsRolesView(project: p) { current = $0 }
        case .inbox: InboxView(projectId: p.id, projectName: p.name)
        case .agentsAtWork: AgentsAtWorkView(projectId: p.id, projectName: p.name)
        case .timeline: ProjectTimelineView(projectId: p.id, projectName: p.name)
        case .collab: CollabSettingsView(projectId: p.id, projectName: p.name)
        case .calendar: CalendarView(projectId: p.id)
        case .sheets: SheetsView(projectId: p.id)
        }
    }

    // MARK: the page

    /// One page, scrolling on its own, with room at its foot for the bar.
    private func page(_ t: ProjectsTab) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(t.rawValue).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                    .foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 22).padding(.bottom, 12)
                if let error {
                    Notice(text: error).padding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                }
                switch t {
                case .chats: chats
                case .tasks: ProjectTasksBoard(project: p)
                case .files: files
                case .team: team
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .refreshable { await load() }
    }

    /// The pages to pick from, under the header, by name on the glass lens: a tap goes
    /// there (the page changes when the finger lifts, not while it slides).
    private var tabBar: some View {
        let all = ProjectsTab.allCases
        return LensBar(
            items: all.map { ($0.icon, $0.rawValue) },
            selected: all.firstIndex(of: tab) ?? 0,
            onSelect: { i in go(i) },
            namesOnly: true,
            height: 40
        )
        .frame(height: 40)
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 350)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func go(_ i: Int) {
        let all = ProjectsTab.allCases
        guard all.indices.contains(i), all[i] != tab else { return }
        Haptic.tap()
        swipeDir = i > (all.firstIndex(of: tab) ?? 0) ? 1 : -1
        withAnimation(.smooth(duration: 0.26)) { tab = all[i] }
    }



    /// The project's name in the header; a tap opens what it is.
    private var titleButton: some View {
        Button {
            Haptic.tap()
            aboutOpen = true
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(p.name).font(.system(size: 16.5, weight: .semibold)).tracking(-0.3)
                        .foregroundStyle(Palette.text).lineLimit(1)
                    Icon(.chevronRight, size: 13).foregroundStyle(Palette.textFaint)
                }
                Text(summary).font(.system(size: 12)).foregroundStyle(Palette.textFaint).lineLimit(1)
            }
            // The bar sizes leading items to the least they need: hold the name's width.
            .frame(width: 200, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.name)
        .accessibilityHint("Shows what this project is")
    }

    private var summary: String {
        let agents = p.bots.count == 1 ? "1 agent" : "\(p.bots.count) agents"
        return p.tasksOpen > 0 ? "\(agents) · \(p.tasksOpen) open tasks" : agents
    }

    /// What the project is: its description, instructions and what the team knows.
    private var aboutSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(p.name).font(.system(size: 26, weight: .semibold)).tracking(-0.5)
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 22).padding(.top, 4)
                    about
                }
                .padding(.bottom, 28)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { aboutOpen = false } label: { Icon(.close) }.accessibilityLabel("Close")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: tabs

    private func bot(_ id: String) -> Bot? { bots.first { $0.id == id } }

    @ViewBuilder private var chats: some View {
        if p.bots.isEmpty {
            ProjectsEmptyRow(text: "Make this project its own agents, from a template or from scratch, to talk to them here.",
                             action: "Add agents") { adding = true }
        } else {
            let shown = p.bots.compactMap { bot($0.id) }
            ProjectsRowGroup {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                    Button { Haptic.tap(); route = .chat(b) } label: { ProjectsBotChatRow(bot: b, role: p.bots.first { $0.id == b.id }?.role ?? "") }
                        .buttonStyle(ProjectsRowPress())
                        .projectsDivider(i > 0)
                        .contextMenu {
                            Button { route = .chat(b) } label: { Label { Text("Open chat") } icon: { Icon(.chatBubbleOutline) } }
                            Button { route = .details(b) } label: { Label { Text("Agent details") } icon: { Icon(.infoOutline) } }
                            Divider()
                            Button(role: .destructive) { deletingBot = (b.id, b.name) } label: {
                                Label { Text("Delete \(b.name)") } icon: { Icon(.deleteOutline) }
                            }
                        }
                }
                // Right under the last bot: bring in more.
                Button { Haptic.tap(); adding = true } label: {
                    HStack(spacing: 12) {
                        Icon(.add, size: 20).foregroundStyle(Palette.text)
                            .frame(width: 44, height: 44).background(Palette.raised, in: .circle)
                        Text("Add agents").font(.system(size: 16)).foregroundStyle(Palette.text)
                        Spacer(minLength: 0)
                    }
                    .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
                }
                .buttonStyle(ProjectsRowPress())
                .projectsDivider(!shown.isEmpty)
                .accessibilityLabel("Add agents")
                ForEach(groups) { g in
                    Button { Haptic.tap(); route = .group(g) } label: { ProjectsGroupChatRow(group: g) }
                        .buttonStyle(ProjectsRowPress())
                        .projectsDivider(true)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private var files: some View {
        if let drives {
            let withFiles = drives.filter { !$0.files.isEmpty }
            if withFiles.isEmpty {
                ProjectsEmptyRow(text: "Nothing saved yet. What the agents here write to their drives shows up here.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(withFiles) { d in
                        if withFiles.count > 1 { GroupLabel("\(d.leadName)’s team") }
                        ProjectsRowGroup {
                            ForEach(Array(d.files.enumerated()), id: \.element.id) { i, f in
                                Button {
                                    Haptic.tap()
                                    if let lead = bot(d.leadId) { route = .file(lead: lead, file: f) }
                                } label: { ProjectsFileRow(file: f) }
                                .buttonStyle(ProjectsRowPress())
                                .projectsDivider(i > 0)
                            }
                        }
                        .padding(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        }
    }

    private var team: some View {
        VStack(spacing: 0) {
            if !p.bots.isEmpty {
                ProjectsRowGroup {
                    ForEach(Array(p.bots.enumerated()), id: \.element.id) { i, b in
                        HStack(spacing: 0) {
                            Button { Haptic.tap(); roleFor = b } label: { ProjectsTeamRow(bot: b) }
                                .buttonStyle(.plain)
                            if b.parentBotId == nil {
                                Button { Haptic.tap(); removing = b } label: {
                                    Icon(.close, size: 18).foregroundStyle(Palette.textFaint)
                                        .frame(width: 44, height: 44).contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Take \(b.name) out")
                            }
                        }
                        .padding(.leading, b.parentBotId == nil ? 16 : 40).padding(.trailing, 8)
                        .frame(minHeight: 60)
                        .projectsDivider(i > 0)
                        .contextMenu {
                            Picker(selection: Binding(get: { b.role }, set: { setRole(b, $0) })) {
                                ForEach(projectsRoles, id: \.self) { Text(projectsRoleWords[$0] ?? $0).tag($0) }
                            } label: { Label { Text("Role") } icon: { Icon(.badgeOutlined) } }
                            if let full = bot(b.id) {
                                Button { route = .details(full) } label: { Label { Text("Agent details") } icon: { Icon(.infoOutline) } }
                            }
                            if b.parentBotId == nil {
                                Button(role: .destructive) { removing = b } label: { Label { Text("Take \(b.name) out") } icon: { Icon(.close) } }
                            }
                            Divider()
                            Button(role: .destructive) { deletingBot = (b.id, b.name) } label: {
                                Label { Text("Delete \(b.name)") } icon: { Icon(.deleteOutline) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            ProjectsPill(label: "Add agents", icon: .add, kind: .secondary) { adding = true }
                .padding(EdgeInsets(top: 16, leading: 16, bottom: 0, trailing: 16))
            ProjectsPill(label: "Roles & permissions", icon: .lockOutline, kind: .secondary) { route = .roles }
                .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
            Text("Tap an agent to change its role. The lead runs the project, members do the work, reviewers sign it off. Project agents see this project and nothing above it; your main agents see and reach every project.")
                .font(.system(size: 13.5)).foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                .padding(EdgeInsets(top: 14, leading: 32, bottom: 0, trailing: 32))
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProjectsAboutBlock(label: "What it is", text: p.description, empty: "No description yet.")
            ProjectsAboutBlock(label: "Instructions for every agent", text: p.instructions,
                               empty: "None yet. Anything written here, every agent in the project works under.")
            GroupLabel("What the team knows")
            if knowledge.isEmpty {
                Text("Nothing yet. When an agent records a decision, a date or an approval for the whole team, it shows here.")
                    .font(.system(size: 14.5)).lineSpacing(14.5 * 0.25).foregroundStyle(Palette.textFaint)
                    .padding(.horizontal, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(knowledge.enumerated()), id: \.element.id) { i, f in
                        ProjectsFactRow(fact: f).projectsDivider(i > 0, indent: 16)
                    }
                }
                .projectsCard()
                .padding(.horizontal, 16)
            }
            ProjectsPill(label: "Edit project", icon: .editOutlined, kind: .secondary) {
                // One sheet at a time: this one goes, then the editor comes.
                aboutOpen = false
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    editing = true
                }
            }
                .padding(EdgeInsets(top: 18, leading: 16, bottom: 0, trailing: 16))
        }
    }

    // MARK: actions

    private func load(quiet: Bool = false) async {
        do {
            async let pr = session.api.getProject(project.id)
            async let bs = session.api.listBots()
            async let gs = session.api.listGroups()
            async let ds = session.api.projectFiles(project.id)
            let (fresh, allBots, allGroups, freshDrives) = try await (pr, bs, gs, ds)
            current = fresh
            bots = allBots
            groups = allGroups.filter { fresh.groups.contains($0.id) }
            drives = freshDrives
            error = nil
            // Apart from the rest: an older server without it still shows the project.
            knowledge = (try? await session.api.listKnowledge(project.id)) ?? []
        } catch is CancellationError {
        } catch let e as APIError where e.status == 404 {
            dismiss()
        } catch {
            if !quiet { self.error = error.localizedDescription }
        }
    }

    private func pin() {
        Haptic.tap()
        let to = !p.pinned
        current?.pinned = to
        Task {
            await attempt(session, "Couldn’t change") { current = try await session.api.updateProject(p.id, ["pinned": .bool(to)]) }
        }
    }

    private func delete() {
        Task {
            await attempt(session, "Couldn’t delete") {
                try await session.api.deleteProject(p.id)
                dismiss()
            }
        }
    }

    /// A group chat of this project's agents, kept in the project.
    private func startGroup() {
        let inside = Set(p.bots.map(\.id))
        let members = bots.filter { inside.contains($0.id) }
        if members.count < 2 {
            session.say("A group needs two agents in this project. Add another first.")
            return
        }
        newGroupMembers = members
        newGroup = true
    }

    private func keepGroup(_ g: ChatGroup) async {
        await attempt(session, "Couldn’t add the group") {
            current = try await session.api.updateProject(p.id, ["add_groups": JSON([g.id])])
            await load()
            route = .group(g)
        }
    }

    /// Agents that already exist, each with its whole team: the choice is between leads.
    private func addBots() {
        let inside = Set(p.bots.map(\.id))
        let choices = bots.filter { $0.parentBotId == nil && !inside.contains($0.id) }
        if choices.isEmpty {
            session.say("Every agent is already in this project.")
            return
        }
        picking = choices
        pickingBots = true
    }

    private func remove(_ b: ProjectBot) {
        Task {
            await attempt(session, "Couldn’t take it out") {
                current = try await session.api.updateProject(p.id, ["remove_bots": JSON([b.id])])
            }
            await load()
        }
    }

    /// Delete the agent itself (as from its details): its chats, memory and routines go;
    /// its helpers move up a level. The project and the side drawer show it gone.
    private func deleteBot(_ id: String) {
        Task {
            await attempt(session, "Couldn’t delete") {
                try await session.api.deleteBot(id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                NotificationCenter.default.post(name: .chatsChanged, object: id)
            }
            await load()
        }
    }

    /// An agent's role in the project: lead, member or reviewer.
    private func setRole(_ b: ProjectBot, _ role: String) {
        guard role != b.role else { return }
        Haptic.tap()
        Task {
            await attempt(session, "Couldn’t change the role") { try await session.api.updateBot(b.id, ["role": .string(role)]) }
            await load()
        }
    }
}

// MARK: rows

/// A line of explanation where a list has nothing, with an optional way to add.
struct ProjectsEmptyRow: View {
    var text: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            Text(text).font(.system(size: 15.5)).lineSpacing(15.5 * 0.25)
                .foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
            if let action, let onAction {
                ProjectsPill(label: action, icon: .add, kind: .secondary, expand: false, action: onAction)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(EdgeInsets(top: 40, leading: 32, bottom: 24, trailing: 32))
    }
}

/// One of About's blocks: a label, and its text on a card.
private struct ProjectsAboutBlock: View {
    var label: String
    var text: String
    var empty: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(label)
            Text(text.isEmpty ? empty : text)
                .font(.system(size: 15.5)).lineSpacing(15.5 * 0.3)
                .foregroundStyle(text.isEmpty ? Palette.textFaint : Palette.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .projectsCard()
                .padding(.horizontal, 16)
        }
    }
}

/// A conversation in the project: a face, the name with its tags and the time, what was
/// said last, and a badge when something is new.
private struct ProjectsChatRow<Leading: View>: View {
    var title: String
    var subtitle: String
    var time: String?
    var tags: [String] = []
    /// "New", "Needs you": a badge on the right.
    var badge: String?
    var urgent = false
    var indent = false
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        HStack(spacing: 12) {
            leading()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 16, weight: badge != nil ? .semibold : .medium))
                        .foregroundStyle(Palette.text).lineLimit(1)
                        .layoutPriority(1)
                    // The first tag keeps its width; the rest shorten before the time is pushed off.
                    ForEach(Array(tags.enumerated()), id: \.element) { i, tag in ProjectsTag(text: tag, fixed: i == 0) }
                    Spacer(minLength: 0)
                    if let time {
                        Text(time).font(.system(size: 12.5)).foregroundStyle(badge != nil ? Palette.text : Palette.textFaint)
                            .fixedSize().layoutPriority(2)
                    }
                }
                HStack(spacing: 8) {
                    Text(subtitle).font(.system(size: 14)).foregroundStyle(badge != nil ? Palette.textDim : Palette.textFaint).lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge).font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(urgent ? Color.orange : Palette.signal, in: .capsule)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 10, leading: indent ? 32 : 14, bottom: 10, trailing: 14))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A small tag beside an agent's name: its role in the project, what it is.
private struct ProjectsTag: View {
    var text: String
    var fixed = true
    var body: some View {
        let lead = text == "Lead"
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(lead ? Palette.onAccent : Palette.textDim)
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(lead ? Palette.accent : Palette.text.opacity(0.07), in: .capsule)
            .fixedSize(horizontal: fixed, vertical: true)
    }
}

/// An agent's conversation in the project: its head, name and tags, what was said last.
private struct ProjectsBotChatRow: View {
    var bot: Bot
    var role: String

    private var subtitle: String {
        if let status = bot.statusLine { return status }
        if let m = bot.lastMessage { return (m.role == "user" ? "You: " : "") + preview(m.content) }
        return "Say hello"
    }

    /// Its role when that isn't plain membership, and what it is in a word or two (the
    /// label, without a trailing "Agent" that every one of them has).
    private var tags: [String] {
        var out: [String] = []
        if role != "member", let word = projectsRoleWords[role] { out.append(word) }
        var label = bot.label.trimmingCharacters(in: .whitespaces)
        for end in [" Agent", " agent"] where label.hasSuffix(end) { label = String(label.dropLast(end.count)) }
        if !label.isEmpty, label.count <= 18, label.lowercased() != bot.name.lowercased(), !out.contains(label) { out.append(label) }
        if bot.parentBotId != nil { out.append("Helper") }
        return out
    }

    var body: some View {
        ProjectsChatRow(title: bot.name, subtitle: subtitle, time: bot.lastMessage.map { timeAgo($0.createdAt) }, tags: tags,
                        badge: bot.needsAttention ? "Needs you" : bot.unread ? "New" : nil, urgent: bot.needsAttention,
                        indent: bot.parentBotId != nil) {
            BotAvatar(botId: bot.id, appearance: bot.appearance, mood: Look.mood(of: bot), size: 42, working: bot.working)
        }
    }
}

private struct ProjectsGroupChatRow: View {
    var group: ChatGroup

    private var subtitle: String {
        guard let m = group.lastMessage else { return group.members.map(\.name).joined(separator: ", ") }
        return "\(m.authorKind == "person" ? "You" : m.authorName): \(preview(m.content))"
    }

    var body: some View {
        ProjectsChatRow(title: group.name, subtitle: subtitle, time: timeAgo(group.lastActive), tags: ["Group"],
                        badge: group.unread ? "New" : nil) {
            Icon(.forumOutlined, size: 20).foregroundStyle(Palette.textDim)
                .frame(width: 44, height: 44).background(Palette.raised, in: .circle)
        }
    }
}

/// An agent in the project's team: its head, name, role and what it is.
private struct ProjectsTeamRow: View {
    var bot: ProjectBot

    var body: some View {
        HStack(spacing: 16) {
            BotAvatar(botId: bot.id, appearance: bot.appearance, size: 38, working: bot.working)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(bot.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                    ProjectsRoleChip(role: bot.role)
                }
                let sub = [bot.label, bot.parentBotId != nil ? "helper" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                if !sub.isEmpty { Text(sub).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Changes its role")
    }
}

/// A small chip for an agent's role in its project.
struct ProjectsRoleChip: View {
    var role: String
    var body: some View {
        let lead = role == "lead"
        Text(projectsRoleWords[role] ?? role)
            .font(.system(size: 11.5, weight: lead ? .semibold : .medium))
            .foregroundStyle(lead ? Palette.text : Palette.textDim)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(lead ? Palette.text.opacity(0.1) : .clear, in: .capsule)
            .overlay(Capsule().strokeBorder(Palette.lineStrong))
    }
}

/// One thing the team knows: what it is about, the fact, and who recorded it when.
private struct ProjectsFactRow: View {
    var fact: TeamFact
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            let about = [fact.about, fact.aspect].filter { !$0.isEmpty }.joined(separator: " · ")
            if !about.isEmpty { Text(about).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textDim) }
            Text(fact.content).font(.system(size: 15)).lineSpacing(15 * 0.2).foregroundStyle(Palette.text).textSelection(.enabled)
            Text([fact.author, timeAgo(fact.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
    }
}

/// The icon for a file's kind, as Flutter's `fileIcon`.
func projectsFileIcon(_ f: TeamFile) -> Ic {
    switch f.kind {
    case "image": .imageOutlined
    case "PDF": .pictureAsPdfOutlined
    case "spreadsheet": .tableChartOutlined
    case "presentation": .slideshowOutlined
    case "text": .descriptionOutlined
    default: .insertDriveFileOutlined
    }
}

/// Who changed it last, and when: "Price Tracker · 2h ago".
func projectsChangedBy(_ f: TeamFile) -> String {
    let who = f.updatedByKind == "person" && f.updatedByName.isEmpty ? "You" : f.updatedByName
    let when = timeAgo(f.deletedAt ?? f.updatedAt)
    return (who.isEmpty ? "" : "\(who) · ") + (when == "now" ? "just now" : "\(when) ago")
}

/// A file in a list: its kind, its name, who changed it last.
struct ProjectsFileRow: View {
    var file: TeamFile
    var body: some View {
        HStack(spacing: 16) {
            Icon(projectsFileIcon(file), size: 18).foregroundStyle(Palette.textDim)
                .frame(width: 34, height: 34).background(Palette.raised, in: .rect(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                Text(projectsChangedBy(file)).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
            }
            Spacer(minLength: 0)
            if file.locked { Icon(.lock, size: 14).foregroundStyle(Palette.textFaint) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: adding agents

/// Agents to bring into the project, ticked; "Add" at the foot, as Flutter's `_PickBots`.
private struct ProjectsPickBots: View {
    var bots: [Bot]
    var onAdd: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            Text("Add agents").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity)
                .padding(EdgeInsets(top: 22, leading: 24, bottom: 8, trailing: 24))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(bots) { b in
                        let on = picked.contains(b.id)
                        Button {
                            Haptic.tap()
                            if on { picked.remove(b.id) } else { picked.insert(b.id) }
                        } label: {
                            HStack(spacing: 16) {
                                BotAvatar(botId: b.id, appearance: b.appearance, size: 36)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(b.name).font(.system(size: 16)).foregroundStyle(Palette.text).lineLimit(1)
                                    if !b.label.isEmpty { Text(b.label).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1) }
                                }
                                Spacer(minLength: 8)
                                ProjectsTick(on: on)
                            }
                            .padding(.horizontal, 24).padding(.vertical, 8)
                            .frame(minHeight: 56)
                        }
                        .buttonStyle(ProjectsRowPress())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            ProjectsPill(label: picked.isEmpty ? "Add" : "Add \(picked.count)", enabled: !picked.isEmpty) {
                onAdd(bots.map(\.id).filter(picked.contains))
                dismiss()
            }
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 8, trailing: 16))
        }
        .presentationDragIndicator(.visible)
    }
}

/// A round tick box, as iOS draws an adaptive checkbox.
struct ProjectsTick: View {
    var on: Bool
    var body: some View {
        ZStack {
            Circle().strokeBorder(Palette.lineStrong, lineWidth: 1.5).opacity(on ? 0 : 1)
            Circle().fill(Palette.accent).opacity(on ? 1 : 0)
            Icon(.check, size: 14).foregroundStyle(Palette.onAccent).opacity(on ? 1 : 0)
        }
        .frame(width: 24, height: 24)
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

// MARK: roles

/// What each role may do in this project, with a switch per permission: a project
/// changes them for itself; the rest follow the defaults.
struct ProjectsRolesView: View {
    var project: Project
    var onSaved: (Project) -> Void = { _ in }

    @Environment(Session.self) private var session
    @State private var granted: [String: Set<String>] = [:]
    @State private var busy = false
    @State private var error: String?
    @State private var started = false

    private var names: [(key: String, words: String)] {
        project.permissionNames.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        ShellPage("Roles & permissions", subtitle: project.name, leading: .back) {
            VStack(alignment: .leading, spacing: 0) {
                if let error { Notice(text: error).padding(16) }
                ForEach(projectsRoles.filter { granted[$0] != nil }, id: \.self) { role in
                    GroupLabel(projectsRoleWords[role] ?? role)
                    Text(project.roles[role] ?? "").font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                        .padding(EdgeInsets(top: 0, leading: 32, bottom: 8, trailing: 32))
                    ProjectsRowGroup {
                        ForEach(Array(names.enumerated()), id: \.element.key) { i, n in
                            Toggle(isOn: Binding(
                                get: { granted[role]?.contains(n.key) ?? false },
                                set: { on in Haptic.tap(); Task { await set(role, n.key, on) } }
                            )) {
                                Text(n.words.prefix(1).uppercased() + n.words.dropFirst())
                                    .font(.system(size: 15)).foregroundStyle(Palette.text)
                            }
                            .tint(Palette.accent)
                            .disabled(busy)
                            .padding(.horizontal, 16).frame(minHeight: 52)
                            .projectsDivider(i > 0, indent: 16)
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                }
                Text("Main agents may do all of this in every project. Whatever a role may do, deleting still waits for your approval.")
                    .font(.system(size: 13.5)).foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(EdgeInsets(top: 4, leading: 32, bottom: 24, trailing: 32))
            }
        }
        .sensoryFeedback(.selection, trigger: granted)
        .onAppear {
            guard !started else { return }
            started = true
            granted = project.permissions.mapValues(Set.init)
        }
    }

    private func set(_ role: String, _ permission: String, _ on: Bool) async {
        let before = granted
        if on { granted[role, default: []].insert(permission) } else { granted[role]?.remove(permission) }
        busy = true
        error = nil
        // The whole table: the server keeps only where it differs from the defaults.
        var table: [String: JSON] = [:]
        for (r, perms) in granted {
            var row: [String: JSON] = [:]
            for name in project.permissionNames.keys { row[name] = .bool(perms.contains(name)) }
            table[r] = .object(row)
        }
        do {
            let saved = try await session.api.updateProject(project.id, ["permissions": .object(table)])
            granted = saved.permissions.mapValues(Set.init)
            onSaved(saved)
        } catch is CancellationError {
            granted = before
        } catch {
            granted = before
            self.error = error.localizedDescription
        }
        busy = false
    }
}

// MARK: a file

/// One file from a project team's drive, opened through the team's lead: text in full,
/// a picture, or anything else in Quick Look. The drive itself is a tap away.
struct ProjectsFileView: View {
    var lead: Bot
    var file: TeamFile

    @Environment(Session.self) private var session
    @State private var full: TeamFile?
    @State private var image: UIImage?
    @State private var preview: URL?
    @State private var local: URL?
    @State private var error: String?

    var body: some View {
        SwiftUI.Group {
            if let error {
                ErrorState(message: error) { await load() }
            } else if let full {
                if let content = full.content, !full.binary {
                    ScrollView {
                        SwiftUI.Group {
                            if full.name.lowercased().hasSuffix(".md") {
                                RichText(text: content)
                            } else {
                                Text(content).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                } else if let image {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image).resizable().scaledToFit().containerRelativeFrame(.horizontal)
                    }
                } else if let local {
                    ContentUnavailableView {
                        Label { Text(full.name) } icon: { Icon(projectsFileIcon(full), size: 44) }
                    } description: {
                        Text("\(full.kind.isEmpty ? "File" : full.kind.prefix(1).uppercased() + full.kind.dropFirst()) · \(byteCount(full.bytes))")
                    } actions: {
                        Button { preview = local } label: { Label { Text("Open") } icon: { Icon(.visibilityOutlined, size: 19) } }.buttonStyle(.glassProminent)
                        ShareLink(item: local).buttonStyle(.glass)
                    }
                } else {
                    LoadingState()
                }
            } else {
                LoadingState()
            }
        }
        .navigationTitle(file.name)
        .navigationSubtitle(projectsChangedBy(full ?? file))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let content = full?.content, full?.binary == false {
                    ShareLink(item: content, subject: Text(file.name))
                } else if let local {
                    ShareLink(item: local)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { TeamFilesView(bot: lead) } label: { Icon(.folderOutlined) }
                    .accessibilityLabel("\(lead.name)’s team drive")
            }
        }
        .quickLookPreview($preview)
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let f = try await session.api.getFile(lead.id, fileId: file.id)
            if f.binary || f.content == nil {
                let data = try await session.api.data(session.api.rawFileURL(lead.id, fileId: file.id))
                if f.kind == "image", let img = UIImage(data: data) {
                    image = img
                } else {
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("project-files/\(file.id)", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let url = dir.appendingPathComponent(f.name.isEmpty ? "file" : f.name)
                    try data.write(to: url, options: .atomic)
                    local = url
                }
            }
            full = f
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }
}
