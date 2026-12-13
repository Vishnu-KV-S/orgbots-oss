import SwiftUI

/// One part of the Control center, on a page of its own: the agents as a team (helpers
/// under their main agent, each with its project), the asks between them (live and
/// recent: stop, retry, give it to someone else, read the thread), what needs attention
/// (task problems link to the task on its project's board), or the schedule (routines and
/// check-ins, today and ahead). Projects keep their own tab.
struct AgentsView: View {
    enum Part: Hashable { case agents, asks, attention, schedule }

    @Environment(Session.self) private var session
    @Environment(ShellState.self) private var shell
    var part: Part
    @State private var bots: [Bot]?
    @State private var projects: [Project] = []
    @State private var inbox: [InboxItem] = []
    @State private var requests: [AgentRequest] = []
    @State private var routines: [(botId: String, routine: Routine)] = []
    @State private var checks: [(botId: String, id: String, due: Date, task: String)] = []
    @State private var scheduleLoaded = false
    @State private var error: String?
    @State private var openBot: Bot?
    @State private var openDetails: Bot?
    @State private var openBoard: Project?
    @State private var openAsk: AgentRequest?
    @State private var openRoutines: Bot?
    @State private var deletingRoutine: (botId: String, routine: Routine)?
    @State private var heads = HeadStage()

