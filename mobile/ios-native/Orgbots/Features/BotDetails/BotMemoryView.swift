import SwiftUI

/// The kinds of memory, as the web's Memory pane names them.
private let botMemoryKinds: [(key: String, label: String, one: String, hint: String)] = [
    ("preference", "Preferences", "Preference", "How you like things done"),
    ("person", "People", "Person", "Contacts and how to reach them"),
    ("fact", "Facts", "Fact", "About you and your work"),
    ("skill", "Skills", "Skill", "Steps that worked before"),
    ("episode", "Diary", "Diary", "A line for every finished task"),
]

private func botMemoryKind(_ key: String) -> (key: String, label: String, one: String, hint: String)? {
    botMemoryKinds.first { $0.key == key }
}

/// What a bot remembers about you and its work — editable, because a wrong memory is
/// worse than none. Pinned memories come first and are always in front of the bot.
struct BotMemoryView: View {
    let bot: Bot
    @Environment(Session.self) private var session
    @State private var memories: [Memory]?
    @State private var error: String?
    @State private var query = ""
    @State private var kind: String?
    @State private var editing: BotMemoryEdit?
    @State private var confirmClear = false

    private var visible: [Memory] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (memories ?? []).filter { m in
            if let kind, m.kind != kind { return false }
            return q.isEmpty || m.content.lowercased().contains(q)
        }.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            if a.importance != b.importance { return a.importance > b.importance }
            return a.updatedAt > b.updatedAt
        }
    }

    var body: some View {
        content
            .navigationTitle("Memory")
            .navigationBarTitleDisplayMode(.inline)
            .background(BotDetailsGround.page.ignoresSafeArea())
            .task { await load() }
            .toolbar {
                if memories?.isEmpty == false {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(role: .destructive) { confirmClear = true } label: {
                                Label { Text("Forget everything") } icon: { Icon(.deleteOutline) }
                            }
                        } label: {
                            Icon(.more)
                        }
                        .accessibilityLabel("More")
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if memories != nil {
                    BotDetailsAddButton(label: "Add a memory") { editing = BotMemoryEdit(memory: nil) }
                }
            }
            .solidSheet(item: $editing) { e in
                BotMemorySheet(memory: e.memory, kind: kind) { fields in
                    editing = nil
                    Task {
                        await run {
                            if let m = e.memory {
                                try await session.api.editMemory(bot.id, memoryId: m.id, fields)
                            } else {
                                try await session.api.addMemory(bot.id, fields)
                            }
                        }
                    }
                }
            }
            .confirmationDialog("Forget everything?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Forget everything", role: .destructive) {
                    Task { await run { try await session.api.clearMemories(bot.id) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(bot.name) loses every memory, pinned ones too. This can’t be undone.")
            }
    }

    @ViewBuilder private var content: some View {
        if let memories {
            BotDetailsPage(horizontal: 16, refresh: load) {
                if let error {
                    BotDetailsNotice(error).padding(.bottom, 8)
                }
                GlassSearchField(prompt: "Search memories", text: $query)
                kindChips(memories).padding(.top, 10)
                if memories.isEmpty {
                    BotDetailsEmpty(
                        icon: .psychologyOutlined, title: "Nothing remembered yet",
                        text: "\(bot.name) keeps what it learns about you and your work here. Add something it should always know."
                    )
                    .padding(.top, 54)
                } else if visible.isEmpty {
                    Text("Nothing matches.").font(.system(size: 16)).foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity).padding(.top, 54)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(visible) { m in card(m).riseIn() }
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 72)
                    .animation(.smooth, value: visible.map(\.id))
                }
            }
        } else if let error {
            VStack(spacing: 10) {
                BotDetailsNotice(error)
                BotDetailsPill(label: "Try again", kind: .secondary) { Task { await load() } }
            }
            .padding(16)
            .frame(maxWidth: 720, maxHeight: .infinity)
        } else {
            LoadingState()
        }
    }

    private func kindChips(_ memories: [Memory]) -> some View {
        let counts = Dictionary(grouping: memories, by: \.kind).mapValues(\.count)
        return BotDetailsFlow {
            BotDetailsChip(label: "All · \(memories.count)", selected: kind == nil, weight: .semibold, height: 48) { kind = nil }
            ForEach(botMemoryKinds, id: \.key) { k in
                if let n = counts[k.key], n > 0 {
                    BotDetailsChip(label: "\(k.label) · \(n)", selected: kind == k.key, weight: .semibold, height: 48) { kind = kind == k.key ? nil : k.key }
                }
            }
        }
    }

    private func card(_ m: Memory) -> some View {
        let recalled = m.recallCount == 0 ? "Never recalled" : "Recalled \(m.recallCount) time\(m.recallCount == 1 ? "" : "s")"
        let dots = String(repeating: "●", count: max(0, min(5, m.importance))) + String(repeating: "○", count: max(0, min(5, 5 - m.importance)))
        return BotDetailsCard(strong: m.pinned) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Text("\(botMemoryKind(m.kind)?.one ?? m.kind) · \(dots)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.textFaint)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { pin(m) } label: {
                        Icon(m.pinned ? .pushPin : .pushPinOutlined, size: 20)
                            .foregroundStyle(m.pinned ? Palette.text : Palette.textFaint)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.pinned ? "Unpin" : "Pin")
                    Button { forget(m) } label: {
                        Icon(.deleteOutline, size: 20)
                            .foregroundStyle(Palette.textFaint)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Forget this")
                }
                Text(m.content).font(.system(size: 15.5)).lineSpacing(4).foregroundStyle(Palette.text)
                    .padding(.trailing, 12)
                Text("\(source(m)) · \(recalled) · \(timeAgo(m.updatedAt))")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textFaint)
                    .padding(.top, 6).padding(.trailing, 12).padding(.bottom, 4)
            }
            .padding(.leading, 16).padding(.trailing, 4).padding(.top, 4).padding(.bottom, 8)
            .contentShape(.rect)
            .onTapGesture {
                Haptic.tap()
                editing = BotMemoryEdit(memory: m)
            }
        }
        .contextMenu {
            Button { editing = BotMemoryEdit(memory: m) } label: { Label { Text("Edit") } icon: { Icon(.editOutlined) } }
            Button { pin(m) } label: { Label { Text(m.pinned ? "Unpin" : "Pin") } icon: { Icon(m.pinned ? .pushPinOutlined : .pushPin) } }
            Button(role: .destructive) { forget(m) } label: { Label { Text("Forget this") } icon: { Icon(.deleteOutline) } }
        }
    }

    private func source(_ m: Memory) -> String {
        if m.sourceKind == "person" { return "Added by you" }
        if m.sourceKind == "parent" { return "Taught by \(m.sourceName.isEmpty ? "its parent" : m.sourceName)" }
        if m.kind == "episode" { return "Diary" }
        return "Learned by \(bot.name)"
    }

    // MARK: actions

    private func load() async {
        do {
            memories = try await session.api.listMemories(bot.id)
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

    private func pin(_ m: Memory) {
        Haptic.tap()
        if let i = memories?.firstIndex(where: { $0.id == m.id }) { memories?[i].pinned.toggle() }
        Task { await run { try await session.api.editMemory(bot.id, memoryId: m.id, ["pinned": .bool(!m.pinned)]) } }
    }

    private func forget(_ m: Memory) {
        Haptic.tap()
        memories?.removeAll { $0.id == m.id }
        Task { await run { try await session.api.deleteMemory(bot.id, memoryId: m.id) } }
    }
}

/// Which memory the sheet edits; none for a new one.
private struct BotMemoryEdit: Identifiable {
    let id = UUID()
    var memory: Memory?
}

/// Add or change one memory: what it says, its kind, how much it matters, and pinned.
private struct BotMemorySheet: View {
    let memory: Memory?
    var onSave: (JSON) -> Void
    @State private var text: String
    @State private var kind: String
    @State private var importance: Int
    @State private var pinned: Bool
    @FocusState private var focused: Bool

    init(memory: Memory?, kind: String?, onSave: @escaping (JSON) -> Void) {
        self.memory = memory
        self.onSave = onSave
        _text = State(initialValue: memory?.content ?? "")
        _kind = State(initialValue: memory?.kind ?? kind ?? "preference")
        _importance = State(initialValue: memory?.importance ?? 3)
        _pinned = State(initialValue: memory?.pinned ?? false)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        BotDetailsSheet(memory == nil ? "Add a memory" : "Edit memory") {
            TextField("Memory", text: $text, prompt: botDetailsHint("What should it remember?"), axis: .vertical)
                .lineLimit(2...6)
                .botDetailsField(focus: $focused)
                .padding(.top, 14)
            BotDetailsLabel("Kind")
            BotDetailsFlow {
                ForEach(botMemoryKinds, id: \.key) { k in
                    BotDetailsChip(label: k.one, selected: kind == k.key, weight: .semibold, height: 48) { kind = k.key }
                }
            }
            Text(botMemoryKind(kind)?.hint ?? "")
                .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                .padding(.top, 6).padding(.leading, 4)
            BotDetailsLabel("Importance")
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { i in
                    Button {
                        Haptic.tap()
                        importance = i
                    } label: {
                        SwiftUI.Group {
                            if i <= importance { Circle().fill(Palette.text).frame(width: 16, height: 16) } else { Icon(.circleOutlined, size: 18).foregroundStyle(Palette.textFaint) }
                        }
                        .frame(width: 48, height: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Importance \(i)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Importance \(importance) of 5")
            BotDetailsSwitchRow(title: "Pinned", detail: "Always in front of the agent, not only when it seems relevant", isOn: $pinned)
                .padding(.leading, -12).padding(.trailing, -16)
            BotDetailsPill(label: memory == nil ? "Add memory" : "Save", enabled: !trimmed.isEmpty) {
                onSave(["content": .string(trimmed), "kind": .string(kind), "importance": JSON(importance), "pinned": .bool(pinned)])
            }
            .padding(.top, 12)
        }
        .onAppear { if memory == nil { focused = true } }
    }
}
