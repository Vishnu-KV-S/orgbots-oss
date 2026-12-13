import SwiftUI

/// The Control center tab: one grouped list, as iOS's Settings is. Today's numbers at the
/// top, what is live and what needs attention, then the four parts that have pages of
/// their own (agents, asks, attention, schedule), then every setting.
struct ControlCenterView: View {
    @Environment(Session.self) private var session
    @State private var bots: [Bot]?
    @State private var inbox: [InboxItem] = []
    @State private var requests: [AgentRequest] = []
    @State private var spent: Int?
    @State private var budget: Int?
    @State private var access: PlatformAccess?
    @State private var modelCount: Int?
    @State private var error: String?
    @State private var openAsk: AgentRequest?
    @State private var showInbox = false

    private var admin: Bool {
        let me = session.me
        return me == nil || me?.role == "owner" || me?.role == "admin"
    }

    var body: some View {
        let live = requests.filter(\.open).sorted { $0.createdAt < $1.createdAt }
        let problems = inbox.filter { ChatLines.attention.contains($0.kind) || (ChatLines.task.contains($0.kind) && $0.projectId != nil) }
        let needsYou = inbox.filter { ChatLines.asksPerson.contains($0.kind) }
        let working = (bots ?? []).filter { $0.working && !$0.hidden }
        ShellPage("Control center", subtitle: summary(working: working.count, live: live.count, stuck: problems.count),
                  leading: .menu, refresh: load, ground: SettingsTone.ground) {
            EmptyView()
        } header: {
            if session.status == .offline {
                Notice(text: "Can’t reach your server right now.")
            } else if let error {
                Notice(text: error)
            }
        } content: {
            VStack(spacing: 0) {
                SettingsSectionLabel("Today")
                today(working: working.count, live: live.count, problems: problems.count, needsYou: needsYou.count)
                    .riseIn(0)

                if !live.isEmpty {
                    SettingsSectionLabel("Live now")
                    SettingsGroup {
                        ForEach(live.prefix(3)) { r in liveRow(r) }
                        if live.count > 3 {
                            SettingsLinkRow(icon: nil, label: "See all \(live.count)") { AgentsView(part: .asks) }
                        }
                    }
                    .riseIn(1)
                }

                if !problems.isEmpty {
                    SettingsSectionLabel("Needs attention")
                    SettingsGroup {
                        ForEach(problems.prefix(3)) { item in
                            SettingsLinkRow(icon: ChatLines.task.contains(item.kind) ? .assignmentOutlined : .warningAmberRounded,
                                            label: item.title, detail: item.projectName ?? (item.botName.isEmpty ? nil : item.botName)) {
                                AgentsView(part: .attention)
                            }
                        }
                    }
                    .riseIn(2)
                }

                SettingsSectionLabel("Your agents")
                SettingsGroup {
                    SettingsLinkRow(icon: .bots, label: "Agents", detail: "Status, projects, details, memory and skills",
                                    value: bots.map { "\($0.filter { !$0.hidden }.count)" }) { AgentsView(part: .agents) }
                    SettingsLinkRow(icon: .swapHoriz, label: "Asks between agents", detail: "Live and recent: stop, retry, reassign",
                                    value: live.isEmpty ? nil : "\(live.count) live") { AgentsView(part: .asks) }
                    SettingsLinkRow(icon: .warningAmberRounded, label: "Needs attention", detail: "Failures, outages, budgets and limits",
                                    value: problems.isEmpty ? nil : "\(problems.count)") { AgentsView(part: .attention) }
                    SettingsLinkRow(icon: .schedule, label: "Schedule", detail: "Routines and check-ins") { AgentsView(part: .schedule) }
                }
                .riseIn(3)

                SettingsSectionLabel("Settings")
                SettingsGroup {
                    SettingsLinkRow(icon: .settingsOutlined, label: "General", detail: "Account, appearance and server") { SettingsView(inSheet: false) }
                    SettingsLinkRow(icon: .notificationsOutlined, label: "Notifications",
                                    value: Push.shared.state == .on ? "On" : "Off") { NotificationSettingsView() }
                    SettingsLinkRow(icon: .group, label: "How agents work", detail: "Your main agent’s and each project’s") { HowAgentsWorkView() }
                }
                .riseIn(4)

                SettingsGroup {
                    if let modelCount {
                        SettingsLinkRow(icon: .models, label: "Models", value: "\(modelCount)") { ModelsView() }
                    }
                    SettingsLinkRow(icon: .activity, label: "Usage", detail: "Tokens and spend by agent") { UsageView() }
                    SettingsLinkRow(icon: .skills, label: "Skills") { SkillsView() }
                    SettingsLinkRow(icon: .apps, label: "Apps") { AppsView() }
                    SettingsLinkRow(icon: .keyOutlined, label: "Saved logins") { VaultView() }
                }
                .padding(.top, 18)
                .riseIn(5)

                // Billing, and the platform's or a reseller's panel.
                SettingsAccountRows(access: access)

                SettingsGroup {
                    if session.mode == "members" {
                        SettingsLinkRow(icon: .groupOutlined, label: "Team and members", detail: admin ? "Invite, roles, sign-in links" : "Who is here") { MembersView() }
                    }
                    if admin {
                        SettingsLinkRow(icon: .verifiedUserOutlined, label: "Organization", detail: "Defaults and limits for everyone") { OrganizationView() }
                    }
                    SettingsLinkRow(icon: .desktopWindowsOutlined, label: "Cloud computer", detail: "Where your agents browse") { ComputerView() }
                }
                .padding(.top, 18)
                .riseIn(6)
            }
            .padding(.horizontal, 16)
            .padding(.top, -10)
        }
        .task {
            // Only the page in view polls; leaving it cancels this. Spend: every minute.
            var n = 0
            while !Task.isCancelled {
                await fetch(spend: n % 15 == 0)
                n += 1
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .task {
            async let models = try? session.api.listModels()
            async let platform = try? session.api.platformAccess()
            let (m, a) = await (models, platform)
            withAnimation(.smooth) {
                modelCount = m?.canManage == true ? m?.models.count : nil
                access = a
            }
        }
        .solidSheet(item: $openAsk) { r in AskThreadSheet(request: r) }
        .solidSheet(isPresented: $showInbox, onDismiss: { Task { await load() } }) {
            NavigationStack { InboxView() }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func summary(working: Int, live: Int, stuck: Int) -> String {
        if bots == nil { return "" }
        if working == 0 && live == 0 && stuck == 0 { return "All quiet." }
        var parts: [String] = []
        if working > 0 { parts.append("\(working) working") }
        if live > 0 { parts.append("\(live) ask\(live == 1 ? "" : "s") live") }
        if stuck > 0 { parts.append("\(stuck) need\(stuck == 1 ? "s" : "") attention") }
        return parts.joined(separator: " · ")
    }

    // MARK: today

    private func today(working: Int, live: Int, problems: Int, needsYou: Int) -> some View {
        let cal = Calendar.current
        let asked = requests.filter { cal.isDateInToday($0.createdAt) }.count
        let finished = requests.filter { !$0.open && ["done", "answered", "owned"].contains($0.state) && cal.isDateInToday($0.finishedAt ?? $0.updatedAt) }.count
        return SettingsGroup {
            SettingsRowLabel(icon: .activity, label: "Running now",
                             value: bots == nil ? "…" : "\(working) agent\(working == 1 ? "" : "s")\(live > 0 ? " · \(live) ask\(live == 1 ? "" : "s")" : "")")
            SettingsButtonRow(icon: .assignmentTurnedInOutlined, label: "Needs you", detail: "Approvals and questions waiting on you",
                              value: "\(needsYou)") { showInbox = true }
            SettingsRowLabel(icon: .swapHoriz, label: "Asks today", value: "\(asked)")
            SettingsRowLabel(icon: .checkCircleOutline, label: "Finished today", value: "\(finished)")
            spendRow
        }
    }

    private var spendRow: some View {
        let spentText = spent.map(Self.money) ?? "…"
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRowLabel(icon: SettingsIc.creditCard, label: "Spend today",
                             detail: budget == nil ? "No daily budget set · since midnight UTC" : "Since midnight UTC",
                             value: budget.map { "\(spentText) of \(Self.money($0))" } ?? spentText)
            if let budget, budget > 0, let spent {
                let share = min(1, Double(spent) / Double(budget))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.line)
                        Capsule().fill(share >= 1 ? Palette.danger : share > 0.8 ? Palette.warn : Palette.text)
                            .frame(width: max(4, geo.size.width * share))
                    }
                }
                .frame(height: 4)
                .padding(.leading, 56).padding(.trailing, 18).padding(.bottom, 12)
                .accessibilityLabel("\(Int(share * 100)) percent of today’s budget")
            }
        }
    }

