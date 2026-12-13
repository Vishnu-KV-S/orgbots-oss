import Observation
import SwiftUI

/// A starting point: one of the server's gallery templates (`key` set), or — against a
/// server too old to have a gallery — one of the app's own few.
struct NewBotStart: Identifiable, Hashable {
    var key: String?
    var name, label, blurb, description, avatar: String
    var appearance: Json
    var mood: String?
    /// "2 skills · 1 routine": what a gallery template's kit brings.
    var kit: String
    var brief: JSON?
    /// Where a gallery template stands: published, pending (waiting for an admin) or hidden.
    var status: String
    var builtIn: Bool
    var publishedBy: String
    /// The gallery shelf it is on; "" for the custom start and the app's own few.
    var category: String

    var id: String { key.map { "gallery:\($0)" } ?? "app:\(name)" }

    static func kitLine(_ card: JSON) -> String {
        let kit = card["kit"]
        let team = card["team"].array.count
        func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        return [
            team > 0 ? count(team, "helper", "helpers") : nil,
            kit["skills"].int > 0 ? count(kit["skills"].int, "skill", "skills") : nil,
            kit["routines"].int > 0 ? count(kit["routines"].int, "routine", "routines") : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    init(card: JSON) {
        key = card["key"].string
        name = card["name"].string
        label = card["label"].string
        blurb = card["blurb"].string
        description = card["description"].string
        avatar = card["avatar"].string
        appearance = card["appearance"].isObject ? card["appearance"].object : Look.presets.first { $0.name == "Telly" }!.look
        mood = card["mood"].stringOrNil
        kit = Self.kitLine(card)
        brief = nil
        status = card["status"].stringOrNil ?? "published"
        builtIn = card["built_in"].boolOrNil != false
        publishedBy = card["published_by_name"].string
        category = card["category"].string
    }

    init(key: String? = nil, name: String, label: String, blurb: String, description: String, avatar: String,
         appearance: Json, mood: String? = nil, brief: JSON?) {
        self.key = key; self.name = name; self.label = label; self.blurb = blurb; self.description = description
        self.avatar = avatar; self.appearance = appearance; self.mood = mood; kit = ""; self.brief = brief
        status = "published"; builtIn = true; publishedBy = ""; category = ""
    }

    /// A blank start: the person writes who the agent is and what it is for.
    static func custom(_ level: String) -> NewBotStart {
        NewBotStart(
            name: "Custom agent", label: "",
            blurb: level == "main" ? "Start from scratch: an agent above all of your projects" : "Start from scratch: an agent for this project",
            description: "", avatar: "", appearance: Look.random("custom-\(level)"), mood: "thinking",
            brief: ["mission": ""]
        )
    }

    /// The app's own few, for a server with no gallery — the web app's templates.
    static let builtIns: [NewBotStart] = {
        func preset(_ name: String) -> Json { Look.presets.first { $0.name == name }!.look }
        func brief(_ mission: String, duties: [String] = [], boundaries: [String] = [], style: String = "", escalation: String = "") -> JSON {
            ["mission": .string(mission), "duties": JSON(duties), "boundaries": JSON(boundaries), "style": .string(style),
             "escalation": .string(escalation), "notes": ""]
        }
        return [
            NewBotStart(
                name: "Researcher", label: "Web research", blurb: "Find and compare information, with sources",
                description: "Finds, reads and compares sources on the web, and reports back with links.", avatar: "🔎",
                appearance: preset("Orbit"),
                brief: brief(
                    "Answer my research questions with well-sourced, current information.",
                    duties: ["Find and read primary sources", "Compare options with their trade-offs", "Report back with links for every claim"],
                    style: "Short, table-like lists. Lead with the answer.",
                    escalation: "Ask me when sources disagree on something that matters."
                )
            ),
            NewBotStart(
                name: "Shopper", label: "Price hunter", blurb: "Compare products and prices across stores",
                description: "Searches stores for products, compares prices and availability.", avatar: "🛒",
                appearance: preset("Cubey"),
                brief: brief(
                    "Find the best price for what I want to buy.",
                    duties: ["Search several stores", "Check availability and delivery", "Report the store, price and link"],
                    boundaries: ["Never place an order or enter payment details without asking me first"]
                )
            ),
            NewBotStart(
                name: "Inbox assistant", label: "Email & messages", blurb: "Triage and draft replies in web mail",
                description: "Reads and drafts messages in web mail once you have signed in for it.", avatar: "✉️",
                appearance: preset("Beacon"),
                brief: brief(
                    "Keep my inbox under control.",
                    duties: ["Triage new mail by urgency", "Draft replies to what needs one"],
                    boundaries: ["Never send anything without my approval"],
                    style: "Drafts are short and in my voice."
                )
            ),
            NewBotStart(
                name: "Social manager", label: "Social media", blurb: "Watch mentions and draft posts",
                description: "Monitors mentions and drafts posts for your social accounts.", avatar: "📣",
                appearance: preset("Telly"),
                brief: brief(
                    "Look after my social media presence.",
                    duties: ["Watch mentions and replies", "Draft posts for my approval"],
                    boundaries: ["Never post publicly without asking me first"]
                )
            ),
            // A blank bot's row shows a head of its own.
            NewBotStart(
                name: "Assistant", label: "", blurb: "A blank agent you shape yourself", description: "", avatar: "🤖",
                appearance: Look.random("assistant"), brief: brief("")
            ),
        ]
    }()
}

/// What each template's head is doing on its row, so the list is alive and shows off what
/// the heads can do.
private let newBotCardMoods = ["browsing", "thinking", "typing", "speaking", "happy"]

enum NewBotRoute: Hashable { case designer(String), animations, feelings, billing, describe }

/// The state of hiring a bot: the gallery, the start picked, and what the person wrote.
@Observable
final class NewBotModel {
    let level: String
    let projectId: String?

    /// The starting points; nil while the gallery loads.
    var starts: [NewBotStart]?
    /// The gallery's shelves at this level, in order: id and label.
    var shelves: [(id: String, label: String)] = []
    /// Owners and admins approve, hide and remove gallery templates.
    var canReview = false

    var chosenId: String?
    var look: Json = [:]
    var mood = "happy"
    var name = ""
    var label = ""
    var description = ""
    var mission = ""
    /// The chat that drafts a custom agent, kept while the person goes back and forth.
    var draftChat: [(user: Bool, text: String)] = []
    var draftReady = false
    var draftQuestions: [AskQuestion] = []
    /// The saved draft this chat is kept in (`AgentDrafts`), once something was said.
    var draftId: String?
    /// Discarded, or made into an agent: never saved again.
    var draftDone = false
    /// Who is signed in: their drafts are theirs alone.
    var owner = ""
    /// The chosen template's brief: a gallery one's once its kit has loaded.
    var brief: JSON?
    /// The chosen gallery template's kit, and what the person switched off in it.
    var kit: JSON?
    var choices = NewBotKitChoices()
    var loadingKit = false
    var reviewing = false
    var busy = false
    var error: String?

    init(level: String, projectId: String?) {
        self.level = level
        self.projectId = projectId
    }

    var chosen: NewBotStart? { chosenId.flatMap { id in starts?.first { $0.id == id } } }

    /// Something said to the assistant that would be lost on closing.
    var hasDraftProgress: Bool { draftChat.contains { $0.user } }

    /// Keep the described agent on the phone: the chat and what is drafted so far.
    func saveDraft() {
        guard hasDraftProgress, !draftDone else { return }
        let id = draftId ?? UUID().uuidString
        draftId = id
        AgentDrafts.save(AgentDraft(
            id: id, owner: owner, level: level, projectId: projectId, updated: .now,
            name: name, label: label, description: description, mission: mission,
            brief: brief.flatMap { String(data: $0.encoded(), encoding: .utf8) },
            look: String(data: JSON.object(look).encoded(), encoding: .utf8),
            chat: draftChat.map { AgentDraft.Line(user: $0.user, text: $0.text) },
            ready: draftReady
        ))
    }

    /// Throw this draft away.
    func discardDraft() {
        if let draftId { AgentDrafts.remove(draftId) }
        draftId = nil
        draftDone = true
    }

    /// The custom start: the only one an agent is described for in a chat.
    func isCustom(_ start: NewBotStart?) -> Bool {
        guard let start else { return false }
        return start.key == nil && start.name == NewBotStart.custom(level).name
    }

    /// Put the chat aside (kept in its draft if anything was said) and start with none:
    /// another starting point was picked, or the draft was deleted from the list.
    func setDraftAside() {
        saveDraft()
        draftChat = []
        draftReady = false
        draftQuestions = []
        draftId = nil
        draftDone = false
    }

    /// Pick a saved draft back up: the custom start, with the chat and the draft restored.
    /// Returns the start's id, for the designer.
    func resume(_ d: AgentDraft) -> String {
        // The one open now, if any, is kept before another takes its place.
        if draftId != d.id { saveDraft() }
        let start = starts?.first { $0.key == nil && $0.name == NewBotStart.custom(level).name } ?? NewBotStart.custom(level)
        choose(start)
        draftId = d.id
        draftDone = false
        name = d.name
        label = d.label
        description = d.description
        mission = d.mission
        if let text = d.brief, let b = try? JSON.parse(Data(text.utf8)) { brief = b }
        if let text = d.look, let l = try? JSON.parse(Data(text.utf8)), l.isObject { look = l.object }
        draftChat = d.chat.map { ($0.user, $0.text) }
        draftReady = d.ready
        draftQuestions = []
        return start.id
    }

    /// Whether Create can be pressed: a name, the kit loaded, a template that is in the
    /// gallery (one waiting for approval, or hidden, cannot be used), nothing in flight.
    var ready: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loadingKit && !busy && chosen?.status == "published"
    }

    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The starts in runs by shelf — they are already in shelf order — each run with its
    /// shelf's name ("" for the custom start and the app's own few).
    var sections: [(title: String, starts: [(index: Int, start: NewBotStart)])] {
        var out: [(title: String, starts: [(index: Int, start: NewBotStart)])] = []
        for (i, s) in (starts ?? []).enumerated() {
            let title = shelves.first { $0.id == s.category }?.label ?? ""
            if out.isEmpty || out[out.count - 1].title != title { out.append((title, [])) }
            out[out.count - 1].starts.append((i, s))
        }
        return out
    }

    func load(_ api: API) async {
        var list: [NewBotStart]
        var review = false
        var shelves: [(id: String, label: String)] = []
        do {
            // The server sends what this person may see at this level: everything to an
            // admin, else what is published and their own that waits for approval.
            let gallery = try await api.catalogue(level: level)
            list = gallery.templates.map(NewBotStart.init(card:))
            review = gallery.canReview
            shelves = gallery.categories.map { ($0["id"].string, $0["label"].string) }
            // Shelf by shelf, in the server's order; a template keeps its place on its shelf.
            let order = shelves.map(\.id)
            func rank(_ t: NewBotStart) -> Int { order.firstIndex(of: t.category) ?? order.count }
            list = list.enumerated().sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map(\.element)
            if list.isEmpty { list = NewBotStart.builtIns }
        } catch is CancellationError {
            return
        } catch {
            // An older server has no gallery: the app's own few, made the old way.
            list = NewBotStart.builtIns
        }
        starts = [NewBotStart.custom(level)] + list
        self.shelves = shelves
        canReview = review
    }

    /// Pick a starting point: the designer fills in from it at once.
    func choose(_ start: NewBotStart) {
        // A template isn't described in the chat: any chat in progress waits in its draft,
        // and is neither shown with the template nor lost when the template is made.
        if !isCustom(start) && hasDraftProgress { setDraftAside() }
        chosenId = start.id
        // The custom start and the app's blank one get a head of their own.
        let blank = start.key == nil && (start.name == "Assistant" || start.label.isEmpty)
        look = blank ? Look.random(String(Date.now.timeIntervalSince1970)) : start.appearance
        mood = "happy"
        name = start.key == nil && start.label.isEmpty ? "" : start.name
        label = start.label
        description = start.description
        brief = start.brief
        mission = start.brief?["mission"].string ?? ""
        kit = nil
        choices = NewBotKitChoices()
        error = nil
        loadingKit = start.key != nil
    }

    /// A gallery template's kit and brief, as importing it will make it.
    func loadKit(_ start: NewBotStart, api: API) async {
        guard let key = start.key else { return }
        do {
            let loaded = try await api.catalogueTemplate(key)
            guard chosenId == start.id else { return }
            let b = loaded["template"]["brief"]
            brief = b.isObject ? b : [:]
            // The person may have started typing while the kit loaded; keep what they wrote.
            if mission.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { mission = b["mission"].string }
            kit = loaded
            loadingKit = false
        } catch {
            guard chosenId == start.id else { return }
            self.error = error.localizedDescription
            loadingKit = false
        }
    }

    /// An admin's say over the chosen gallery template: approve or show it (`published`),
    /// or take it out (`hidden`); or, with `remove`, drop one published here for good.
    /// False when it is gone from the gallery.
    func review(_ status: String, remove: Bool = false, api: API) async -> Bool {
        guard let key = chosen?.key, let id = chosenId else { return true }
        reviewing = true
        error = nil
        do {
            if remove {
                try await api.removeTemplate(key)
            } else {
                _ = try await api.reviewTemplate(key, status: status)
            }
            await load(api)
            reviewing = false
            // Back to the gallery when it is gone; else stay on it, as it now stands.
            if starts?.contains(where: { $0.id == id }) == true { return true }
            chosenId = nil
            return false
        } catch {
            self.error = error.localizedDescription
            reviewing = false
            return true
        }
    }

    func create(api: API) async throws -> Bot {
        guard let t = chosen else { throw APIError(message: "Pick a starting point", status: 0) }
        busy = true
        error = nil
        defer { busy = false }
        var b = brief?.object ?? [:]
        b["mission"] = .string(mission.trimmingCharacters(in: .whitespacesAndNewlines))
        let trimmed = { (s: String) in JSON.string(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        // A gallery bot goes through the import, with the person's edits over the
        // template's, so it arrives with its kit; an app template is made directly.
        if let key = t.key {
            var body: Json = [
                "catalog": .string(key), "name": trimmed(name), "label": trimmed(label),
                "description": trimmed(description), "appearance": .object(look), "brief": .object(b),
            ]
            body.merge(choices.toImport) { $1 }
            if let projectId { body["project_id"] = .string(projectId) }
            return try await api.importTemplate(.object(body))
        }
        var body: Json = [
            "name": trimmed(name), "label": trimmed(label), "description": trimmed(description),
            "avatar": .string(t.avatar), "appearance": .object(look), "brief": .object(b),
        ]
        if let projectId { body["project_id"] = .string(projectId) } else { body["kind"] = "main" }
        return try await api.createBot(.object(body))
    }
}

/// Hire a bot, as the web's "Create a new bot" does, in two steps: pick a starting point
/// from rows whose heads are alive, each in its own mood, then design its head with the
/// live designer and say who it is and what it's for.
///
/// The starting points are the server's gallery (`/v1/templates/catalogue`), the same one
/// the web app shows, and a gallery bot is made through the template import, so it comes
/// with its kit — skills, paused routines, approval rules — exactly as on the web.
/// Against a server too old to have a gallery, the app's own few are made the old way.
///
/// An agent is made at one of two levels. With no `projectId` it is a **main** agent,
/// above every project, picked from the gallery's main-level shelves; with one (or
/// `level: "project"`) it is a **project** agent made in that project, from the
/// project-level shelves. Either may start from scratch instead.
struct NewBotView: View {
    var level: String? = nil
    var projectId: String? = nil
    /// The project's name, for the introduction.
    var projectName: String? = nil
    var onCreated: (Bot) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var model: NewBotModel
    @State private var path: [NewBotRoute] = []
    /// Agents described here before and not made yet, newest first.
    @State private var drafts: [AgentDraft] = []
    @State private var confirmClose = false

    init(level: String? = nil, projectId: String? = nil, projectName: String? = nil, onCreated: @escaping (Bot) -> Void) {
        self.level = level
        self.projectId = projectId
        self.projectName = projectName
        self.onCreated = onCreated
        let resolved = level == "project" || projectId != nil ? "project" : "main"
        _model = State(initialValue: NewBotModel(level: resolved, projectId: projectId))
    }

    var body: some View {
        NavigationStack(path: $path) {
            templates
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            if model.hasDraftProgress { confirmClose = true } else { dismiss() }
                        } label: { Icon(.close) }
                            .accessibilityLabel("Close")
                    }
                }
                .navigationDestination(for: NewBotRoute.self) { route in
                    switch route {
                    case .designer:
                        NewBotDesigner(model: model, path: $path, onCreated: onCreated)
                    case .animations:
                        BotLookAnimationsPage(botId: "new-bot", look: model.look, mood: $model.mood)
                    case .feelings:
                        BotLookFeelingsPage(botId: "new-bot", look: model.look, mood: model.mood)
                    case .billing:
                        BillingScreen()
                    case .describe:
                        NewBotDescribe(model: model, path: $path)
                    }
                }
        }
        .presentationBackground(BotDetailsGround.page)
        // Mid-draft the sheet doesn't swipe away: closing asks first (as Mail does).
        .interactiveDismissDisabled(model.hasDraftProgress)
        .confirmationDialog("Keep this agent as a draft?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Keep draft") {
                model.saveDraft()
                dismiss()
            }
            Button("Discard", role: .destructive) {
                model.discardDraft()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A kept draft is here next time, under Continue a draft.")
        }
        .task {
            model.owner = session.me?.id ?? ""
            drafts = AgentDrafts.for(level: model.level, projectId: model.projectId, owner: model.owner)
            if model.starts == nil { await model.load(session.api) }
        }
        // Back on the first page: the list shows what was just kept or made.
        .onChange(of: path.isEmpty) { _, top in
            if top { drafts = AgentDrafts.for(level: model.level, projectId: model.projectId, owner: model.owner) }
        }
        // However the sheet goes, a draft in progress is kept.
        .onDisappear { model.saveDraft() }
    }

