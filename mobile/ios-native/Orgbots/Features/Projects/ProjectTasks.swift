import SwiftUI

/// A project's task board, as a company's: what is blocked and in review first, then
/// what is being done and what is to do, and what is done last — each task with its
/// owner and due date. Agents move their own; the person can move any.
let projectsTaskStatuses = ["blocked", "review", "doing", "todo", "done", "cancelled"]

/// The order a person picks a status in.
let projectsTaskChoices = ["todo", "doing", "review", "done", "blocked", "cancelled"]

/// Off the board's open work: finished, or dropped.
let projectsClosedStatuses: Set<String> = ["done", "cancelled"]

let projectsStatusWords = [
    "todo": "To do", "doing": "In progress", "review": "In review",
    "done": "Done", "blocked": "Blocked", "cancelled": "Cancelled",
]

/// Each status's icon, as Flutter's `statusIcons`.
let projectsStatusIcons: [String: Ic] = [
    "todo": .radioButtonUnchecked, "doing": .hourglassEmpty, "review": .visibilityOutlined,
    "done": .checkCircleOutline, "blocked": .errorOutline, "cancelled": .close,
]

/// "11 Dec"
func projectsShortDay(_ d: Date) -> String {
    let cal = Calendar.current
    let month = cal.shortMonthSymbols[cal.component(.month, from: d) - 1]
    return "\(cal.component(.day, from: d)) \(month)"
}

/// The board itself: a card of tasks per status, and a way to add one.
struct ProjectTasksBoard: View {
    var project: Project

    @Environment(Session.self) private var session
    @State private var tasks: [ProjectTask]?
    @State private var error: String?
    @State private var open: ProjectTask?
    @State private var creating = false

