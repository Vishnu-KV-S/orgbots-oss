import SwiftUI

/// Search across every conversation, not just the agents' names.
struct SearchView: View {
    @Environment(Session.self) private var session
    @State private var query = ""
    @State private var found: SearchResult?
    @State private var searching = false

    var body: some View {
        List {
            if let found {
                if !found.bots.isEmpty {
                    Section("Agents") {
                        ForEach(found.bots) { b in
                            NavigationLink { ChatView(bot: b) } label: { AgentRow(bot: b) }
                        }
                    }
                }
                if !found.messages.isEmpty {
                    Section("Messages") {
                        ForEach(found.messages, id: \.message.id) { hit in
                            NavigationLink {
                                BotLoader(id: hit.botId) { ChatView(bot: $0) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(hit.botName).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text(timeAgo(hit.message.createdAt)).font(.caption).foregroundStyle(Palette.textFaint)
                                    }
                                    Text(highlighted(preview(hit.message.content))).font(.subheadline).foregroundStyle(Palette.textDim).lineLimit(3)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if query.trimmingCharacters(in: .whitespaces).count < 2 {
                ContentUnavailableView("Search everything", systemImage: "magnifyingglass", description: Text("Find any agent, and anything said in any conversation."))
            } else if searching && found == nil {
                ProgressView()
            } else if let found, found.bots.isEmpty, found.messages.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Agents and messages")
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { found = nil; return }
            // After a pause in typing.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            searching = true
            if let result = try? await session.api.search(q), !Task.isCancelled { found = result }
            searching = false
        }
    }

    private func highlighted(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty, let r = a.range(of: q, options: .caseInsensitive) {
            a[r].foregroundColor = Palette.text
            a[r].font = .subheadline.weight(.semibold)
        }
        return a
    }
}

/// Fetches a bot by id, then shows `content` with it.
struct BotLoader<Content: View>: View {
    @Environment(Session.self) private var session
    var id: String
    @ViewBuilder var content: (Bot) -> Content
    @State private var bot: Bot?
    @State private var error: String?

    var body: some View {
        SwiftUI.Group {
            if let bot { content(bot) } else if let error { ErrorState(message: error) { await load() } } else { LoadingState() }
        }
        .task { await load() }
    }

    private func load() async {
        do { bot = try await session.api.getBot(id) } catch { self.error = error.localizedDescription }
    }
}