    /// The agents described here before and not made yet: tap to carry on, hold to delete.
    @ViewBuilder private var draftsSection: some View {
        if !drafts.isEmpty {
            Text("Continue a draft").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.textDim)
                .padding(.horizontal, 6).padding(.bottom, 8)
            BotDetailsRowGroup {
                ForEach(drafts) { d in
                    Button {
                        Haptic.tap()
                        let start = model.resume(d)
                        path = [.designer(start), .describe]
                    } label: {
                        HStack(spacing: 12) {
                            BotAvatar(botId: "draft-\(d.id)", appearance: d.look.flatMap { try? JSON.parse(Data($0.utf8)) } ?? [:],
                                      mood: d.ready ? "happy" : "thinking", size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.title).font(.system(size: 16.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                                Text([d.ready ? "Ready to review" : "In progress", timeAgo(d.updated)].joined(separator: " · "))
                                    .font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Icon(.arrowForwardIosRounded, size: 14).foregroundStyle(Palette.textFaint)
                        }
                        .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 10)
                        .frame(minHeight: 64)
                        .contentShape(.rect)
                    }
                    .buttonStyle(BotDetailsRowPress())
                    .contextMenu {
                        Button(role: .destructive) {
                            if model.draftId == d.id {
                                model.draftDone = true
                                model.setDraftAside()
                            }
                            AgentDrafts.remove(d.id)
                            withAnimation(.smooth) { drafts.removeAll { $0.id == d.id } }
                        } label: { Label { Text("Delete draft") } icon: { Icon(.deleteOutline) } }
                    }
                }
            }
            .padding(.bottom, 18)
        }
    }