    static func money(_ cents: Int) -> String { String(format: "$%.2f", Double(cents) / 100) }

    private func liveRow(_ r: AgentRequest) -> some View {
        let face = { (id: String?) -> Bot? in id.flatMap { i in bots?.first { $0.id == i } } }
        return Button {
            Haptic.tap()
            openAsk = r
        } label: {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    let from = face(r.fromBotId)
                    let to = face(r.toBotId)
                    BotAvatar(botId: from?.id ?? (r.fromBotId ?? ""), appearance: from?.appearance ?? [:], mood: "idle", size: 30)
                    BotAvatar(botId: to?.id ?? r.toBotId, appearance: to?.appearance ?? [:], mood: "thinking", size: 20)
                        .padding(1.5).background(SettingsTone.card, in: .circle).offset(x: 6, y: 6)
                }
                .frame(width: 36, height: 36, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(r.fromName ?? "You") → \(r.toName ?? "an agent")").font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Palette.text).lineLimit(1)
                    Text("\(r.summary) · \(ChatLines.since(r.createdAt))").font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Stop") {
                    Task {
                        await attempt(session, "Couldn’t stop it") {
                            try await session.api.cancelRequest(r.id)
                            Haptic.success()
                            await load()
                        }
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minHeight: 54)
            .contentShape(.rect)
        }
        .buttonStyle(SettingsRowPress())
    }

