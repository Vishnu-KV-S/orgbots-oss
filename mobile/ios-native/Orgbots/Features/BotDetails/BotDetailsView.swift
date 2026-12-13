import SwiftUI

/// Who a bot is and what it may do: the phone's version of the web's details pane.
/// Its robot head stands at the top, live — tap it and it reacts — and everything the
/// web lets you set up is one tap away: the brief, routines, memory, the team's files,
/// approvals, its look, who can use it.
struct BotDetailsView: View {
    let bot: Bot
    /// What the head is doing as the screen opens: the conversation's mood.
    var mood: String = "idle"
    /// Called once the bot is deleted; by default the screen closes. A conversation that
    /// pushed this screen can pass this to leave as well.
    var onDeleted: (() -> Void)? = nil
    /// Called with the copy once it is made; by default its conversation opens.
    var onDuplicated: ((Bot) -> Void)? = nil

    init(bot: Bot, mood: String = "idle", onDeleted: (() -> Void)? = nil, onDuplicated: ((Bot) -> Void)? = nil) {
        self.bot = bot
        self.mood = mood
        self.onDeleted = onDeleted
        self.onDuplicated = onDuplicated
        _current = State(initialValue: bot)
    }

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var current: Bot
    @State private var team: [Bot] = []
    @State private var busy = false
    @State private var error: String?
    @State private var editingProfile = false
    @State private var publishing = false
    @State private var confirmDelete = false
    /// Whether this agent's pushes are muted for the person; nil until known.
    @State private var muted: Bool?
    @State private var planLimit: String?
    @State private var showPlans = false
    @State private var duplicated: Bot?
    @State private var duplicating = false
    @State private var route: Route?
    @State private var models: [AiModel] = []
    @State private var pickingModel = false
    @State private var showHistory = false

    enum Route: Hashable, Identifiable {
        case brief, routines, skills, memory, files, rules, screen, look
        case chat(Bot)
        var id: Self { self }
    }

