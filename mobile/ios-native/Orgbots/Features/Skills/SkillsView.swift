import SwiftUI

/// Who a skill is for, in a few words: "Every agent", "Scout", "Scout and 2 more".
func skillScopeLabel(_ skill: Skill, _ bots: [Bot]) -> String {
    if skill.botIds.isEmpty { return "Every agent" }
    let names = skill.botIds.compactMap { id in bots.first { $0.id == id }?.name }
    if names.isEmpty { return "An agent that was deleted" }
    return names.count <= 2 ? names.joined(separator: " and ") : "\(names[0]) and \(names.count - 1) more"
}

func skillSourceLabel(_ source: String) -> String {
    switch source {
    case "bot": "by an agent"
    case "template": "came with a template"
    case "demonstration": "from a demonstration"
    case "marketplace": "installed"
    default: "by you"
    }
}

/// The team's skills: written-down ways of doing a job that its agents follow, called
/// as `/name` in a message. Each is for every agent or for the agents it names; an
/// agent's prompt lists its own first. A skill written up from a demonstration starts as
/// a draft: read it, fix what was an accident of how you clicked, and mark it ready —
/// until then no agent is offered it. "Browse" installs ready-made ones.
struct SkillsView: View {
    /// The agent it was opened from, if any: the list can show only what it can use.
    var current: Bot? = nil

    @Environment(Session.self) private var session
    @State private var skills: [Skill]?
    @State private var market: [MarketSkill]?
    /// Every agent, to name who a skill is for and to pick them in the editor.
    @State private var bots: [Bot] = []
    @State private var only: Bool
    @State private var error: String?
    @State private var tab = 0
    @State private var query = ""
    @State private var installing: String?
    @State private var installedTick = 0
    @State private var opened: Skill?
    /// What the reading sheet asked for, done once it has closed.
    @State private var pending: SkillAction?
    @State private var editing: SkillEditTarget?
    @State private var deleting: Skill?

    private enum SkillAction { case ready(Skill), edit(Skill), delete(Skill) }

    init(current: Bot? = nil) {
        self.current = current
        _only = State(initialValue: current != nil)
    }