    private var templates: some View {
        BotDetailsPage(model.level == "main" ? "New main agent" : "New project agent", horizontal: 16, refresh: { await model.load(session.api) }) {
            Text(model.level == "main"
                ? "A main agent works above all of your projects: it understands the whole of your work, reads every project agent and hands them work. Project agents cannot reach it. Start from one of these; everything is editable later."
                : "A project agent works inside \(projectName ?? "this project"): it sees this project and its teams, and nothing above it. Start from one of these; everything is editable later.")
                .font(.system(size: 15)).lineSpacing(4)
                .foregroundStyle(Palette.textDim)
                .padding(.horizontal, 6).padding(.bottom, 16)
            draftsSection
            if model.starts == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                // A list per shelf, as iOS's settings are: each starting point a row, its
                // head alive, under its shelf's name.
                ForEach(Array(model.sections.enumerated()), id: \.offset) { _, shelf in
                    if !shelf.title.isEmpty {
                        Text(shelf.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.textDim)
                            .padding(.horizontal, 6).padding(.top, 18).padding(.bottom, 8)
                    }
                    BotDetailsRowGroup {
                        ForEach(shelf.starts, id: \.start.id) { item in
                            templateRow(item.start, index: item.index)
                                .riseIn(item.index)
                        }
                    }
                }
            }
        }
    }

    private func templateRow(_ t: NewBotStart, index: Int) -> some View {
        let line = [
            t.status == "pending" ? "Waiting for approval" : nil,
            t.status == "hidden" ? "Hidden" : nil,
            t.kit.isEmpty ? nil : t.kit,
        ].compactMap { $0 }.joined(separator: " · ")
        return Button {
            Haptic.tap()
            model.choose(t)
            path = [.designer(t.id)]
            Task { await model.loadKit(t, api: session.api) }
        } label: {
            HStack(spacing: 12) {
                BotAvatar(
                    botId: "tpl-\(t.key ?? t.name)", appearance: .object(t.appearance),
                    // A gallery template acts out its own mood; the app's own take turns.
                    mood: t.mood ?? newBotCardMoods[index % newBotCardMoods.count], size: 52
                )
                VStack(alignment: .leading, spacing: 0) {
                    Text(t.name).font(.system(size: 16.5, weight: .medium)).foregroundStyle(Palette.text)
                    Text(t.blurb).font(.system(size: 14)).lineSpacing(1.5).foregroundStyle(Palette.textDim)
                    if !line.isEmpty {
                        Text(line).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint).lineLimit(1)
                            .padding(.top, 3)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Icon(.arrowForwardIosRounded, size: 14).foregroundStyle(Palette.textFaint)
            }
            .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 10)
            .frame(minHeight: 72)
            .contentShape(.rect)
        }
        .buttonStyle(BotDetailsRowPress())
    }
}