    var body: some View {
        let b = current
        let parent = team.first { $0.id == b.parentBotId }
        let helpers = team.filter { $0.parentBotId == b.id }
        BotDetailsPage(refresh: load) {
            header(b).riseIn()
            if let error {
                BotDetailsNotice(error).padding(.top, 16)
            }
            BotDetailsLabel("Job")
            BotDetailsRowGroup {
                BotDetailsNavRow(icon: .descriptionOutlined, label: "Brief", detail: b.mission.isEmpty ? "Give it a mission" : b.mission) { route = .brief }
                BotDetailsNavRow(icon: .schedule, label: "Routines", detail: "Work it does on a schedule or when something happens") { route = .routines }
                BotDetailsNavRow(icon: .skills, label: "Skills", detail: "How-tos it follows: its own and everyone’s") { route = .skills }
                BotDetailsNavRow(icon: .psychologyOutlined, label: "Memory", detail: memoryDetail(b.memoryCount)) { route = .memory }
                BotDetailsNavRow(icon: .folderOutlined, label: "Files", detail: "The drive its team shares") { route = .files }
            }
            BotDetailsLabel("Chats")
            BotDetailsRowGroup {
                BotDetailsNavRow(icon: .history, label: "Chat history", detail: "Earlier chats, and its threads with other agents") { showHistory = true }
                BotDetailsNavRow(icon: .models, label: "Model",
                                 value: models.first { $0.id == b.modelId }?.name ?? "Default") { pickingModel = true }
            }
            BotDetailsLabel("What it may do")
            BotDetailsRowGroup {
                BotDetailsSwitchRow(
                    icon: .verifiedUserOutlined, title: "Auto Review", detail: "A second model checks risky steps against what you asked.",
                    isOn: Binding(get: { current.autoReview }, set: { on in patch(["auto_review": .bool(on)]) { $0.autoReview = on } }),
                    disabled: busy
                )
                BotDetailsNavRow(icon: .rule, label: "Approval rules", detail: "Always allow, always ask or never") { route = .rules }
                BotDetailsSwitchRow(
                    icon: .notificationsOutlined, title: "Notifications",
                    detail: muted == true ? "Muted: its chat keeps everything, your phone stays quiet." : "Its replies and what it needs from you.",
                    isOn: Binding(get: { muted == false }, set: { on in setMuted(!on) }),
                    disabled: muted == nil
                )
                if session.mode == "members" && b.parentBotId == nil {
                    BotDetailsSwitchRow(
                        icon: .groupOutlined, title: "Share with the team", detail: "Every member can talk to it, approve a step and watch its screen.",
                        isOn: Binding(get: { current.visibility == "team" }, set: { on in
                            patch(["visibility": .string(on ? "team" : "private")]) { $0.visibility = on ? "team" : "private" }
                        }),
                        disabled: busy
                    )
                }
            }
            if parent != nil || !helpers.isEmpty {
                let members: [(role: String, bot: Bot)] = (parent.map { [("Reports to", $0)] } ?? []) + helpers.map { ("Helper", $0) }
                BotDetailsLabel("Team")
                BotDetailsRowGroup(inset: 72) {
                    ForEach(members, id: \.bot.id) { m in teamRow(m.role, m.bot) }
                }
            }
            BotDetailsLabel("Profile")
            BotDetailsRowGroup {
                BotDetailsNavRow(icon: .badgeOutlined, label: "Name, label and description") { editingProfile = true }
                if duplicating {
                    BotDetailsNavRow(icon: .copyAllOutlined, label: "Duplicate", action: nil, accessory: { ProgressView() })
                } else {
                    BotDetailsNavRow(icon: .copyAllOutlined, label: "Duplicate") { duplicate() }
                }
                // A helper comes with its lead; only a lead is published.
                if b.parentBotId == nil {
                    BotDetailsNavRow(icon: .public, label: "Publish to the gallery", detail: "Let anyone here start an agent like it") { publishing = true }
                }
                BotDetailsNavRow(icon: .deleteOutline, label: "Delete \(b.name)", danger: true) { confirmDelete = true }
            }
        }
        .task { await load() }
        .task { muted = (try? await session.api.mutedAgents()).map { $0.contains(current.id) } ?? false }
        .navigationDestination(item: $route) { route in
            switch route {
            case .brief: BotBriefView(bot: current)
            case .routines: RoutinesView(bot: current)
            case .skills: SkillsView()
            case .memory: BotMemoryView(bot: current)
            case .files: TeamFilesView(bot: current)
            case .rules: BotRulesView(bot: current)
            case .screen: LiveScreenView(bot: current)
            case .look: BotLookView(bot: current)
            case .chat(let other): ChatView(bot: other)
            }
        }
        .navigationDestination(item: $duplicated) { copy in ChatView(bot: copy) }
        .task { if let m = try? await ModelCatalog.load(session.api) { models = m } }
        .solidSheet(isPresented: $pickingModel) {
            ModelPickerView(models: models, modelId: current.modelId, effort: current.effort) { id, effort in
                pickingModel = false
                chooseModel(id, effort)
            }
            .presentationDetents([.medium, .large])
        }
        .solidSheet(isPresented: $showHistory) {
            // A chat reopened, started or deleted here: its conversation starts over when
            // shown again (it listens for `chatsChanged`).
            ChatHistorySheet(bot: current) { _ in showHistory = false }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .solidSheet(isPresented: $editingProfile) {
            BotProfileSheet(bot: current) { fields in
                editingProfile = false
                patch(fields) { b in
                    b.name = fields["name"].string
                    b.label = fields["label"].string
                    b.description = fields["description"].string
                }
            }
        }
        .solidSheet(isPresented: $publishing) {
            BotPublishSheet(bot: current) { status in
                publishing = false
                session.say(status == "published" ? "\(current.name) is in the gallery" : "Sent for approval: an admin publishes it to the gallery")
            }
        }
        .solidSheet(isPresented: $showPlans) { NavigationStack { BillingScreen() } }
        .confirmationDialog("Delete \(current.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its conversation, memory and routines go with it. Helpers move up a level.")
        }
        .alert("Your plan’s limit", isPresented: Binding(get: { planLimit != nil }, set: { if !$0 { planLimit = nil } })) {
            Button("Not now", role: .cancel) {}
            Button("Upgrade") { showPlans = true }
        } message: {
            Text(planLimit ?? "")
        }
    }

    // MARK: the head

