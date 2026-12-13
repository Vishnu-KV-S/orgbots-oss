import SwiftUI

/// Everything across the person's agents that needs them, in one calm list (B5).
///
/// Not a dashboard: one row per thing, newest worry first, each in its agent's colour with
/// its words and the actions it takes — Approve, Answer, Retry — right on the row. A row
/// goes once the thing it stands for is dealt with, wherever that happened.
struct InboxView: View {
    @Environment(Session.self) private var session
    /// One project's, when opened from it.
    var projectId: String?
    var projectName: String?

    @State private var items: [InboxItem]?
    @State private var error: String?
    @State private var answers: [String: String] = [:]
    @State private var reassigning: InboxItem?
    @State private var agents: [Bot] = []
    @State private var openBot: Bot?

    private var groups: [(String, [InboxItem])] {
        let all = items ?? []
        var order: [String] = []
        var by: [String: [InboxItem]] = [:]
        for item in all {
            let key = item.projectName ?? "Your main agent"
            if by[key] == nil { order.append(key) }
            by[key, default: []].append(item)
        }
        return order.map { ($0, by[$0]!) }
    }

    var body: some View {
        ShellPage("Inbox", subtitle: projectName ?? "What your agents need from you", leading: .back,
                  refresh: load) {
            EmptyView()
        } content: {
            if let items, items.isEmpty {
                quiet
            } else if items == nil, let error {
                ErrorState(message: error, retry: load)
            } else if items == nil {
                LoadingState().frame(height: 240)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.0) { group, rows in
                        if groups.count > 1 || projectId == nil {
                            SectionLabel(group)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                row(item)
                                    .riseIn(index)
                                if index < rows.count - 1 {
                                    Divider().padding(.leading, 66)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .confirmationDialog("Ask someone else", isPresented: Binding(get: { reassigning != nil }, set: { if !$0 { reassigning = nil } }),
                            titleVisibility: .visible) {
            if let item = reassigning {
                ForEach(agents.filter { $0.id != item.botId && !$0.isMain }) { b in
                    Button(b.name) { Task { await act(item, "reassign", to: b.id) } }
                }
            }
            Button("Cancel", role: .cancel) { reassigning = nil }
        }
        .navigationDestination(item: $openBot) { ChatView(bot: $0) }
    }

    private var quiet: some View {
        VStack(spacing: 10) {
            Icon(.checkCircleOutline, size: 40).foregroundStyle(Palette.textFaint)
            Text("Nothing needs you").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
            Text("Approvals, questions and anything that stalls will show up here.")
                .font(.system(size: 14)).foregroundStyle(Palette.textDim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 80).padding(.horizontal, 40)
    }

    private func row(_ item: InboxItem) -> some View {
        let tint = BannerHost.tint(item.botId)
        return HStack(alignment: .top, spacing: 12) {
            AgentFace(botId: item.botId, name: item.botName.isEmpty ? item.title : item.botName, size: 38)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(shortAgo(item.since)).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
                }
                if !item.detail.isEmpty {
                    Text(item.detail).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineLimit(3)
                }
                if item.kind == "question" {
                    TextField("Your answer", text: Binding(get: { answers[item.id] ?? "" }, set: { answers[item.id] = $0 }),
                              axis: .vertical)
                        .font(.system(size: 15))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Palette.raised, in: .rect(cornerRadius: 14, style: .continuous))
                }
                actions(item, tint: tint).padding(.top, 2)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .contentShape(.rect)
    }

    @ViewBuilder private func actions(_ item: InboxItem, tint: Color) -> some View {
        let shown = item.actions.filter { Self.words[$0] != nil }
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(shown.enumerated()), id: \.element) { index, action in
                    CollabPill(title: Self.words[action]!, primary: index == 0, tint: tint) {
                        await act(item, action)
                    }
                }
                if let botId = item.botId {
                    CollabPill(title: "Open chat") { openBot = agents.first { $0.id == botId } }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    static let words: [String: String] = [
        "approve": "Approve", "always": "Always allow", "deny": "Deny", "answer": "Send",
        "retry": "Retry", "continue": "Continue", "reassign": "Ask someone else", "dismiss": "Dismiss",
        "use_saved": "Use saved sign-in for all", "raise_limit": "Raise the limit",
    ]

    private func load() async {
        do {
            let found = try await session.api.inbox(projectId: projectId)
            withAnimation(.smooth) { items = found }
            error = nil
            if agents.isEmpty { agents = (try? await session.api.listBots(level: "all")) ?? [] }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func act(_ item: InboxItem, _ action: String, to botId: String? = nil) async {
        if action == "reassign", botId == nil {
            if agents.isEmpty { agents = (try? await session.api.listBots(level: "all")) ?? [] }
            reassigning = item
            return
        }
        reassigning = nil
        await attempt(session, "Couldn’t do that") {
            let text = action == "answer" ? answers[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            try await session.api.actOnInbox(item.id, action: action, text: text, toBotId: botId)
            action == "deny" ? Haptic.heavy() : Haptic.success()
            await load()
        }
    }
}