    private var shown: [Skill] {
        var list = skills ?? []
        if only, let current { list = list.filter { $0.isFor(current.id) } }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { $0.name.lowercased().contains(q) || $0.title.lowercased().contains(q) || $0.when.lowercased().contains(q) }
        }
        return list
    }

    var body: some View {
        SwiftUI.Group { if tab == 0 { yours } else { browse } }
            .safeAreaInset(edge: .top, spacing: 0) {
                Segments(labels: ["Yours", "Browse"], selected: $tab)
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
                    .frame(maxWidth: 720)
            }
            .settingsGroupedPage("Skills")
            .searchable(text: $query, prompt: tab == 0 ? "Search skills" : "Search the marketplace")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptic.tap()
                        editing = SkillEditTarget(skill: nil)
                    } label: { Icon(.add) }
                    .accessibilityLabel("New skill")
                }
            }
            .task { await load() }
            .onChange(of: tab) { if tab == 1 && market == nil { Task { await loadMarket() } } }
            .sensoryFeedback(.success, trigger: installedTick)
            .solidSheet(item: $opened, onDismiss: runPending) { s in
                SkillReadSheet(skill: s) { action in
                    switch action {
                    case "ready": pending = .ready(s)
                    case "edit": pending = .edit(s)
                    default: pending = .delete(s)
                    }
                    opened = nil
                }
            }
            .solidSheet(item: $editing) { target in
                SkillEditorView(skill: target.skill, bots: bots, current: current) {
                    editing = nil
                    Task { await load() }
                }
            }
            .confirmationDialog("Delete /\(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let s = deleting { Task { await delete(s) } } }
            } message: {
                Text("No agent will be able to use it.")
            }
    }

    private func page<C: View>(top: CGFloat = 4, @ViewBuilder _ content: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 16).padding(.top, top).padding(.bottom, 32)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
    }

    private var loading: some View {
        page {
            SwiftUI.Group {
                if let error { SettingsNotice(error) } else { ProgressView() }
            }
            .frame(maxWidth: .infinity)
            .padding(32)
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15)).lineSpacing(5)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.textFaint)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }

    // MARK: yours

    @ViewBuilder private var yours: some View {
        if let all = skills {
            let drafts = all.filter { $0.status == "draft" }.count
            page {
                VStack(alignment: .leading, spacing: 8) {
                    if let error { SettingsNotice(error) }
                    if drafts > 0 {
                        SettingsNotice("\(drafts) draft\(drafts == 1 ? "" : "s") to review — agents don’t use a draft until you mark it ready.", error: false)
                    }
                }
                if let current {
                    HStack(spacing: 8) {
                        SkillsChip(label: "All", selected: !only) { only = false }
                        SkillsChip(label: "\(current.name) can use", selected: only) { only = true }
                    }
                    .padding(.top, 8).padding(.bottom, 4)
                }
                if all.isEmpty {
                    quiet("No skills yet. Write one, browse ready-made ones, or show an agent how on its screen.")
                } else if shown.isEmpty, !query.isEmpty {
                    quiet("Nothing matches “\(query)”.")
                } else if shown.isEmpty, let current {
                    quiet("No skills are for \(current.name) yet.")
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                    Button {
                        Haptic.tap()
                        opened = s
                    } label: {
                        SkillRow(skill: s, scope: skillScopeLabel(s, bots))
                    }
                    .buttonStyle(SettingsRowPress())
                    .riseIn(i)
                    .contextMenu {
                        if s.status == "draft" {
                            Button { Task { await markReady(s) } } label: { Label { Text("Mark ready") } icon: { Icon(.check) } }
                        }
                        Button { editing = SkillEditTarget(skill: s) } label: { Label { Text("Edit") } icon: { Icon(.editOutlined) } }
                        Button(role: .destructive) { deleting = s } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
                    }
                }
            }
            .refreshable { await load() }
            .animation(.smooth, value: shown.map(\.id))
        } else {
            loading.refreshable { await load() }
        }
    }

    // MARK: browse

    @ViewBuilder private var browse: some View {
        if let market {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            let list = q.isEmpty ? market : market.filter { $0.title.lowercased().contains(q) || $0.name.lowercased().contains(q) || $0.blurb.lowercased().contains(q) }
            let categories = list.reduce(into: [(String, [MarketSkill])]()) { out, m in
                let c = m.category.isEmpty ? "Other" : m.category
                if let i = out.firstIndex(where: { $0.0 == c }) { out[i].1.append(m) } else { out.append((c, [m])) }
            }
            page(top: 0) {
                if let error { SettingsNotice(error).padding(.top, 4) }
                if list.isEmpty && !q.isEmpty { quiet("Nothing matches “\(query)”.") }
                ForEach(categories, id: \.0) { category, items in
                    SettingsSectionLabel(category)
                    ForEach(items) { m in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(m.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                            if !m.blurb.isEmpty {
                                Text(m.blurb).font(.system(size: 14)).lineSpacing(4).foregroundStyle(Palette.textDim)
                            }
                            if m.installed {
                                HStack(spacing: 6) {
                                    Icon(.check, size: 18)
                                    Text("Installed").font(.system(size: 16))
                                }
                                .foregroundStyle(Palette.textDim)
                                .padding(.top, 4)
                            } else {
                                SettingsWidePill(label: "Install", kind: .secondary, busy: installing == m.key,
                                                 enabled: installing == nil || installing == m.key) {
                                    Task { await install(m) }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsCard()
                        .padding(.bottom, 10)
                    }
                }
            }
            .refreshable { await loadMarket() }
        } else {
            loading.refreshable { await loadMarket() }
        }
    }

    // MARK: work

    private func load() async {
        do {
            async let s = session.api.listSkills()
            async let b = session.api.listBots()
            let (loaded, team) = try await (s, b)
            skills = loaded
            bots = team
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMarket() async {
        do {
            market = try await session.api.listMarketplace()
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func install(_ m: MarketSkill) async {
        installing = m.key
        do {
            _ = try await session.api.installSkill(m.key)
            installedTick += 1
            session.say("Installed /\(m.name)")
            async let a: Void = load()
            async let b: Void = loadMarket()
            _ = await (a, b)
        } catch {
            session.say("Couldn’t install: \(error.localizedDescription)")
        }
        installing = nil
    }

    private func markReady(_ s: Skill) async {
        do {
            _ = try await session.api.updateSkill(s.id, ["status": "ready"])
            session.say("Agents can use /\(s.name) now")
        } catch {
            session.say("Couldn’t change: \(error.localizedDescription)")
        }
        await load()
    }

    private func delete(_ s: Skill) async {
        do {
            try await session.api.deleteSkill(s.id)
        } catch {
            session.say("Couldn’t change: \(error.localizedDescription)")
        }
        await load()
    }

    private func runPending() {
        guard let action = pending else { return }
        pending = nil
        switch action {
        case .ready(let s): Task { await markReady(s) }
        case .edit(let s): editing = SkillEditTarget(skill: s)
        case .delete(let s): deleting = s
        }
    }
}

/// The skill to edit, or none for a new one: a sheet's item.
struct SkillEditTarget: Identifiable {
    let id = UUID()
    var skill: Skill?
}

/// A small choice chip (Flutter's `ChoiceChip`): filled when picked.
private struct SkillsChip: View {
    var label: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if selected { Icon(.check, size: 16) }
                Text(label).font(.system(size: 14, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(selected ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 14).frame(minHeight: 34)
            .background(selected ? Palette.accent : SettingsTone.card, in: .rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? .clear : Palette.lineStrong, lineWidth: 1)
            }
            .contentShape(.rect)
            .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SkillRow: View {
    let skill: Skill
    let scope: String

    var body: some View {
        let s = skill
        HStack(spacing: 16) {
            Icon(s.status == "draft" ? .editNote : .skills, size: 24)
                .foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title.isEmpty ? "/\(s.name)" : s.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                Text(parts.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textFaint)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Icon(.chevronRight, size: 24).foregroundStyle(Palette.textFaint)
        }
        .padding(.horizontal, 4).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(.rect)
    }

    private var parts: [String] {
        let s = skill
        var out = ["/\(s.name)"]
        if s.status == "draft" { out.append("Draft") }
        out.append(scope)
        out.append(skillSourceLabel(s.source))
        if s.useCount > 0 { out.append("used \(s.useCount)×") }
        return out
    }
}

/// A skill, read in full, with what can be done to it: `ready`, `edit` or `delete`.
private struct SkillReadSheet: View {
    let skill: Skill
    var onAction: (String) -> Void

    var body: some View {
        let s = skill
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(s.title.isEmpty ? "/\(s.name)" : s.title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Palette.text)
                Text(meta.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textFaint)
                    .padding(.top, 4)
                if s.status == "draft" && s.source == "demonstration" {
                    SettingsNotice("Written from a demonstration. Make the steps general (what to look for, not where you happened to click), then mark it ready.", error: false)
                        .padding(.top, 12)
                }
                part("When to use it", s.when)
                part("Inputs", s.inputs)
                if !s.steps.isEmpty {
                    SettingsSectionLabel("Steps")
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(s.steps.enumerated()), id: \.offset) { i, step in
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                Text("\(i + 1).").font(.system(size: 15)).foregroundStyle(Palette.textFaint).frame(width: 26, alignment: .leading)
                                Text(step).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Palette.text)
                            }
                        }
                    }
                }
                part("Checks", s.checks)
                part("Output", s.output)
                part("Approvals", s.approvals)

                VStack(spacing: 10) {
                    if s.status == "draft" {
                        SettingsWidePill(label: "Mark ready", icon: .check) { onAction("ready") }
                    }
                    SettingsWidePill(label: "Edit", icon: .editOutlined, kind: .secondary) { onAction("edit") }
                    SettingsWidePill(label: "Delete", icon: .deleteOutline, kind: .danger) { onAction("delete") }
                }
                .padding(.top, 20)
            }
            .textSelection(.enabled)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
        .presentationDetents([.fraction(0.75), .large])
        .presentationDragIndicator(.visible)
    }

    private var meta: [String] {
        var out = ["/\(skill.name)"]
        if skill.status == "draft" { out.append("Draft") }
        if !skill.updatedByName.isEmpty { out.append("edited by \(skill.updatedByName)") }
        out.append(timeAgo(skill.updatedAt))
        return out
    }

    @ViewBuilder private func part(_ title: String, _ text: String) -> some View {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SettingsSectionLabel(title)
            Text(text).font(.system(size: 15)).lineSpacing(5).foregroundStyle(Palette.text)
        }
    }
}
