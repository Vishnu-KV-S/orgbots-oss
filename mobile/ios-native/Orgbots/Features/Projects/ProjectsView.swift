import SwiftUI

/// The Projects tab: the person's projects, pinned first — a person's bot teams gathered
/// around one piece of ongoing work, each with its conversations, its teams' files and
/// the instructions every bot in it works under.
struct ProjectsView: View {
    @Environment(Session.self) private var session
    @State private var projects: [Project]?
    @State private var error: String?
    @State private var query = ""
    @State private var creating = false
    @State private var editing: Project?
    @State private var deleting: Project?
    @State private var opened: Project?

    private var visible: [Project] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = (projects ?? []).filter { p in
            q.isEmpty || p.name.lowercased().contains(q) || p.description.lowercased().contains(q)
                || p.bots.contains { $0.name.lowercased().contains(q) }
        }
        // Pinned first; otherwise the server's order (most recently active first).
        return all.filter(\.pinned) + all.filter { !$0.pinned }
    }

    var body: some View {
        ShellPage("Projects", leading: .menu, refresh: load) {
            Button { create() } label: { Icon(.add) }
                .accessibilityLabel("New project")
        } header: {
            if let projects, !projects.isEmpty {
                GlassSearchField(prompt: "Search projects", text: $query)
            }
        } content: {
            content
        }
        .onAppear { Task { await load() } }
        .navigationDestination(item: $opened) { p in ProjectView(project: p) }
        .solidSheet(isPresented: $creating) {
            EditProjectView { made in
                creating = false
                Task { await load(); opened = made }
            }
        }
        .solidSheet(item: $editing) { p in
            EditProjectView(project: p) { _ in
                editing = nil
                Task { await load() }
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let p = deleting { delete(p) } }
        } message: {
            Text("Its agents, chats and files stay; they are just no longer in a project.")
        }
    }

    @ViewBuilder private var content: some View {
        if projects == nil {
            SwiftUI.Group {
                if let error { Notice(text: error).padding(24) } else { ProgressView() }
            }
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical) { h, _ in h * 0.6 }
        } else if projects?.isEmpty == true {
            ProjectsFirstProject { create() }
                .containerRelativeFrame(.vertical) { h, _ in h * 0.72 }
        } else if visible.isEmpty {
            Text("Nothing matches “\(query)”.").font(.system(size: 16)).foregroundStyle(Palette.textFaint)
                .frame(maxWidth: .infinity).padding(.top, 48)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { i, p in
                    Button { Haptic.tap(); opened = p } label: { ProjectsCard(project: p) }
                        .buttonStyle(PressScale(scale: 0.98))
                        .contextMenu {
                            Button { pin(p) } label: { Label { Text(p.pinned ? "Unpin" : "Pin to top") } icon: { Icon(p.pinned ? .pushPinOutlined : .pushPin) } }
                            Button { editing = p } label: { Label { Text("Edit project") } icon: { Icon(.editOutlined) } }
                            Button(role: .destructive) { deleting = p } label: { Label { Text("Delete project") } icon: { Icon(.deleteOutline) } }
                        }
                        .riseIn(i)
                }
            }
            .padding(.horizontal, 16)
            .animation(.smooth, value: visible.map(\.id))
        }
    }

    private func create() {
        Haptic.tap()
        creating = true
    }

    private func load() async {
        do {
            projects = try await session.api.listProjects()
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func pin(_ p: Project) {
        Haptic.tap()
        if let i = projects?.firstIndex(where: { $0.id == p.id }) { projects?[i].pinned.toggle() }
        Task {
            await attempt(session, "Couldn’t change") { _ = try await session.api.updateProject(p.id, ["pinned": .bool(!p.pinned)]) }
            await load()
        }
    }

    private func delete(_ p: Project) {
        Task {
            await attempt(session, "Couldn’t delete") {
                try await session.api.deleteProject(p.id)
                withAnimation { projects?.removeAll { $0.id == p.id } }
            }
        }
    }
}

/// No projects yet: a row of quiet tiles around one bright one, as Claude's is, and
/// what a project is for.
private struct ProjectsFirstProject: View {
    var onCreate: () -> Void
    private let icons: [Ic] = [.schedule, .menuBookOutlined, .projects, .editNote, .public]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ForEach(Array(icons.enumerated()), id: \.offset) { i, icon in
                    Icon(icon, size: 24)
                        .foregroundStyle(i == 2 ? Palette.onAccent : Palette.textFaint)
                        .frame(width: 52, height: 52)
                        .background(i == 2 ? Palette.accent : Palette.surface, in: .rect(cornerRadius: 14, style: .continuous))
                        .opacity(i == 2 ? 1 : (i == 1 || i == 3 ? 0.7 : 0.35))
                }
            }
            .riseIn()
            Text("Create your first project")
                .font(.system(size: 20, weight: .semibold)).tracking(-0.4)
                .foregroundStyle(Palette.text).multilineTextAlignment(.center)
                .padding(.top, 26)
            Text("A project gathers agent teams around one piece of ongoing work, with its own chats, files and instructions every agent in it follows.")
                .font(.system(size: 15.5)).lineSpacing(15.5 * 0.25)
                .foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                .padding(.top, 8)
            ProjectsPill(label: "Create a project", kind: .secondary, expand: false, action: onCreate)
                .padding(.top, 22)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
    }
}