/// The second step: design its head, say who it is and what it is for, read its kit.
struct NewBotDesigner: View {
    @Bindable var model: NewBotModel
    @Binding var path: [NewBotRoute]
    var onCreated: (Bot) -> Void

    @Environment(Session.self) private var session
    @State private var confirmRemove = false
    @State private var planLimit: String?
    @State private var created = 0

    var body: some View {
        BotDetailsPage("Design \(model.displayName.isEmpty ? "your agent" : model.displayName)", horizontal: 16) {
            if model.chosen?.key == nil && (model.chosen?.label.isEmpty ?? false) {
                describeCard
            }
            BotLookDesigner(
                botId: "new-bot", look: $model.look, mood: $model.mood, previewSize: 170,
                onAnimations: { path.append(.animations) },
                onFeelings: { path.append(.feelings) }
            )

            label("About it")
            BotDetailsRowGroup(inset: 16) {
                field("Name", $model.name)
                field("Label", $model.label, hint: "e.g. Research")
                field("Description", $model.description, hint: "One line, shown in lists")
            }

            label("What is it for?")
            BotDetailsCard {
                TextField("Mission", text: $model.mission, prompt: botDetailsHint("e.g. Keep an eye on competitor pricing and tell me when it changes."), axis: .vertical)
                    .lineLimit(3...8)
                    .lineSpacing(4)
                    .font(.system(size: 16))
                    .foregroundStyle(Palette.text)
                    .textInputAutocapitalization(.sentences)
                    .padding(16)
            }
            Text("Its main instruction. Responsibilities, working style and when to ask can be added in its details later — and it keeps its brief up to date itself.")
                .font(.system(size: 13)).lineSpacing(3)
                .foregroundStyle(Palette.textDim)
                .padding(.horizontal, 6).padding(.top, 8)

            if let start = model.chosen, start.key != nil, start.status != "published" || model.canReview {
                galleryReview(start)
            }

            if let kit = model.kit {
                NewBotKitReview(kit: kit, choices: $model.choices)
            } else if model.loadingKit {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
            }

            if let error = model.error {
                BotDetailsNotice(error).padding(.top, 20)
            }
            BotDetailsPill(
                label: "Create \(model.displayName.isEmpty ? "bot" : model.displayName)",
                busy: model.busy || model.loadingKit, enabled: model.ready
            ) { Task { await create() } }
                .padding(.top, model.error == nil ? 20 : 12)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await create() } } label: { Icon(.check) }
                    .accessibilityLabel("Create agent")
                    .disabled(!model.ready)
            }
        }
        .confirmationDialog(
            "Remove \(model.chosen?.name ?? "") from the gallery?", isPresented: $confirmRemove, titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { Task { await review("", remove: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Agents already made from it stay as they are.")
        }
        .alert("Your plan’s limit", isPresented: Binding(get: { planLimit != nil }, set: { if !$0 { planLimit = nil } })) {
            Button("Not now", role: .cancel) {}
            Button("Upgrade") { path.append(.billing) }
        } message: {
            Text(planLimit ?? "")
        }
        .sensoryFeedback(.success, trigger: created)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            .padding(.horizontal, 6).padding(.top, 20).padding(.bottom, 8)
    }

    /// A field as a row of a grouped form: its name on the left, what you type beside it.
    private func field(_ name: String, _ text: Binding<String>, hint: String? = nil) -> some View {
        HStack(spacing: 0) {
            Text(name).font(.system(size: 16)).foregroundStyle(Palette.text)
                .padding(.leading, 16)
                .frame(width: 120, alignment: .leading)
            TextField(name, text: text, prompt: hint.map { botDetailsHint($0) })
                .font(.system(size: 16))
                .foregroundStyle(Palette.text)
                .textInputAutocapitalization(.sentences)
                .padding(.vertical, 15).padding(.trailing, 16)
        }
        .frame(minHeight: 52)
    }

    /// Where a gallery template stands, and an admin's say over it — the web's
    /// `GalleryReview`: approve one that waits, hide one (a built-in one included) or show
    /// it again, remove one somebody published. Anyone else sees only that theirs waits.
    @ViewBuilder private func galleryReview(_ start: NewBotStart) -> some View {
        let canReview = model.canReview
        let who = start.builtIn ? "Ships with Orgbots"
            : !start.publishedBy.isEmpty ? "Published by \(start.publishedBy)" : "Published here"
        let state: String = switch start.status {
        case "pending" where canReview:
            "Waiting for your approval. Read its kit below: once approved, everyone can start an agent from it, and its skills arrive ready."
        case "pending": "Waiting for an admin’s approval. Nobody else sees it until then, and it can’t be used yet."
        case "hidden": "Hidden from the gallery. Only admins see it."
        default: "In the gallery for everyone."
        }
        let title = switch start.status {
        case "pending": "Gallery · waiting"
        case "hidden": "Gallery · hidden"
        default: "Gallery"
        }
        BotDetailsLabel(title)
        BotDetailsCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(who). \(state)").font(.system(size: 14)).lineSpacing(3).foregroundStyle(Palette.textDim)
                if canReview {
                    if start.status == "pending" {
                        BotDetailsPill(label: "Approve and publish", busy: model.reviewing) { Task { await review("published") } }
                    }
                    if start.status == "hidden" {
                        BotDetailsPill(label: "Show in the gallery", kind: .secondary, busy: model.reviewing) { Task { await review("published") } }
                    }
                    if start.status == "published" {
                        BotDetailsPill(label: "Hide from the gallery", kind: .secondary, busy: model.reviewing) { Task { await review("hidden") } }
                    }
                    if !start.builtIn {
                        BotDetailsPill(label: "Remove", kind: .danger, enabled: !model.reviewing) { confirmRemove = true }
                    }
                }
            }
            .padding(16)
        }
    }

    private func review(_ status: String, remove: Bool = false) async {
        let stays = await model.review(status, remove: remove, api: session.api)
        if !stays { path = [] }
    }

    /// For a custom agent: describe it in a chat and the assistant fills this in.
    private var describeCard: some View {
        Button {
            Haptic.tap()
            path.append(.describe)
        } label: {
            HStack(spacing: 14) {
                BotAvatar(botId: "assistant", appearance: [:], mood: "happy", size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.draftChat.isEmpty ? "Describe it in a chat" : "Carry on the chat")
                        .font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Palette.text)
                    Text("Say what you need and the assistant sets up its name, job and rules for you.")
                        .font(.system(size: 13.5)).foregroundStyle(Palette.textDim).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Icon(.chevronRight, size: 16).foregroundStyle(Palette.textFaint)
            }
            .padding(16)
            .background(Palette.bg, in: .rect(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
        }
        .buttonStyle(PressScale())
        .padding(.bottom, 8)
    }

    private func create() async {
        guard model.ready else { return }
        do {
            let bot = try await model.create(api: session.api)
            // Made from the chat: its draft is done. (A template leaves any draft be.)
            if model.isCustom(model.chosen) { model.discardDraft() }
            created += 1
            onCreated(bot)
        } catch {
            withAnimation { model.error = error.localizedDescription }
            // The plan's agent limit: say so, with a way to the plans.
            if let e = error as? APIError, e.status == 402 { planLimit = e.message }
        }
    }
}