    private func header(_ b: Bot) -> some View {
        VStack(spacing: 0) {
            Bot3D(botId: b.id, appearance: b.appearance, mood: b.working ? "thinking" : mood, size: 200, interactive: true)
            Text(b.name)
                .font(.system(size: 26, weight: .heavy))
                .tracking(-0.4)
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.center)
            let line = [b.label, b.description].filter { !$0.isEmpty }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(Palette.textDim)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            HStack(spacing: 8) {
                BotDetailsAction(icon: .chatBubbleOutline, label: "Message") { dismiss() }
                BotDetailsAction(icon: .desktopWindowsOutlined, label: "Screen") { route = .screen }
                BotDetailsAction(icon: b.pinned ? .pushPin : .pushPinOutlined, label: b.pinned ? "Unpin" : "Pin") {
                    patch(["pinned": .bool(!b.pinned)]) { $0.pinned.toggle() }
                }
                BotDetailsAction(icon: .paletteOutlined, label: "Look") { route = .look }
            }
            .frame(maxWidth: 380)
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity)
    }

    /// Who it reports to, or a helper of its: the head, moving, and the role.
    private func teamRow(_ role: String, _ other: Bot) -> some View {
        Button {
            Haptic.tap()
            route = .chat(other)
        } label: {
            HStack(spacing: 16) {
                BotAvatar(bot: other, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(other.name).font(.system(size: 16.5)).tracking(-0.2).foregroundStyle(Palette.text).lineLimit(1)
                    Text(other.working ? "\(role) · working" : role).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                }
                Spacer(minLength: 8)
                Icon(.chevronRight, size: 24).foregroundStyle(Palette.textFaint)
            }
            .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
    }

    private func memoryDetail(_ count: Int?) -> String {
        guard let count else { return "What it has learned" }
        return count == 1 ? "1 thing it remembers" : "\(count) things it remembers"
    }

    // MARK: actions

    private func load() async {
        do {
            let all = try await session.api.listBots()
            current = all.first { $0.id == current.id } ?? current
            team = all
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    /// Change the bot: shown at once, then saved, then read back.
    /// Mute this agent's pushes for the person (or hear them again); its chat is untouched.
    private func setMuted(_ on: Bool) {
        let before = muted
        muted = on
        Task {
            do { try await session.api.setMuted(current.id, on) } catch {
                muted = before
                session.say("Couldn’t change notifications: \(error.localizedDescription)")
            }
        }
    }

    private func chooseModel(_ id: String?, _ effort: String?) {
        guard id != current.modelId || effort != current.effort else { return }
        let before = current
        current.modelId = id
        current.effort = effort
        Task {
            do { try await session.api.chooseModel(current.id, modelId: id, effort: effort) } catch {
                current = before
                session.say(error.localizedDescription)
            }
        }
    }

    private func patch(_ fields: JSON, _ local: (inout Bot) -> Void) {
        Haptic.tap()
        local(&current)
        busy = true
        error = nil
        Task {
            do {
                try await session.api.updateBot(current.id, fields)
            } catch {
                self.error = error.localizedDescription
            }
            await load()
            busy = false
        }
    }

    private func duplicate() {
        duplicating = true
        Task {
            do {
                let copy = try await session.api.duplicateBot(current.id)
                if let onDuplicated { onDuplicated(copy) } else { duplicated = copy }
            } catch {
                self.error = error.localizedDescription
                // The plan's agent limit: say so, with a way to the plans.
                if (error as? APIError)?.status == 402 { planLimit = error.localizedDescription }
            }
            duplicating = false
        }
    }

    private func delete() {
        Task {
            do {
                try await session.api.deleteBot(current.id)
                Haptic.success()
                if let onDeleted { onDeleted() } else { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// One of the four buttons under the head: a small card on the page's grey.
private struct BotDetailsAction: View {
    var icon: Ic
    var label: String
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            VStack(spacing: 6) {
                Icon(icon, size: 22)
                Text(label).font(.system(size: 13)).lineLimit(1)
            }
            .foregroundStyle(Palette.text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12).padding(.horizontal, 4)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
        .background(BotDetailsGround.card)
        .clipShape(.rect(cornerRadius: Radii.lg, style: .continuous))
    }
}

/// The bot's name, label and description.
private struct BotProfileSheet: View {
    let bot: Bot
    var onSave: (JSON) -> Void
    @State private var name: String
    @State private var label: String
    @State private var description: String

    init(bot: Bot, onSave: @escaping (JSON) -> Void) {
        self.bot = bot
        self.onSave = onSave
        _name = State(initialValue: bot.name)
        _label = State(initialValue: bot.label)
        _description = State(initialValue: bot.description)
    }

    private func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        BotDetailsSheet {
            BotDetailsLabel("Name")
            TextField("Name", text: $name)
                .botDetailsField()
                .onChange(of: name) { _, v in if v.count > 60 { name = String(v.prefix(60)) } }
            BotDetailsLabel("Label")
            TextField("Label", text: $label, prompt: botDetailsHint("e.g. Research"))
                .botDetailsField()
            BotDetailsLabel("Description")
            TextField("Description", text: $description, prompt: botDetailsHint("One line, shown in lists and search"), axis: .vertical)
                .lineLimit(2...4)
                .botDetailsField()
            BotDetailsPill(label: "Save", enabled: !trim(name).isEmpty) {
                onSave([
                    "name": .string(trim(name)),
                    "label": .string(trim(label)),
                    "description": .string(trim(description)),
                ])
            }
            .padding(.top, 16)
        }
    }
}

/// Publish an agent to the gallery: a snapshot of its setup, like a template file —
/// its brief, look, approval rules, routines, its own skills and helpers; never its
/// memories, conversations, sign-ins or files. An admin's goes straight in; anyone
/// else's waits for an admin. Calls back with `published` or `pending`.
private struct BotPublishSheet: View {
    let bot: Bot
    var onSent: (String) -> Void
    @Environment(Session.self) private var session
    @State private var shelf: String
    @State private var blurb = ""
    @State private var busy = false
    @State private var error: String?

    /// The gallery's project-level shelves, as `org/catalogue.py` names them (Teams is
    /// for templates that bring helpers, and the server files a lead there itself).
    private static let projectShelves = [("research", "Research"), ("work", "Work"), ("growth", "Growth"), ("personal", "Personal"), ("advanced", "Advanced")]
    /// The main-level shelves: a main agent is published to one of these, and a project
    /// agent never is — a template's level is its shelf's.
    private static let mainShelves = [("command", "Command center"), ("oversight", "Oversight"), ("knowledge", "Knowledge")]

    init(bot: Bot, onSent: @escaping (String) -> Void) {
        self.bot = bot
        self.onSent = onSent
        _shelf = State(initialValue: bot.isMain ? "command" : "work")
    }

    private var shelves: [(String, String)] { bot.isMain ? Self.mainShelves : Self.projectShelves }

    var body: some View {
        BotDetailsSheet {
            Text("Publish to the gallery")
                .font(.system(size: 21, weight: .bold)).foregroundStyle(Palette.text)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("Let anyone in your organization start an agent like \(bot.name) from New agent: its brief, look, approval rules, routines, its own skills and its helpers. Never its memories, conversations, sign-ins or files. An admin approves it before others see it.")
                .font(.system(size: 14)).lineSpacing(4)
                .foregroundStyle(Palette.textDim)
                .padding(.top, 8)
            BotDetailsLabel("Shelf")
            BotDetailsFlow {
                ForEach(shelves, id: \.0) { key, name in
                    BotDetailsChip(label: name, selected: shelf == key) { shelf = key }
                }
            }
            BotDetailsLabel("One line on its card")
            TextField("One line on its card", text: $blurb, prompt: botDetailsHint(bot.description.isEmpty ? "What it does, in a few words" : bot.description))
                .textInputAutocapitalization(.sentences)
                .botDetailsField()
                .onChange(of: blurb) { _, v in if v.count > 200 { blurb = String(v.prefix(200)) } }
            if let error {
                BotDetailsNotice(error).padding(.top, 12)
            }
            BotDetailsPill(label: "Publish", busy: busy) { Task { await send() } }
                .padding(.top, 16)
        }
    }

    private func send() async {
        busy = true
        error = nil
        do {
            let card = try await session.api.publishTemplate(botId: bot.id, category: shelf, blurb: blurb.trimmingCharacters(in: .whitespacesAndNewlines))
            Haptic.success()
            onSent(card["status"].stringOrNil ?? "pending")
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}