    var body: some View {
        content
            .animation(.smooth, value: tasks)
            .task {
                // The project page reloads every few seconds; the board follows it.
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            .solidSheet(item: $open, onDismiss: { Task { await load() } }) { t in
                ProjectsTaskSheet(project: project, task: t) { updated in replace(updated) }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .solidSheet(isPresented: $creating, onDismiss: { Task { await load() } }) {
                ProjectsNewTask(project: project)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
    }

    @ViewBuilder private var content: some View {
        if let tasks {
            VStack(alignment: .leading, spacing: 0) {
                if let error { Notice(text: error).padding(.horizontal, 16) }
                if tasks.isEmpty {
                    Text("No tasks yet. Add one, or ask the project’s lead to plan the work — its agents take tasks, move them along and send them to review.")
                        .font(.system(size: 15.5)).lineSpacing(15.5 * 0.25)
                        .foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(EdgeInsets(top: 32, leading: 32, bottom: 16, trailing: 32))
                }
                ForEach(projectsTaskStatuses, id: \.self) { status in
                    let group = tasks.filter { $0.status == status }
                    if !group.isEmpty {
                        GroupLabel("\(projectsStatusWords[status] ?? status) · \(group.count)")
                        ProjectsRowGroup {
                            ForEach(Array(group.enumerated()), id: \.element.id) { i, t in
                                Button { Haptic.tap(); open = t } label: { ProjectsTaskRow(task: t) }
                                    .buttonStyle(ProjectsRowPress())
                                    .projectsDivider(i > 0)
                                    .contextMenu { menu(t) }
                            }
                        }
                        .padding(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                    }
                }
                ProjectsPill(label: "New task", icon: .add, kind: .secondary) { creating = true }
                    .padding(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 16))
            }
        } else if let error {
            Notice(text: error).padding(40)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        }
    }

    /// A task's options on a long press: where it is, who has it.
    @ViewBuilder private func menu(_ t: ProjectTask) -> some View {
        Picker(selection: Binding(get: { t.status }, set: { s in change(t, ["status": .string(s)]) })) {
            ForEach(projectsTaskChoices, id: \.self) { s in
                Label { Text(projectsStatusWords[s] ?? s) } icon: { Icon(projectsStatusIcons[s] ?? .radioButtonUnchecked) }.tag(s)
            }
        } label: {
            Label { Text("Status") } icon: { Icon(projectsStatusIcons[t.status] ?? .radioButtonUnchecked) }
        }
        .pickerStyle(.menu)
        Menu {
            ProjectsOwnerChoices(project: project, current: t.ownerId) { id in
                change(t, id.isEmpty ? ["unassign": true] : ["owner_bot_id": .string(id)])
            }
        } label: {
            Label { Text("Owner") } icon: { Icon(.smartToyOutlined) }
        }
        Button { open = t } label: { Label { Text("Open") } icon: { Icon(.openInNew) } }
    }

    private func load() async {
        do {
            tasks = try await session.api.listTasks(project.id)
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func replace(_ t: ProjectTask) {
        if let i = tasks?.firstIndex(where: { $0.id == t.id }) { tasks?[i] = t }
    }

    private func change(_ t: ProjectTask, _ fields: JSON) {
        Haptic.tap()
        Task {
            await attempt(session, "Couldn’t change the task") {
                replace(try await session.api.updateTask(project.id, number: t.number, fields))
            }
            await load()
        }
    }
}

/// "Who does it?": the project's agents, the lead marked, and nobody — Flutter's
/// `_pickOwner` action sheet, as a menu's items.
private struct ProjectsOwnerChoices: View {
    var project: Project
    var current: String?
    var pick: (String) -> Void

    var body: some View {
        Section("Who does it?") {
            ForEach(project.bots) { b in
                Button { pick(b.id) } label: {
                    Label { Text("\(b.name)\(b.id == current ? "  ✓" : "")") } icon: { Icon(b.role == "lead" ? .pushPin : .smartToyOutlined) }
                }
            }
            Button { pick("") } label: { Label { Text("Nobody yet") } icon: { Icon(.close) } }
        }
    }
}

/// A task in a list: where it is, its number and title, its owner, due date and last note.
private struct ProjectsTaskRow: View {
    var task: ProjectTask

    var body: some View {
        let t = task
        let closed = projectsClosedStatuses.contains(t.status)
        let late = t.due != nil && !closed && t.due! < .now
        let last = t.notes.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last.map(String.init) ?? ""
        let sub = [
            t.ownerName ?? "Unassigned",
            t.due.map { "\(late ? "overdue · " : "due ")\(projectsShortDay($0))" } ?? "",
            last,
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(spacing: 16) {
            Icon(projectsStatusIcons[t.status] ?? .radioButtonUnchecked, size: 22)
                .foregroundStyle(t.status == "blocked" ? Palette.danger : (closed ? Palette.textFaint : Palette.textDim))
            VStack(alignment: .leading, spacing: 2) {
                Text("#\(t.number)  \(t.title)")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(closed ? Palette.textDim : Palette.text)
                    .strikethrough(closed, color: Palette.textFaint)
                    .lineLimit(2)
                Text(sub).font(.system(size: 13)).foregroundStyle(late ? Palette.danger : Palette.textFaint).lineLimit(1)
            }
            Spacer(minLength: 0)
            Icon(.chevronRightRounded, size: 24).foregroundStyle(Palette.textFaint)
        }
        .padding(.leading, 16).padding(.trailing, 14).padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(projectsStatusWords[t.status] ?? t.status)
    }
}

/// A sheet's line label, as Flutter's 13.5 dim captions.
private func projectsCaption(_ text: String) -> some View {
    Text(text).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
}

/// A task in full: what it is, who has it, where it is, and its log — and the person's
/// hand on all of it.
private struct ProjectsTaskSheet: View {
    var project: Project
    var onChange: (ProjectTask) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var task: ProjectTask
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var noteFocused: Bool

    init(project: Project, task: ProjectTask, onChange: @escaping (ProjectTask) -> Void) {
        self.project = project
        self.onChange = onChange
        _task = State(initialValue: task)
    }

    private var log: [String] {
        let all = task.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.isEmpty ? [] : all.components(separatedBy: "\n")
    }

    var body: some View {
        let t = task
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text("#\(t.number)  \(t.title)")
                        .font(.system(size: 19, weight: .semibold)).tracking(-0.3)
                        .foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                    Button { dismiss() } label: {
                        Icon(.close, size: 20).foregroundStyle(Palette.textDim).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                Text((["Added by \(t.createdBy.isEmpty ? "you" : t.createdBy)"] + (t.due.map { ["due \(projectsShortDay($0))"] } ?? [])).joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                if !t.detail.isEmpty {
                    Text(t.detail).font(.system(size: 15)).lineSpacing(15 * 0.25).foregroundStyle(Palette.text)
                        .textSelection(.enabled).padding(.top, 12)
                }
                projectsCaption("Status").padding(.top, 18).padding(.bottom, 8)
                ProjectsFlow(spacing: 8, runSpacing: 8) {
                    ForEach(projectsTaskChoices, id: \.self) { s in
                        ProjectsChip(label: projectsStatusWords[s] ?? s, icon: projectsStatusIcons[s], selected: t.status == s) {
                            guard !busy, t.status != s else { return }
                            Haptic.tap()
                            Task { await change(["status": .string(s)]) }
                        }
                    }
                }
                projectsCaption("Owner").padding(.top, 18).padding(.bottom, 4)
                Menu {
                    ProjectsOwnerChoices(project: project, current: t.ownerId) { id in
                        Task { await change(id.isEmpty ? ["unassign": true] : ["owner_bot_id": .string(id)]) }
                    }
                } label: {
                    HStack(spacing: 16) {
                        Icon(.smartToyOutlined).foregroundStyle(Palette.textDim)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.ownerName ?? "Nobody yet").font(.system(size: 16)).foregroundStyle(Palette.text)
                            Text("Giving it to an agent tells it, and it starts.").font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
                        }
                        Spacer(minLength: 0)
                        Icon(.chevronRightRounded, size: 24).foregroundStyle(Palette.textFaint)
                    }
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                if !log.isEmpty {
                    projectsCaption("Log").padding(.top, 14).padding(.bottom, 6)
                    ForEach(Array(log.reversed().enumerated()), id: \.offset) { _, line in
                        ProjectsLogLine(line: line).padding(.bottom, 8)
                    }
                }
                TextField("", text: $note, prompt: Text("Add a note for the agents…").foregroundStyle(Palette.textFaint), axis: .vertical)
                    .lineLimit(1...4)
                    .textInputAutocapitalization(.sentences)
                    .focused($noteFocused)
                    .onSubmit { Task { await addNote() } }
                    .projectsField(focused: noteFocused)
                    .font(.system(size: 15.5))
                    .padding(.top, 10)
                ProjectsPill(label: "Add note", kind: .secondary, busy: busy) { Task { await addNote() } }
                    .padding(.top, 10)
                if let error { Notice(text: error).padding(.top, 12) }
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 24, trailing: 20))
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func change(_ fields: JSON) async {
        busy = true
        error = nil
        do {
            task = try await session.api.updateTask(project.id, number: task.number, fields)
            onChange(task)
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
        busy = false
    }

    private func addNote() async {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await change(["note": .string(text)])
        if error == nil { note = "" }
    }
}

/// "who: what", with the who in bold.
private struct ProjectsLogLine: View {
    var line: String
    var body: some View {
        Text(attributed).font(.system(size: 14)).lineSpacing(14 * 0.2).foregroundStyle(Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private var attributed: AttributedString {
        guard let r = line.range(of: ": ") else { return AttributedString(line) }
        var who = AttributedString(String(line[..<r.lowerBound]) + "  ")
        who.font = .system(size: 14, weight: .semibold)
        who.foregroundColor = Palette.text
        return who + AttributedString(String(line[r.upperBound...]))
    }
}

/// A new task: its title, what done looks like, who does it and by when.
private struct ProjectsNewTask: View {
    var project: Project

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var detail = ""
    @State private var owner: ProjectBot?
    @State private var nobody = false
    @State private var due: Date?
    @State private var choosingDay = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Int?

    var body: some View {
        let lead = project.bots.first { $0.role == "lead" }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("New task").font(.system(size: 19, weight: .semibold)).foregroundStyle(Palette.text)
                    .padding(.top, 10)
                TextField("", text: $title, prompt: Text("What needs doing").foregroundStyle(Palette.textFaint))
                    .textInputAutocapitalization(.sentences)
                    .focused($focus, equals: 0)
                    .projectsField(focused: focus == 0)
                TextField("", text: $detail, prompt: Text("What done looks like (optional)").foregroundStyle(Palette.textFaint), axis: .vertical)
                    .lineLimit(2...6)
                    .textInputAutocapitalization(.sentences)
                    .focused($focus, equals: 1)
                    .projectsField(focused: focus == 1)
                    .font(.system(size: 15.5))
                ProjectsRowGroup {
                    Menu {
                        ProjectsOwnerChoices(project: project, current: owner?.id) { id in
                            owner = project.bots.first { $0.id == id }
                            nobody = owner == nil
                        }
                    } label: {
                        row(.smartToyOutlined, owner?.name ?? "Nobody yet",
                            sub: owner == nil && !nobody ? lead.map { "\($0.name), the lead, can hand it out" } : nil)
                    }
                    .buttonStyle(ProjectsRowPress())
                    Button {
                        Haptic.tap()
                        if due == nil { due = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: .now)) }
                        withAnimation(.smooth) { choosingDay.toggle() }
                    } label: {
                        row(.schedule, due.map { "Due \(projectsShortDay($0))" } ?? "No due date")
                    }
                    .buttonStyle(ProjectsRowPress())
                    .projectsDivider(true)
                    if choosingDay {
                        VStack(spacing: 4) {
                            DatePicker("Due", selection: Binding(get: { due ?? .now }, set: { due = $0 }),
                                       in: Calendar.current.startOfDay(for: .now)...(Calendar.current.date(byAdding: .day, value: 365, to: .now) ?? .now),
                                       displayedComponents: .date)
                                .datePickerStyle(.graphical)
                                .tint(Palette.accent)
                                .labelsHidden()
                            Button("No due date") {
                                withAnimation(.smooth) { due = nil; choosingDay = false }
                            }
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.textDim)
                            .padding(.bottom, 10)
                        }
                        .padding(.horizontal, 8)
                        .projectsDivider(true, indent: 0)
                        .transition(.opacity)
                    }
                }
                if let error { Notice(text: error) }
                ProjectsPill(label: "Add task", busy: busy, enabled: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    Task { await save() }
                }
            }
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 20, trailing: 20))
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focus = 0 }
    }

    private func row(_ icon: Ic, _ title: String, sub: String? = nil) -> some View {
        HStack(spacing: 16) {
            Icon(icon).foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16)).foregroundStyle(Palette.text)
                if let sub { Text(sub).font(.system(size: 12.5)).foregroundStyle(Palette.textFaint) }
            }
            Spacer(minLength: 0)
            Icon(.chevronRightRounded, size: 24).foregroundStyle(Palette.textFaint)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(.rect)
    }

    private func save() async {
        busy = true
        error = nil
        do {
            _ = try await session.api.createTask(
                project.id,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
                ownerId: owner?.id,
                due: due
            )
            Haptic.success()
            dismiss()
        } catch is CancellationError {
            busy = false
        } catch {
            busy = false
            self.error = error.localizedDescription
        }
    }
}