    // MARK: loading

    private func load() async { await fetch(spend: true) }

    private func fetch(spend: Bool) async {
        let api = session.api
        async let b = api.listBots(level: "all")
        async let i = api.inbox()
        async let r = api.listRequests()
        do {
            let found = try await b
            withAnimation(.smooth) { bots = found }
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        if let i = try? await i { withAnimation(.smooth) { inbox = i } }
        if let r = try? await r { withAnimation(.smooth) { requests = r } }
        if spend {
            // `/usage?days=1` counts from midnight UTC; the budget is the main agent's.
            async let u = api.usage(days: 1)
            async let c = api.collabSettings(projectId: nil)
            if let u = try? await u { spent = u.totals.costCents }
            if let c = try? await c { budget = c.settings["budget_daily_cents"].intOrNil }
        }
    }
}

/// "How agents work": the main agent's settings, then each project's.
struct HowAgentsWorkView: View {
    @Environment(Session.self) private var session
    @State private var projects: [Project]?

    var body: some View {
        ShellPage("How agents work", subtitle: "How agents ask each other, wait, retry and tell you things.", leading: .back, ground: SettingsTone.ground) {
            EmptyView()
        } content: {
            VStack(spacing: 0) {
                SettingsGroup {
                    SettingsLinkRow(icon: .bots, label: "Main agent", detail: "Your main agent and its helpers") {
                        CollabSettingsView(projectId: nil, projectName: nil)
                    }
                }
                if let projects, !projects.isEmpty {
                    SettingsSectionLabel("Projects")
                    SettingsGroup {
                        ForEach(projects) { p in
                            SettingsLinkRow(icon: .projects, label: p.name) { CollabSettingsView(projectId: p.id, projectName: p.name) }
                        }
                    }
                } else if projects == nil {
                    ProgressView().padding(.top, 24)
                }
            }
            .padding(.horizontal, 16)
        }
        .task { projects = (try? await session.api.listProjects()) ?? [] }
    }
}