/// One project in the list: its name, what it is, its bots' heads and how it is doing.
struct ProjectsCard: View {
    var project: Project

    private var status: String {
        project.needsAttention ? "Needs you" : project.working ? "Working…" : timeAgo(project.lastActive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(project.name).font(.system(size: 17, weight: .semibold)).tracking(-0.3)
                    .foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 0)
                if project.pinned { Icon(.pushPin, size: 14).foregroundStyle(Palette.textFaint) }
            }
            if !project.description.isEmpty {
                Text(project.description).font(.system(size: 14.5)).lineSpacing(14.5 * 0.2)
                    .foregroundStyle(Palette.textFaint).lineLimit(2).padding(.top, 4)
            }
            HStack(spacing: 0) {
                ProjectsHeads(bots: project.bots, size: 28)
                    .padding(.trailing, project.bots.isEmpty ? 0 : 10)
                Text(project.bots.isEmpty ? "No agents yet" : "\(project.bots.count) \(project.bots.count == 1 ? "bot" : "bots")")
                    .font(.system(size: 13.5)).foregroundStyle(Palette.textDim).lineLimit(1)
                Spacer(minLength: 6)
                if project.tasksOpen > 0 {
                    HStack(spacing: 3) {
                        Icon(.rule, size: 13)
                        Text("\(project.tasksOpen)").font(.system(size: 13))
                    }
                    .foregroundStyle(Palette.textFaint)
                    .padding(.trailing, 10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(project.tasksOpen) open tasks")
                }
                ProjectsStatusText(text: status, strong: project.needsAttention, live: project.working && !project.needsAttention)
            }
            .padding(.top, 14)
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 14, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .projectsCard()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A project's state in words; a working one shimmers softly.
private struct ProjectsStatusText: View {
    var text: String
    var strong: Bool
    var live: Bool

    var body: some View {
        if live {
            Text(text).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                .phaseAnimator([1.0, 0.45]) { v, phase in v.opacity(phase) } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            Text(text).font(.system(size: 13, weight: strong ? .semibold : .regular)).foregroundStyle(strong ? Palette.text : Palette.textFaint)
        }
    }
}

/// A project's bots as a little stack of live heads.
struct ProjectsHeads: View {
    var bots: [ProjectBot]
    var size: CGFloat = 28
    var max = 4

    var body: some View {
        let shown = Array(bots.prefix(max))
        if !shown.isEmpty {
            let step = size * 0.62
            ZStack(alignment: .leading) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                    BotAvatar(botId: b.id, appearance: b.appearance, mood: b.working ? "thinking" : "idle", size: size, working: b.working)
                        .offset(x: CGFloat(i) * step)
                }
            }
            .frame(width: size + step * CGFloat(shown.count - 1), height: size, alignment: .leading)
        }
    }
}
