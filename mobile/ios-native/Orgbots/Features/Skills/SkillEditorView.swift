import SwiftUI

/// Write a skill, or change one: its title, when to use it, its steps (one a line),
/// whether it's ready, and who it's for. The rest of a skill (inputs, checks, output) is kept as it was.
struct SkillEditorView: View {
    let skill: Skill?
    /// Every agent, to choose who it is for; `current` is the one it was opened from.
    var bots: [Bot] = []
    var current: Bot?
    var onSaved: () -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var when: String
    /// The steps, one a line.
    @State private var steps: String
    @State private var ready: Bool
    /// The agents it is for; empty is every agent.
    @State private var scope: [String]
    @State private var error: String?
    @State private var saving = false
    @FocusState private var focused: SkillEditorField?

    init(skill: Skill?, bots: [Bot] = [], current: Bot? = nil, onSaved: @escaping () -> Void) {
        self.skill = skill
        self.bots = bots
        self.current = current
        self.onSaved = onSaved
        _title = State(initialValue: skill?.title ?? "")
        _when = State(initialValue: skill?.when ?? "")
        _steps = State(initialValue: (skill?.steps ?? []).joined(separator: "\n"))
        _ready = State(initialValue: (skill?.status ?? "ready") == "ready")
        _scope = State(initialValue: skill?.botIds ?? [])
    }

    private var choosable: [Bot] { bots.filter { !$0.hidden || scope.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSectionLabel("Title")
                    TextField("Write the weekly report", text: $title)
                        .textInputAutocapitalization(.sentences)
                        .focused($focused, equals: .title)
                        .settingsField(focused: focused == .title)
                    SettingsSectionLabel("When to use it")
                    TextField("Every Friday, or when asked", text: $when, axis: .vertical)
                        .textInputAutocapitalization(.sentences)
                        .focused($focused, equals: .when)
                        .settingsField(focused: focused == .when)
                    SettingsSectionLabel("Steps, one a line")
                    TextField("Collect the week’s changes", text: $steps, axis: .vertical)
                        .lineLimit(4...)
                        .lineSpacing(4)
                        .textInputAutocapitalization(.sentences)
                        .focused($focused, equals: .steps)
                        .settingsField(focused: focused == .steps)
                    Toggle(isOn: $ready) {
                        Text("Ready: agents may use it").font(.system(size: 15)).foregroundStyle(Palette.text)
                    }
                    .padding(.top, 14)
                    SettingsSectionLabel("Who can use it")
                    scopePicker
                    if let error { SettingsNotice(error).padding(.top, 12) }
                    SettingsWidePill(label: "Save", busy: saving) {
                        saving = true
                        Task {
                            await save()
                            saving = false
                        }
                    }
                    .padding(.top, 20)
                }
                .padding(.horizontal, 20).padding(.bottom, 20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .settingsGroupedPage(skill == nil ? "New skill" : "Edit skill")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Icon(.close) }
                        .accessibilityLabel("Cancel")
                }
            }
            .animation(.smooth, value: scope.isEmpty)
        }
        .interactiveDismissDisabled(hasChanges)
    }

    /// Every agent, or the ones ticked. Narrowing keeps a skill out of the other agents'
    /// prompts entirely; widening it back is one tap.
    private var scopePicker: some View {
        VStack(spacing: 0) {
            scopeRow("Every agent", selected: scope.isEmpty) { scope = [] }
            scopeRow("Only the agents I choose — the others never see it", selected: !scope.isEmpty) {
                if scope.isEmpty, let first = current?.id ?? choosable.first?.id { scope = [first] }
            }
            .disabled(choosable.isEmpty)
            .opacity(choosable.isEmpty ? 0.4 : 1)
            if !scope.isEmpty {
                ForEach(choosable) { b in
                    let on = scope.contains(b.id)
                    Button {
                        Haptic.tap()
                        if on { scope.removeAll { $0 == b.id } } else { scope.append(b.id) }
                    } label: {
                        HStack(spacing: 14) {
                            SkillEditorTick(on: on)
                            BotAvatar(bot: b, size: 28)
                            Text(b.parentBotId == nil ? b.name : "\(b.name) · helper").font(.system(size: 15)).foregroundStyle(Palette.text)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 40).padding(.trailing, 16)
                        .frame(minHeight: 52)
                        .contentShape(.rect)
                    }
                    .buttonStyle(SettingsRowPress())
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
        .settingsCard()
    }

    private var hasChanges: Bool {
        title != (skill?.title ?? "") || when != (skill?.when ?? "") || cleanSteps != (skill?.steps ?? [])
            || ready != ((skill?.status ?? "ready") == "ready") || scope != (skill?.botIds ?? [])
    }

    private var cleanSteps: [String] {
        steps.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func scopeRow(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 14) {
                SkillEditorRadio(on: selected)
                Text(label).font(.system(size: 15)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(SettingsRowPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() async {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            error = "Give it a title"
            return
        }
        error = nil
        var fields: Json = [
            "title": .string(t),
            "when": .string(when.trimmingCharacters(in: .whitespacesAndNewlines)),
            "steps": JSON(cleanSteps),
            "status": .string(ready ? "ready" : "draft"),
            "bot_ids": JSON(scope),
        ]
        do {
            if let skill {
                _ = try await session.api.updateSkill(skill.id, .object(fields))
            } else {
                for k in ["inputs", "checks", "output", "approvals"] { fields[k] = "" }
                _ = try await session.api.createSkill(.object(fields))
            }
            Haptic.success()
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// What the editor's keyboard is in.
private enum SkillEditorField: Hashable { case title, when, steps }

/// A radio's circle, filled when picked.
private struct SkillEditorRadio: View {
    var on: Bool
    var body: some View {
        ZStack {
            Circle().strokeBorder(on ? Palette.accent : Palette.lineStrong, lineWidth: on ? 6.5 : 1.5)
        }
        .frame(width: 22, height: 22)
        .animation(.easeOut(duration: 0.16), value: on)
    }
}

/// A checkbox, ticked when on.
private struct SkillEditorTick: View {
    var on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? Palette.accent : .clear)
            .strokeBorder(on ? .clear : Palette.lineStrong, lineWidth: 1.5)
            .frame(width: 22, height: 22)
            .overlay { if on { Icon(.check, size: 15).foregroundStyle(Palette.onAccent) } }
            .animation(.easeOut(duration: 0.16), value: on)
    }
}
