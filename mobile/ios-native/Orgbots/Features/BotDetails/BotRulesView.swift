import SwiftUI

/// What an approval rule covers, in words, as `ui/features/bots/lib/rules.ts`.
let botRuleActions: [(key: String, name: String)] = [
    ("*", "Any action"),
    ("navigate", "Opening a page"),
    ("click", "Clicking"),
    ("type", "Typing"),
    ("select", "Choosing an option"),
    ("press", "Pressing a key"),
    ("upload", "Uploading files to a site"),
    ("paste", "Pasting"),
    ("download", "Downloading files"),
    ("point", "Clicking outside the page"),
    ("sign_in", "Signing in with a saved login"),
    ("run_command", "Running commands in the sandbox"),
    ("run_local", "Running commands on this computer"),
    ("use_connector", "Using a connected app"),
]

/// A rule's decision, in words.
let botRuleDecisions: [(key: String, name: String)] = [("allow", "Allow"), ("ask", "Ask first"), ("deny", "Never")]

/// When a bot asks before acting. By default it asks before anything consequential;
/// rules change that per action and site. Never beats ask, which beats allow.
struct BotRulesView: View {
    let bot: Bot
    @Environment(Session.self) private var session
    @State private var rules: [Rule]?
    @State private var error: String?
    @State private var review: Bool
    @State private var adding = false

    init(bot: Bot) {
        self.bot = bot
        _review = State(initialValue: bot.autoReview)
    }

    var body: some View {
        BotDetailsPage("Approvals", refresh: load) {
            Text("By default \(bot.name) asks before anything it judges consequential (orders, sending, posting, deleting). Passwords and codes never go through it. Never beats ask, which beats allow.")
                .font(.system(size: 14.5)).lineSpacing(4)
                .foregroundStyle(Palette.textDim)
            BotDetailsRowGroup {
                BotDetailsSwitchRow(
                    title: "Auto Review",
                    detail: "A second model checks risky steps against what you asked. A concern asks you; a clear mismatch is refused.",
                    bold: true,
                    isOn: Binding(get: { review }, set: { setReview($0) })
                )
            }
            .padding(.top, 14)
            BotDetailsLabel("Rules")
            if let rules {
                if let error {
                    BotDetailsNotice(error).padding(.bottom, 8)
                }
                if rules.isEmpty {
                    Text("No rules yet. “Always allow” on an approval card adds one here.")
                        .font(.system(size: 14.5)).foregroundStyle(Palette.textFaint)
                        .padding(.vertical, 12).padding(.horizontal, 4)
                } else {
                    BotDetailsRowGroup(inset: 16) {
                        ForEach(rules) { r in row(r) }
                    }
                }
                BotDetailsPill(label: "Add a rule", icon: .add, kind: .secondary) { adding = true }
                    .padding(.top, 16)
            } else if let error {
                VStack(spacing: 10) {
                    BotDetailsNotice(error)
                    BotDetailsPill(label: "Try again", kind: .secondary) { Task { await load() } }
                }
                .padding(.top, 24)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
            }
        }
        .task { await load() }
        .solidSheet(isPresented: $adding) {
            BotRuleSheet { action, host, decision in
                adding = false
                Task { await run { try await session.api.putRule(bot.id, actionType: action, host: host, decision: decision) } }
            }
        }
    }

    private func row(_ r: Rule) -> some View {
        let decision = botRuleDecisions.first { $0.key == r.decision }?.name ?? r.decision
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(botRuleActions.first { $0.key == r.actionType }?.name ?? r.actionType)
                    .font(.system(size: 16.5, weight: .semibold)).tracking(-0.2).foregroundStyle(Palette.text)
                Text(r.host.isEmpty ? "On every site" : "On \(r.host)")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textFaint)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Picker("Then", selection: Binding(get: { r.decision }, set: { d in decide(r, d) })) {
                    ForEach(botRuleDecisions, id: \.key) { d in Text(d.name).tag(d.key) }
                }
                Divider()
                Button(role: .destructive) { remove(r) } label: {
                    Label { Text("Remove rule") } icon: { Icon(.deleteOutline) }
                }
            } label: {
                HStack(spacing: 0) {
                    Text(decision).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(r.decision == "deny" ? Palette.danger : Palette.text)
                    Icon(.expandMore, size: 20).foregroundStyle(Palette.textFaint)
                }
                .padding(.trailing, 8)
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(.rect)
            }
            .accessibilityLabel("Change “\(decision)”")
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 6)
        .frame(minHeight: 56)
        .contextMenu {
            Button(role: .destructive) { remove(r) } label: {
                Label { Text("Remove rule") } icon: { Icon(.deleteOutline) }
            }
        }
    }

    // MARK: actions

    private func load() async {
        do {
            rules = try await session.api.listRules(bot.id)
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func run(_ action: () async throws -> Void) async {
        do { try await action() } catch is CancellationError {} catch {
            session.say(error.localizedDescription)
        }
        await load()
    }

    private func decide(_ r: Rule, _ d: String) {
        Haptic.tap()
        if let i = rules?.firstIndex(where: { $0.id == r.id }) { rules?[i].decision = d }
        Task { await run { try await session.api.putRule(bot.id, actionType: r.actionType, host: r.host, decision: d) } }
    }

    private func remove(_ r: Rule) {
        Haptic.tap()
        rules?.removeAll { $0.id == r.id }
        Task { await run { try await session.api.deleteRule(bot.id, ruleId: r.id) } }
    }

    private func setReview(_ on: Bool) {
        review = on
        Task {
            do {
                try await session.api.updateBot(bot.id, ["auto_review": .bool(on)])
            } catch is CancellationError {} catch {
                review = !on
                session.say(error.localizedDescription)
            }
        }
    }
}

/// A new rule: which action, on which site, and what to do.
private struct BotRuleSheet: View {
    var onAdd: (String, String, String) -> Void
    @State private var action = "*"
    @State private var host = ""
    @State private var decision = "ask"

    var body: some View {
        BotDetailsSheet("Add a rule") {
            BotDetailsLabel("When it’s")
            Menu {
                Picker("Action", selection: $action) {
                    ForEach(botRuleActions, id: \.key) { a in Text(a.name).tag(a.key) }
                }
            } label: {
                HStack {
                    Text(botRuleActions.first { $0.key == action }?.name ?? action).lineLimit(1)
                    Spacer(minLength: 8)
                    Icon(.expandMore, size: 20).foregroundStyle(Palette.textFaint)
                }
                .botDetailsField()
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            BotDetailsLabel("On site")
            TextField("Site", text: $host, prompt: botDetailsHint("example.com, or empty for every site"))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .botDetailsField()
            BotDetailsLabel("Then")
            Segments(labels: botRuleDecisions.map(\.name), selected: Binding(
                get: { botRuleDecisions.firstIndex { $0.key == decision } ?? 1 },
                set: { decision = botRuleDecisions[$0].key }
            ))
            BotDetailsPill(label: "Add rule") {
                onAdd(action, host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), decision)
            }
            .padding(.top, 20)
        }
    }
}
