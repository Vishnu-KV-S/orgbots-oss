import SwiftUI

/// Who is working with whom (B1, B2): every request between agents as a short line —
/// "Chief → Writer", what was asked, where it stands — the live ones first. Tap one for
/// both agents' sides of their thread, and to stop it, retry it or give it to someone else.
struct AgentsAtWorkView: View {
    @Environment(Session.self) private var session
    var projectId: String?
    var projectName: String?

    @State private var rows: [AgentRequest]?
    @State private var error: String?
    @State private var open: AgentRequest?

    var body: some View {
        ShellPage("Agents at work", subtitle: projectName ?? "Who is working for whom", leading: .back,
                  refresh: load) {
            EmptyView()
        } content: {
            if let rows {
                let live = rows.filter(\.open)
                let done = rows.filter { !$0.open }
                SectionLabel("Now")
                if live.isEmpty {
                    Text("No agent is working for another right now.")
                        .font(.system(size: 14)).foregroundStyle(Palette.textDim).padding(.horizontal, 22)
                } else {
                    list(live)
                }
                SectionLabel("Lately")
                if done.isEmpty {
                    Text("Nothing finished in the last two days.")
                        .font(.system(size: 14)).foregroundStyle(Palette.textDim).padding(.horizontal, 22)
                } else {
                    list(done)
                }
            } else if let error {
                ErrorState(message: error, retry: load)
            } else {
                LoadingState().frame(height: 240)
            }
        }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .sheet(item: $open) { r in
            NavigationStack { RequestSheet(request: r) { await load() } }
                .presentationDetents([.medium, .large])
        }
    }

    private func list(_ rows: [AgentRequest]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, r in
                Button { Haptic.tap(); open = r } label: { line(r) }
                    .buttonStyle(.plain)
                    .riseIn(index)
                if index < rows.count - 1 { Divider().padding(.leading, 38) }
            }
        }
    }

    private func line(_ r: AgentRequest) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // A thin mark of where it stands: moving, waiting on you, or come to nothing.
            Circle().fill(Self.color(r.state)).frame(width: 8, height: 8).padding(.top, 7)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    PairLine(from: r.fromName ?? "You", to: r.toName ?? "an agent")
                    Spacer(minLength: 6)
                    Text(shortAgo(r.createdAt)).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
                }
                Text(r.summary).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineLimit(2)
                Text(r.canRetry && !r.stateReason.isEmpty ? "\(r.stateWords) · \(r.stateReason)" : r.stateWords)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Self.color(r.state))
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .contentShape(.rect)
    }

    static func color(_ state: String) -> Color {
        switch state {
        case "working", "queued": Palette.signal
        case "waiting_person": Palette.warn
        case "dropped", "failed": Palette.danger
        case "answered", "done", "owned": Palette.ok
        default: Palette.textFaint
        }
    }

    private func load() async {
        do {
            let found = try await session.api.listRequests(projectId: projectId)
            withAnimation(.smooth) { rows = found }
            error = nil
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}

/// One request: both agents' sides of their thread, merged by time, and what can be done.
private struct RequestSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    var request: AgentRequest
    var changed: () async -> Void

    @State private var thread: [(side: String, message: BotMessage)] = []
    @State private var agents: [Bot] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PairLine(from: request.fromName ?? "You", to: request.toName ?? "an agent")
                Text(request.summary).font(.system(size: 15)).foregroundStyle(Palette.text)
                Text(request.stateWords).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AgentsAtWorkView.color(request.state))
                HStack(spacing: 8) {
                    if request.canRetry {
                        CollabPill(title: "Retry", primary: true, tint: BannerHost.tint(request.toBotId)) {
                            await attempt(session) { try await session.api.retryRequest(request.id) }
                            await changed(); dismiss()
                        }
                        Menu {
                            ForEach(agents.filter { $0.id != request.toBotId && !$0.isMain }) { b in
                                Button(b.name) {
                                    Task {
                                        await attempt(session) { try await session.api.reassignRequest(request.id, to: b.id) }
                                        await changed(); dismiss()
                                    }
                                }
                            }
                        } label: {
                            Text("Ask someone else").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                                .padding(.horizontal, 13).frame(height: 32).background(Palette.raised, in: .capsule)
                        }
                    }
                    if request.open {
                        CollabPill(title: "Stop it") {
                            await attempt(session) { try await session.api.cancelRequest(request.id) }
                            await changed(); dismiss()
                        }
                    }
                }
                Divider().padding(.vertical, 4)
                ForEach(thread, id: \.message.id) { side, m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(side).font(.system(size: 11.5, weight: .semibold)).textCase(.uppercase).tracking(0.4)
                            .foregroundStyle(Palette.textFaint)
                        Text(m.content).font(.system(size: 14.5)).foregroundStyle(Palette.text)
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Request").navigationBarTitleDisplayMode(.inline)
        .task { await loadThread() }
    }

    /// The recipient's thread with the asker holds both: the ask, and what it said back.
    private func loadThread() async {
        agents = (try? await session.api.listBots(level: "all")) ?? []
        guard let asker = request.fromBotId,
              let history = try? await session.api.conversations(request.toBotId),
              let found = history.threads.first(where: { $0.peerBotId == asker }),
              let page = try? await session.api.fetchMessages(request.toBotId, after: 0, conversation: found.id)
        else { return }
        let name = request.toName ?? "Agent"
        thread = page.messages.filter { $0.role == "user" || $0.role == "bot" }.map { m in
            (side: m.role == "bot" ? name : (m.fromBotName.isEmpty ? (request.fromName ?? "You") : m.fromBotName), message: m)
        }
    }
}
