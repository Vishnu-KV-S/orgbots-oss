import SwiftUI

/// A new project (no `project`), or one edited: its name, what it is, the instructions
/// every bot in it works under — and, for a new one, which bots start in it.
///
/// A new project can be made two ways: **Describe it** — a short chat in which the
/// assistant (DeepSeek V4 Pro, on the server: `POST /v1/projects/draft`) asks what it
/// needs and fills the form as it goes — or **Write it**, the form itself. The draft is
/// only ever a draft: the person reviews it in the form and creates the project there.
struct EditProjectView: View {
    var project: Project? = nil
    var onSaved: (Project) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    @State private var picked = Set<String>()
    @State private var bots: [Bot]?
    @State private var error: String?
    @State private var busy = false
    @State private var started = false
    @FocusState private var focus: Field?

    // The describe chat.
    @State private var chat: [(user: Bool, text: String)] = []
    @State private var thinking = false
    @State private var draftReady = false
    @State private var questions: [AskQuestion] = []
    @State private var filled = 0

    private enum Field: Hashable { case name, description, instructions }

    private var editing: Bool { project != nil }
    private var ready: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !busy }
    private var hasDraft: Bool { !(name + description + instructions).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !editing {
                    Segments(labels: ["Describe it", "Write it"], selected: $mode)
                        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 10)
                }
                ZStack {
                    if mode == 0 && !editing {
                        describe.transition(.opacity.combined(with: .move(edge: .leading)))
                    } else {
                        form.transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .animation(.smooth(duration: 0.3), value: mode)
            }
            .background(Palette.sheetGround.ignoresSafeArea())
            .navigationTitle(editing ? "Edit project" : "New project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Icon(.close) }.accessibilityLabel("Close")
                }
                if mode == 1 || editing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { Task { await save() } } label: {
                            if busy { ProgressView() } else { Icon(.check) }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Palette.accent)
                        .disabled(!ready)
                        .accessibilityLabel(editing ? "Save" : "Create project")
                    }
                }
            }
            .task {
                guard !started else { return }
                started = true
                if let project {
                    name = project.name; description = project.description; instructions = project.instructions
                    mode = 1
                } else {
                    let all = (try? await session.api.listBots()) ?? []
                    bots = all.filter { $0.parentBotId == nil && $0.projectId == nil }
                }
            }
        }
        .presentationDetents([.large])
        .presentationCornerRadius(38)
        .presentationBackground(Palette.sheetGround)
    }

    // MARK: describe it

    private var describe: some View {
        DraftChat(
            title: "Tell me about the work",
            intro: "What it is, who it’s for and what the agents should keep in mind. I’ll set up the name, the description and their instructions — you check them before anything is made.",
            ideas: Self.ideas,
            placeholder: "Describe the project",
            chat: chat, thinking: thinking, error: error, showDraft: hasDraft, questions: questions,
            onAsk: ask
        ) {
            draftCard
        }
    }

    private static let ideas = [
        "A launch campaign for our spring product line, for small shop owners",
        "Weekly market research on competitors, summarised every Monday",
        "Keeping our customer support inbox answered within a day",
    ]

    /// What the assistant has drafted so far, as it will be saved.
    private var draftCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(draftReady ? "Ready to review" : "Draft so far")
                    .font(.system(size: 12, weight: .semibold)).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(draftReady ? Palette.text : Palette.textFaint)
                Spacer()
                if draftReady { Icon(.checkCircleOutline, size: 16).foregroundStyle(Palette.text) }
            }
            if !name.isEmpty {
                Text(name).font(.system(size: 20, weight: .semibold)).tracking(-0.3).foregroundStyle(Palette.text)
            }
            if !description.isEmpty {
                Text(description).font(.system(size: 15)).foregroundStyle(Palette.textDim)
            }
            if !instructions.isEmpty {
                Text(instructions).font(.system(size: 14)).foregroundStyle(Palette.textDim).lineSpacing(3).lineLimit(8)
            }
            Button {
                Haptic.tap()
                focus = nil
                withAnimation(.smooth) { mode = 1 }
            } label: {
                Text("Review and create").font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(Palette.onAccent)
                    .background(Palette.accent, in: .capsule)
            }
            .buttonStyle(PressScale())
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(name.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
        }
        .padding(18)
        .background(Palette.bg, in: .rect(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
    }

    private func ask(_ text: String, _ modelId: String?, _ effort: String?) async -> Bool {
        error = nil
        chat.append((true, text))
        let asked = questions
        withAnimation(.smooth) { questions = [] }
        thinking = true
        defer { thinking = false }
        do {
            let d = try await session.api.draftProject(messages: chat, name: name, description: description, instructions: instructions,
                                                       modelId: modelId, effort: effort)
            chat.append((false, d.reply))
            withAnimation(.smooth(duration: 0.35)) {
                if !d.name.isEmpty { name = d.name }
                if !d.description.isEmpty { description = d.description }
                if !d.instructions.isEmpty { instructions = d.instructions }
                draftReady = d.ready
                questions = d.questions
                filled += 1
            }
            if d.ready { Haptic.success() }
            return true
        } catch {
            self.error = error.localizedDescription
            if chat.last?.user == true { chat.removeLast() }
            questions = asked
            return false
        }
    }

    // MARK: write it

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                field("Name", $name, "Website relaunch", .name)
                field("What it is", $description, "What this work is, and what done looks like", .description, lines: 2)
                field("Instructions for every agent", $instructions, "How the agents here should work: tone, sources, deadlines, what to ask first", .instructions, lines: 4)
                if !editing { agents }
                if let error { Notice(text: error) }
                Button { Task { await save() } } label: {
                    ZStack {
                        Text(editing ? "Save" : "Create project").opacity(busy ? 0 : 1)
                        if busy { ProgressView().tint(Palette.onAccent) }
                    }
                    .font(.system(size: 16.5, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 54)
                    .foregroundStyle(Palette.onAccent)
                    .background(Palette.accent, in: .capsule)
                }
                .buttonStyle(PressScale())
                .disabled(!ready)
                .opacity(ready ? 1 : 0.45)
                .padding(.top, 6)
            }
            .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            // A tap anywhere that is not a field puts the keyboard away.
            .background(Color.clear.contentShape(.rect).onTapGesture { focus = nil })
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func field(_ title: String, _ text: Binding<String>, _ hint: String, _ which: Field, lines: Int = 1) -> some View {
        let on = focus == which
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textFaint)
                .padding(.leading, 4)
            SwiftUI.Group {
                if lines == 1 {
                    TextField("", text: text, prompt: Text(hint).foregroundStyle(Palette.textFaint))
                } else {
                    TextField("", text: text, prompt: Text(hint).foregroundStyle(Palette.textFaint), axis: .vertical)
                        .lineLimit(lines...12)
                }
            }
            .font(.system(size: 16.5))
            .lineSpacing(3)
            .textInputAutocapitalization(.sentences)
            .focused($focus, equals: which)
            .padding(.horizontal, 16).padding(.vertical, 15)
            .background(Palette.bg, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(on ? Palette.text.opacity(0.35) : Palette.line, lineWidth: on ? 1.2 : 0.75)
            )
            .animation(.smooth(duration: 0.2), value: on)
            .accessibilityLabel(title)
        }
    }

    @ViewBuilder private var agents: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Agents to start with").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textFaint)
                .padding(.leading, 4)
            if let bots {
                if bots.isEmpty {
                    Text("Every agent is already in a project. You can add some later.")
                        .font(.system(size: 14.5)).foregroundStyle(Palette.textDim).padding(.horizontal, 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(bots.enumerated()), id: \.element.id) { i, b in
                            let on = picked.contains(b.id)
                            Button {
                                Haptic.tap()
                                if on { picked.remove(b.id) } else { picked.insert(b.id) }
                            } label: {
                                HStack(spacing: 14) {
                                    BotAvatar(botId: b.id, appearance: b.appearance, size: 34)
                                    Text(b.name).font(.system(size: 16.5)).foregroundStyle(Palette.text).lineLimit(1)
                                    Spacer(minLength: 8)
                                    ZStack {
                                        Circle().strokeBorder(on ? Palette.accent : Palette.lineStrong, lineWidth: 1.5)
                                        if on { Circle().fill(Palette.accent); Icon(.check, size: 13).foregroundStyle(Palette.onAccent) }
                                    }
                                    .frame(width: 24, height: 24)
                                    .animation(.smooth(duration: 0.15), value: on)
                                }
                                .padding(.horizontal, 16).frame(minHeight: 58)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .top) {
                                if i > 0 { Rectangle().fill(Palette.line).frame(height: 0.5).padding(.leading, 64) }
                            }
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .background(Palette.bg, in: .rect(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(16)
            }
        }
    }

    private func save() async {
        guard ready else { return }
        focus = nil
        busy = true
        error = nil
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let saved: Project
            if let project {
                saved = try await session.api.updateProject(project.id, ["name": .string(n), "description": .string(d), "instructions": .string(i)])
            } else {
                // In the order they appear in the list.
                let ids = (bots ?? []).map(\.id).filter(picked.contains)
                saved = try await session.api.createProject(name: n, description: d, instructions: i, bots: ids)
            }
            Haptic.success()
            onSaved(saved)
            dismiss()
        } catch is CancellationError {
            busy = false
        } catch {
            busy = false
            self.error = error.localizedDescription
        }
    }
}