    private var byId: [String: Bot] { Dictionary((bots ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    /// Who an ask can go to instead.
    private var askable: [Bot] { (bots ?? []).filter { !$0.isMain && !$0.hidden } }

    private var title: String {
        switch part {
        case .agents: "Agents"
        case .asks: "Asks between agents"
        case .attention: "Needs attention"
        case .schedule: "Schedule"
        }
    }

    var body: some View {
        let live = requests.filter(\.open).sorted { $0.createdAt < $1.createdAt }
        let problems = inbox.filter { ChatLines.attention.contains($0.kind) }
        let tasks = inbox.filter { ChatLines.task.contains($0.kind) && $0.projectId != nil }
        ShellPage(title, subtitle: subtitle(live: live.count, stuck: problems.count + tasks.count), leading: .back, refresh: refresh) {
            EmptyView()
        } header: {
            if session.status == .offline {
                Notice(text: "Can’t reach your server right now.")
            } else if let error, bots != nil {
                Notice(text: error)
            }
        } content: {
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
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    switch part {
                    case .agents: team
                    case .asks: asks(live: live)
                    case .attention: attention(problems: problems, tasks: tasks)
                    case .schedule: schedule
                    }
                }
            }
        }
        .environment(\.headStage, heads)
        .overlay { LiveHeadsLayer(stage: heads).ignoresSafeArea() }
        .task {
            // Only the page in view polls; leaving it cancels this. Routines and check-ins
            // change slowly: every minute.
            var n = 0
            while !Task.isCancelled {
                await load()
                if part == .schedule && n % 15 == 0 { await loadSchedule() }
                n += 1
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .navigationDestination(item: $openBot) { ChatView(bot: $0) }
        .navigationDestination(item: $openDetails) { BotDetailsView(bot: $0) }
        .navigationDestination(item: $openBoard) { ProjectView(project: $0, startTab: .tasks) }
        .navigationDestination(item: $openRoutines) { RoutinesView(bot: $0) }
        .solidSheet(item: $openAsk) { r in AskThreadSheet(request: r) }
        .confirmationDialog("Delete this routine?", isPresented: Binding(get: { deletingRoutine != nil }, set: { if !$0 { deletingRoutine = nil } }),
                            titleVisibility: .visible) {
            Button("Delete routine", role: .destructive) {
                if let d = deletingRoutine {
                    run(schedule: true) { try await session.api.deleteRoutine(d.botId, routineId: d.routine.id) }
                }
            }
        } message: {
            Text("“\(deletingRoutine?.routine.name ?? "")” stops running and is gone. This can’t be undone.")
        }
    }

    private func refresh() async {
        await load()
        if part == .schedule { await loadSchedule() }
    }

    private func subtitle(live: Int, stuck: Int) -> String {
        switch part {
        case .agents:
            let all = (bots ?? []).filter { !$0.hidden }
            let working = all.filter(\.working).count
            return "\(all.count) agent\(all.count == 1 ? "" : "s")\(working > 0 ? " · \(working) working now" : "")"
        case .asks:
            return live == 0 ? "No agent is asking another for anything right now." : "\(live) under way"
        case .attention:
            return stuck == 0 ? "Nothing is stuck." : "\(stuck) to deal with"
        case .schedule:
            return "Routines and check-ins, today and ahead."
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim).padding(.horizontal, 22).padding(.vertical, 4)
    }

    private func face(_ id: String?, size: CGFloat) -> some View {
        let b = id.flatMap { byId[$0] }
        return BotAvatar(botId: b?.id ?? (id ?? ""), appearance: b?.appearance ?? [:], mood: (b?.working ?? false) ? "thinking" : "idle", size: size)
    }

    // MARK: asks

    @ViewBuilder private func asks(live: [AgentRequest]) -> some View {
        let recent = requests.filter { !$0.open }.sorted { ($0.finishedAt ?? $0.updatedAt) > ($1.finishedAt ?? $1.updatedAt) }.prefix(30)
        SectionLabel("Live")
        if live.isEmpty {
            quiet("Nothing under way.")
        } else {
            ForEach(Array(live.enumerated()), id: \.element.id) { i, r in
                askRow(r).riseIn(i)
                if i < live.count - 1 { Divider().padding(.leading, 84) }
            }
        }
        SectionLabel("Recent")
        if recent.isEmpty {
            quiet("Nothing finished yet.")
        } else {
            ForEach(Array(recent.enumerated()), id: \.element.id) { i, r in
                recentRow(r).riseIn(i)
                if i < recent.count - 1 { Divider().padding(.leading, 84) }
            }
        }
    }

    /// "Chief → Writer: task · time", with Stop and Reassign. Tap it for their thread.
    private func askRow(_ r: AgentRequest) -> some View {
        HStack(alignment: .top, spacing: 12) {
            pair(r)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(r.fromName ?? "You") → \(r.toName ?? "an agent"): \(r.summary)")
                    .font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                HStack(spacing: 6) {
                    StatusDot(color: r.state == "waiting_person" ? Palette.warn : Palette.signal, pulsing: r.state == "working")
                    Text("\(Self.liveWords[r.state] ?? r.state) · \(ChatLines.since(r.createdAt))")
                        .font(.system(size: 13)).foregroundStyle(Palette.textDim)
                }
                HStack(spacing: 8) {
                    Button("Stop") { run { try await session.api.cancelRequest(r.id) } }
                        .buttonStyle(.glass)
                    reassign(r)
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(.rect)
        .onTapGesture {
            Haptic.tap()
            openAsk = r
        }
    }

    /// A finished ask: how it ended, and Retry when it did not get done.
    private func recentRow(_ r: AgentRequest) -> some View {
        let failed = r.canRetry
        return HStack(alignment: .top, spacing: 12) {
            pair(r)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(r.fromName ?? "You") → \(r.toName ?? "an agent"): \(r.summary)")
                    .font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                HStack(spacing: 6) {
                    StatusDot(color: failed ? Palette.danger : Palette.ok)
                    Text("\(r.stateWords)\(r.stateReason.isEmpty ? "" : " · \(r.stateReason)") · \(timeAgo(r.finishedAt ?? r.updatedAt))")
                        .font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(2)
                }
                if failed {
                    HStack(spacing: 8) {
                        Button("Retry") { run { try await session.api.retryRequest(r.id) } }
                            .buttonStyle(.glass)
                        reassign(r)
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(.rect)
        .onTapGesture {
            Haptic.tap()
            openAsk = r
        }
    }

    private func pair(_ r: AgentRequest) -> some View {
        ZStack(alignment: .bottomTrailing) {
            face(r.fromBotId, size: 40)
            face(r.toBotId, size: 26).padding(2).background(Palette.bg, in: .circle).offset(x: 6, y: 6)
        }
        .frame(width: 56, height: 48, alignment: .topLeading)
    }

    @ViewBuilder private func reassign(_ r: AgentRequest) -> some View {
        let others = askable.filter { $0.id != r.toBotId && $0.id != r.fromBotId }
        if !others.isEmpty {
            Menu("Reassign") {
                ForEach(others) { b in
                    Button("Ask \(b.name) instead") { run { try await session.api.reassignRequest(r.id, to: b.id) } }
                }
            }
            .buttonStyle(.glass)
        }
    }

    static let liveWords = ["queued": "waiting to start", "working": "working", "waiting_person": "waiting for you"]

    // MARK: needs attention

    @ViewBuilder private func attention(problems: [InboxItem], tasks: [InboxItem]) -> some View {
        if problems.isEmpty && tasks.isEmpty {
            quiet("Failures, outages, budgets and daily limits show here when they stop an agent.")
        } else {
            if !problems.isEmpty {
                SectionLabel("Agents")
                ForEach(Array(problems.enumerated()), id: \.element.id) { i, item in
                    problemRow(item).riseIn(i)
                    if i < problems.count - 1 { Divider().padding(.leading, 66) }
                }
            }
            if !tasks.isEmpty {
                SectionLabel("Tasks")
                ForEach(tasks) { item in taskLink(item) }
            }
        }
    }

    static let words = ["retry": "Retry", "continue": "Resume", "dismiss": "Dismiss", "raise_limit": "Raise the limit", "open_settings": "Open settings"]

    private func problemRow(_ item: InboxItem) -> some View {
        let shown = item.actions.filter { Self.words[$0] != nil }
        return HStack(alignment: .top, spacing: 12) {
            face(item.botId, size: 38)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(timeAgo(item.since)).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
                }
                if !item.detail.isEmpty {
                    Text(item.detail).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineLimit(3)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(shown.enumerated()), id: \.element) { i, action in
                            Button { act(item, action) } label: {
                                Text(Self.words[action]!).fontWeight(i == 0 ? .semibold : .regular)
                            }
                            .buttonStyle(.glass)
                        }
                        if item.actions.contains("reassign") {
                            Menu("Reassign") {
                                ForEach(askable.filter { $0.id != item.botId }) { b in
                                    Button("Ask \(b.name) instead") {
                                        run { try await session.api.actOnInbox(item.id, action: "reassign", toBotId: b.id) }
                                    }
                                }
                            }
                            .buttonStyle(.glass)
                        }
                        if let id = item.botId, let b = byId[id] {
                            Button("Open chat") { openBot = b }.buttonStyle(.glass)
                        }
                    }
                    .controlSize(.small)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private func act(_ item: InboxItem, _ action: String) {
        if action == "open_settings" {
            if let p = item.projectId.flatMap({ id in projects.first { $0.id == id } }) { openBoard = p } else if let id = item.botId { openDetails = byId[id] }
            return
        }
        run { try await session.api.actOnInbox(item.id, action: action) }
    }

    /// A task problem: only a link to the task on its project's board.
    private func taskLink(_ item: InboxItem) -> some View {
        Button {
            Haptic.tap()
            if let p = projects.first(where: { $0.id == item.projectId }) { openBoard = p }
        } label: {
            HStack(spacing: 10) {
                Icon(.assignmentOutlined, size: 19).foregroundStyle(Palette.textFaint)
                Text(item.title).font(.system(size: 15)).foregroundStyle(Palette.text).lineLimit(2)
                Spacer(minLength: 6)
                Text("\(item.projectName ?? "Project") board").font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                Icon(.chevronRightRounded, size: 16).foregroundStyle(Palette.textFaint)
            }
            .padding(.horizontal, 22).padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: team

    @ViewBuilder private var team: some View {
        let all = (bots ?? []).filter { !$0.hidden }
        let ids = Set(all.map(\.id))
        let roots = all.filter { $0.parentBotId == nil || !ids.contains($0.parentBotId!) }.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            if a.working != b.working { return a.working }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
        let rows = roots.flatMap { tree($0, all: all, depth: 0) }.enumerated().map { TeamRow(bot: $0.element.bot, depth: $0.element.depth, index: $0.offset) }
        if rows.isEmpty {
            quiet("No agents yet.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    member(row.bot, depth: row.depth, divider: row.index > 0).riseIn(row.index)
                }
            }
        }
    }

    private struct TeamRow: Identifiable {
        var bot: Bot
        var depth: Int
        var index: Int
        var id: String { bot.id }
    }

    /// An agent, then its helpers under it.
    private func tree(_ b: Bot, all: [Bot], depth: Int) -> [(bot: Bot, depth: Int)] {
        [(b, depth)] + all.filter { $0.parentBotId == b.id }.flatMap { tree($0, all: all, depth: depth + 1) }
    }

    /// An agent: tap for its details (brief, routines, memory, skills, model, rules); hold
    /// for its chat and the rest.
    private func member(_ b: Bot, depth: Int, divider: Bool) -> some View {
        RowFrame(divider: divider) {
            HStack(spacing: 12) {
                LiveHead(botId: b.id, appearance: b.appearance, mood: Look.mood(of: b), size: depth > 0 ? 40 : 56, working: b.working)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(b.name).font(.system(size: depth > 0 ? 15 : 16, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        if b.isMain { Text("main agent").font(.system(size: 13)).foregroundStyle(Palette.textFaint) }
                    }
                    Text(ChatLines.doingNow(b)).font(.system(size: 14)).foregroundStyle(b.needsAttention ? Palette.text : Palette.textDim)
                        .lineLimit(1).chatShimmer(b.working)
                }
                Spacer(minLength: 6)
                if let id = b.projectId, let p = projects.first(where: { $0.id == id }) {
                    Button {
                        Haptic.tap()
                        openBoard = p
                    } label: {
                        Tag(text: p.name)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the project")
                }
                Icon(.chevronRightRounded, size: 16).foregroundStyle(Palette.textFaint)
            }
            .padding(.leading, CGFloat(depth) * 28)
        }
        .onTapGesture {
            Haptic.tap()
            openDetails = b
        }
        .contextMenu {
            Button { openBot = b } label: { Label { Text("Open chat") } icon: { Icon(.chatBubbleOutline) } }
            Button { openDetails = b } label: { Label { Text("Details, memory and skills") } icon: { Icon(.infoOutline) } }
            Button { openRoutines = b } label: { Label { Text("Routines") } icon: { Icon(.schedule) } }
        }
    }

    // MARK: schedule

    private struct DayLine: Identifiable {
        var id: String
        var at: Date
        var text: String
        var color: Color
        var ahead: Bool
    }

    /// Today's finished work and routine runs, newest first.
    private func doneToday() -> [DayLine] {
        let cal = Calendar.current
        let isToday = { (d: Date?) in d.map { cal.isDateInToday($0) } ?? false }
        var lines: [DayLine] = []
        for r in requests where !r.open && ["done", "answered", "owned"].contains(r.state) && isToday(r.finishedAt ?? r.updatedAt) {
            lines.append(DayLine(id: "r\(r.id)", at: r.finishedAt ?? r.updatedAt,
                                 text: "\(r.toName ?? "An agent") finished “\(r.summary)”\(r.fromName.map { " for \($0)" } ?? "")",
                                 color: Palette.ok, ahead: false))
        }
        for (botId, r) in routines {
            let who = byId[botId].map { " (\($0.name))" } ?? ""
            if let at = r.lastFiredAt, isToday(at) {
                let went = r.lastRun?.status ?? ""
                let bad = ["refused", "missed", "skipped"].contains(went)
                lines.append(DayLine(id: "ran\(r.id)", at: at, text: "\(r.name)\(who) \(bad ? went : "ran")",
                                     color: bad ? Palette.danger : Palette.signal, ahead: false))
            }
        }
        return lines.sorted { $0.at > $1.at }
    }

    /// One thing ahead: a routine (with what can be done to it) or a check-in.
    private enum Ahead: Identifiable {
        case routine(botId: String, Routine)
        case check(botId: String, id: String, due: Date, task: String)
        var id: String {
            switch self {
            case .routine(_, let r): "r\(r.id)"
            case .check(_, let id, _, _): "c\(id)"
            }
        }
        var at: Date {
            switch self {
            case .routine(_, let r): r.nextFireAt ?? .distantFuture
            case .check(_, _, let due, _): due
            }
        }
    }

    @ViewBuilder private var schedule: some View {
        let now = Date.now
        let cal = Calendar.current
        let ahead: [Ahead] = (routines.filter { $0.routine.active && $0.routine.nextFireAt != nil }.map { Ahead.routine(botId: $0.botId, $0.routine) }
            + checks.filter { $0.due > now }.map { Ahead.check(botId: $0.botId, id: $0.id, due: $0.due, task: $0.task) })
            .sorted { $0.at < $1.at }
        let today = ahead.filter { cal.isDateInToday($0.at) }
        let later = ahead.filter { !cal.isDateInToday($0.at) }
        let paused = routines.filter { !$0.routine.active }
        let events = routines.filter { $0.routine.active && $0.routine.kind == "event" }
        let done = doneToday()

        if !scheduleLoaded {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
        } else if ahead.isEmpty && paused.isEmpty && events.isEmpty && done.isEmpty {
            quiet("No routines or check-ins yet. Ask an agent to do something every morning, or set one up in its details.")
        } else {
            SectionLabel("Later today")
            if today.isEmpty { quiet("Nothing else due today.") }
            ForEach(today) { aheadRow($0) }
            if !later.isEmpty {
                SectionLabel("Upcoming")
                ForEach(later) { aheadRow($0) }
            }
            if !events.isEmpty {
                SectionLabel("When something happens")
                ForEach(events, id: \.routine.id) { aheadRow(.routine(botId: $0.botId, $0.routine)) }
            }
            if !paused.isEmpty {
                SectionLabel("Paused")
                ForEach(paused, id: \.routine.id) { aheadRow(.routine(botId: $0.botId, $0.routine)) }
            }
            if !done.isEmpty {
                SectionLabel("Done today")
                ForEach(done) { dayRow($0) }
            }
        }
    }

    private func aheadRow(_ a: Ahead) -> some View {
        HStack(alignment: .center, spacing: 12) {
            switch a {
            case .routine(let botId, let r):
                face(botId, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(r.active ? Palette.text : Palette.textDim).lineLimit(1)
                    Text([byId[botId]?.name, r.schedule.isEmpty ? (r.source.map { "On \($0) events" }) : r.schedule].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(1)
                }
                Spacer(minLength: 8)
                if r.active, let at = r.nextFireAt { when(at) }
                Menu {
                    Button { run(schedule: true) { _ = try await session.api.updateRoutine(botId, routineId: r.id, ["active": .bool(!r.active)]) } } label: {
                        Label { Text(r.active ? "Pause" : "Resume") } icon: { Icon(r.active ? .pauseCircleOutline : .playCircleOutline) }
                    }
                    Button { run(schedule: true) { _ = try await session.api.testRoutine(botId, routineId: r.id) } } label: {
                        Label { Text("Run now as a test") } icon: { Icon(.playArrowRounded) }
                    }
                    if let bot = byId[botId] {
                        Button { openRoutines = bot } label: { Label { Text("Edit in \(bot.name)’s routines") } icon: { Icon(.editOutlined) } }
                    }
                    Button(role: .destructive) { deletingRoutine = (botId, r) } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
                } label: {
                    Icon(.moreVert, size: 19).foregroundStyle(Palette.textDim).frame(width: 34, height: 34).contentShape(.rect)
                }
                .accessibilityLabel("Routine actions")
            case .check(let botId, let id, let due, let task):
                face(botId, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(byId[botId]?.name ?? "An agent") checks back").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    if !task.isEmpty { Text(task).font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(2) }
                }
                Spacer(minLength: 8)
                when(due)
                Menu {
                    Button(role: .destructive) { run(schedule: true) { try await session.api.cancelCheck(botId, checkId: id) } } label: {
                        Label { Text("Cancel check-in") } icon: { Icon(.alarmOff) }
                    }
                } label: {
                    Icon(.moreVert, size: 19).foregroundStyle(Palette.textDim).frame(width: 34, height: 34).contentShape(.rect)
                }
                .accessibilityLabel("Check-in actions")
            }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
    }

    private func when(_ at: Date) -> some View {
        Text(Calendar.current.isDateInToday(at) ? at.formatted(date: .omitted, time: .shortened) : at.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
            .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
    }

    private func dayRow(_ l: DayLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            StatusDot(color: l.color)
            Text(l.text).font(.system(size: 15)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(l.at.formatted(date: .omitted, time: .shortened)).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
        }
        .padding(.horizontal, 22).padding(.vertical, 8)
    }

    // MARK: loading and actions

    private func load() async {
        let api = session.api
        async let b = api.listBots(level: "all")
        async let i = api.inbox()
        async let r = api.listRequests()
        async let p = api.listProjects()
        do {
            let found = try await b
            withAnimation(.smooth) { bots = found }
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        if let i = try? await i { withAnimation(.smooth) { inbox = i } }
        if let r = try? await r { withAnimation(.smooth) { requests = r } }
        if let p = try? await p { projects = p }
    }

    /// Every agent's routines, and the check-ins of those that have one coming.
    private func loadSchedule() async {
        if bots == nil { await load() }
        let all = (bots ?? []).filter { !$0.hidden }
        var found: [(String, Routine)] = []
        var due: [(String, String, Date, String)] = []
        for b in all {
            if let list = try? await session.api.listRoutines(b.id) { found += list.map { (b.id, $0) } }
            if b.nextCheckAt != nil, let list = try? await session.api.listChecks(b.id) {
                due += list.compactMap { c in c["due_at"].date.map { (b.id, c["id"].string, $0, c["task"].string) } }
            }
        }
        withAnimation(.smooth) {
            routines = found.map { (botId: $0.0, routine: $0.1) }
            checks = due.map { (botId: $0.0, id: $0.1, due: $0.2, task: $0.3) }
            scheduleLoaded = true
        }
    }

    private func run(schedule: Bool = false, _ work: @escaping () async throws -> Void) {
        Task {
            await attempt(session, "Couldn’t do that") {
                try await work()
                Haptic.success()
                await load()
                if schedule { await loadSchedule() }
            }
        }
    }
}

/// An ask's thread, in a sheet.
struct AskThreadSheet: View {
    var request: AgentRequest
    var body: some View {
        NavigationStack {
            ShellPage("\(request.fromName ?? "You") → \(request.toName ?? "an agent")", subtitle: request.summary, leading: .close, ground: Palette.sheetGround) {
                EmptyView()
            } content: {
                AskThread(request: request)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// One ask between agents: the asked agent's thread with the asker, which holds both
/// sides — the ask, and everything said back.
struct AskThread: View {
    @Environment(Session.self) private var session
    var request: AgentRequest
    @State private var said: [BotMessage]?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let said, said.isEmpty {
                Text("Nothing said yet.").font(.system(size: 14)).foregroundStyle(Palette.textDim)
            } else if let said {
                ForEach(said) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.role == "bot" ? (request.toName ?? "Agent") : (m.fromBotName.isEmpty ? (request.fromName ?? "You") : m.fromBotName))
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textFaint)
                        Text(m.content).font(.system(size: 15)).foregroundStyle(Palette.text)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 22)
        .task { await load() }
    }

    private func load() async {
        guard let asker = request.fromBotId,
              let history = try? await session.api.conversations(request.toBotId),
              let thread = history.threads.first(where: { $0.peerBotId == asker }),
              let page = try? await session.api.fetchMessages(request.toBotId, after: 0, conversation: thread.id)
        else { said = []; return }
        said = page.messages.filter { $0.role == "user" || $0.role == "bot" }
    }
}

/// A row's frame: 16 points in, 10 down, and a hairline above all but the first, which
/// starts at the text, not under the face.
struct RowFrame<Content: View>: View {
    var divider: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .top) {
                if divider { Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 84) }
            }
            .contentShape(.rect)
    }
}

/// One agent in the list, as the Flutter app draws it.
struct AgentRow: View {
    var bot: Bot
    var parent: String?
    var divider = false

    var body: some View {
        let last = bot.lastMessage
        // One status: needs you, working for whom, working, queued, checks back.
        let subtitle = bot.statusLine
            ?? last.map { "\($0.role == "user" ? "You: " : "")\(preview($0.content))" }
            ?? (bot.label.isEmpty ? (bot.description.isEmpty ? "Say hello" : bot.description) : bot.label)
        let emphasis = bot.needsAttention || bot.unread
        RowFrame(divider: divider) {
            HStack(spacing: 12) {
                LiveHead(botId: bot.id, appearance: bot.appearance, mood: Look.mood(of: bot), size: 56, working: bot.working)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(bot.name).font(.system(size: 16, weight: bot.unread ? .bold : .semibold))
                            .foregroundStyle(Palette.text).lineLimit(1)
                        if bot.pinned { Icon(.pushPin, size: 13).foregroundStyle(Palette.textFaint) }
                        if bot.visibility == "team" { Icon(.group, size: 14).foregroundStyle(Palette.textFaint) }
                        Spacer(minLength: 6)
                        if let last { Text(timeAgo(last.createdAt)).font(.system(size: 13)).foregroundStyle(Palette.textFaint) }
                    }
                    HStack(spacing: 6) {
                        Text("\(parent.map { "\($0)’s helper · " } ?? "")\(subtitle)")
                            .font(.system(size: 14, weight: bot.needsAttention ? .bold : .regular))
                            .foregroundStyle(emphasis ? Palette.text : Palette.textDim)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if bot.needsAttention {
                            Text("!").font(.system(size: 13, weight: .heavy)).foregroundStyle(Palette.onAccent)
                                .frame(width: 20, height: 20).background(Palette.accent, in: .circle)
                        } else if bot.unread {
                            Circle().fill(Palette.accent).frame(width: 9, height: 9)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One group chat in the list: up to three members' heads, staggered.
struct GroupChatRow: View {
    var group: ChatGroup
    var looks: [String: JSON]
    var divider = false

    var body: some View {
        let last = group.lastMessage
        let working = group.members.filter(\.working).map(\.name)
        let subtitle = !working.isEmpty
            ? "\(working[0])\(working.count > 1 ? " and \(working.count - 1) more" : "") working…"
            : last.map { "\($0.authorKind == "person" ? "You" : $0.authorName): \(preview($0.content))" }
            ?? group.members.map(\.name).joined(separator: ", ")
        let faces = Array(group.members.prefix(3))
        RowFrame(divider: divider) {
            HStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(faces.enumerated()), id: \.element.id) { i, m in
                        LiveHead(botId: m.id, appearance: looks[m.id] ?? [:], mood: m.working ? "thinking" : "idle", size: 34,
                                 working: m.working, seat: "\(group.id)/\(m.id)")
                            .offset(x: faces.count == 1 ? 8 : CGFloat(i) * (56 - 34) / CGFloat(faces.count - 1), y: i.isMultiple(of: 2) ? 4 : 18)
                    }
                }
                .frame(width: 56, height: 56, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(group.name).font(.system(size: 16, weight: group.unread ? .bold : .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(timeAgo(group.lastActive)).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                    }
                    HStack {
                        Text(subtitle).font(.system(size: 14)).foregroundStyle(group.unread ? Palette.text : Palette.textDim).lineLimit(1)
                        Spacer(minLength: 0)
                        if group.unread { Circle().fill(Palette.accent).frame(width: 9, height: 9) }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