/// A custom agent described in a chat: the assistant (DeepSeek V4 Pro, on the server:
/// `POST /v1/drafts/agent`) asks what it needs and fills in the agent — name, label,
/// description, mission, and its brief's duties, boundaries, style and when to ask. Back
/// on the design page the person reviews it and creates the agent there.
struct NewBotDescribe: View {
    @Bindable var model: NewBotModel
    @Binding var path: [NewBotRoute]
    @Environment(Session.self) private var session
    @State private var thinking = false
    @State private var error: String?

    private var hasDraft: Bool { !(model.name + model.mission).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        DraftChat(
            title: "What should your agent do?",
            intro: "Say what you need help with, who it’s for and anything it must never do. I’ll set up its name, job and rules — you check them before it’s made.",
            ideas: [
                "Watch competitors' prices every morning and tell me what changed",
                "Answer customer emails in a friendly tone, but ask me before refunds",
                "Find and summarise new research papers on battery chemistry each week",
            ],
            placeholder: "Describe the agent",
            chat: model.draftChat, thinking: thinking, error: error, showDraft: hasDraft, questions: model.draftQuestions,
            onAsk: ask
        ) {
            draftCard
        }
        .background(BotDetailsGround.page.ignoresSafeArea())
        .navigationTitle("Describe your agent")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var draftCard: some View {
        let duties = model.brief?["duties"].strings ?? []
        let boundaries = model.brief?["boundaries"].strings ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.draftReady ? "Ready to review" : "Draft so far")
                    .font(.system(size: 12, weight: .semibold)).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(model.draftReady ? Palette.text : Palette.textFaint)
                Spacer()
                if model.draftReady { Icon(.checkCircleOutline, size: 16).foregroundStyle(Palette.text) }
            }
            HStack(spacing: 12) {
                BotAvatar(botId: "new-bot", appearance: .object(model.look), mood: "happy", size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name.isEmpty ? "Your agent" : model.name).font(.system(size: 19, weight: .semibold)).tracking(-0.3)
                    if !model.label.isEmpty { Text(model.label).font(.system(size: 14)).foregroundStyle(Palette.textDim) }
                }
            }
            if !model.mission.isEmpty { Text(model.mission).font(.system(size: 15)).foregroundStyle(Palette.text).lineSpacing(2) }
            if !duties.isEmpty { list("Does", duties) }
            if !boundaries.isEmpty { list("Never", boundaries) }
            Button {
                Haptic.tap()
                path.removeLast()
            } label: {
                Text("Review and create").font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(Palette.onAccent)
                    .background(Palette.accent, in: .capsule)
            }
            .buttonStyle(PressScale())
        }
        .padding(18)
        .background(Palette.bg, in: .rect(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textFaint)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(Palette.textFaint)
                    Text(item).foregroundStyle(Palette.textDim)
                }
                .font(.system(size: 14))
            }
        }
    }

    private func ask(_ text: String, _ modelId: String?, _ effort: String?) async -> Bool {
        error = nil
        model.draftChat.append((true, text))
        let asked = model.draftQuestions
        withAnimation(.smooth) { model.draftQuestions = [] }
        thinking = true
        defer {
            thinking = false
            // Kept after every turn: closing the sheet or the app loses nothing.
            model.saveDraft()
        }
        do {
            let d = try await session.api.draftAgent(messages: model.draftChat, name: model.name, label: model.label,
                                                     description: model.description, mission: model.mission,
                                                     modelId: modelId, effort: effort)
            model.draftChat.append((false, d["reply"].string.isEmpty ? "Here’s a draft to review." : d["reply"].string))
            withAnimation(.smooth(duration: 0.35)) {
                if !d["name"].string.isEmpty { model.name = d["name"].string }
                if !d["label"].string.isEmpty { model.label = d["label"].string }
                if !d["description"].string.isEmpty { model.description = d["description"].string }
                if !d["mission"].string.isEmpty { model.mission = d["mission"].string }
                var b = model.brief?.object ?? [:]
                for key in ["duties", "boundaries"] where !d[key].strings.isEmpty { b[key] = JSON(d[key].strings) }
                for key in ["style", "escalation"] where !d[key].string.isEmpty { b[key] = d[key] }
                model.brief = .object(b)
                model.draftReady = d["ready"].bool
                model.draftQuestions = AskQuestion.list(d["questions"])
            }
            if d["ready"].bool { Haptic.success() }
            return true
        } catch {
            self.error = error.localizedDescription
            if model.draftChat.last?.user == true { model.draftChat.removeLast() }
            model.draftQuestions = asked
            return false
        }
    }
}
