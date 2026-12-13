import SwiftUI

/// The Files tab: every file the bots have saved, in one place — each project's teams'
/// drives under the project, then the drives of teams in no project — with the main
/// space's sheets beside them. A file opens through its team. The drives are read again
/// each time the tab comes back into view.
struct FilesView: View {
    @Environment(Session.self) private var session
    @State private var sections: [FilesSection]?
    @State private var error: String?
    @State private var query = ""
    @State private var opened: FilesItem?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private var visible: [FilesSection] {
        let q = trimmed
        return (sections ?? []).map { s in
            FilesSection(id: s.id, title: s.title, files: s.files.filter { q.isEmpty || $0.file.path.lowercased().contains(q) })
        }.filter { !$0.files.isEmpty }
    }

    var body: some View {
        ShellPage("Files", leading: .menu, refresh: load) {
            // The main space's spreadsheets, kept beside the drives.
            NavigationLink { SheetsView() } label: { Icon(.sheets) }
                .accessibilityLabel("Sheets")
        } header: {
            GlassSearchField(prompt: "Search files", text: $query)
        } content: {
            content
        }
        .task { await load() }
        .navigationDestination(item: $opened) { FileDetailView(bot: $0.lead, file: $0.file) }
    }

    @ViewBuilder private var content: some View {
        if sections == nil {
            SwiftUI.Group {
                if let error {
                    FilesNotice(error).padding(24)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity).padding(.top, 120)
        } else {
            let shown = visible
            if shown.isEmpty {
                FilesEmpty(
                    icon: .folderOutlined,
                    title: trimmed.isEmpty ? "No files yet" : "Nothing matches “\(query)”.",
                    message: trimmed.isEmpty ? "Research notes, drafts and reports your agents save show up here, by project." : nil
                )
                .padding(.horizontal, 36).padding(.top, 56)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { section in
                        GroupLabel(section.title)
                        FilesRowGroup {
                            ForEach(Array(section.files.enumerated()), id: \.element.id) { i, item in
                                if i > 0 { FilesRowDivider() }
                                Button {
                                    Haptic.tap()
                                    opened = item
                                } label: {
                                    FilesRow(file: item.file)
                                }
                                .buttonStyle(FilesRowPress())
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 8)
                        .riseIn()
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            let bots = try await session.api.listBots()
            let projects = try await session.api.listProjects()
            let byId = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var out: [FilesSection] = []
            for project in projects {
                let drives = try await session.api.projectFiles(project.id)
                out.append(FilesSection(id: "project-\(project.id)", title: project.name, files: drives.flatMap { d in
                    guard let lead = byId[d.leadId] else { return [FilesItem]() }
                    return d.files.map { FilesItem(lead: lead, file: $0) }
                }))
            }
            // Teams outside any project, each by its lead.
            for lead in bots where lead.parentBotId == nil && lead.projectId == nil {
                let drive = try await session.api.listFiles(lead.id)
                if drive.files.isEmpty { continue }
                out.append(FilesSection(id: "team-\(lead.id)", title: "\(lead.name)’s team", files: drive.files.map { FilesItem(lead: lead, file: $0) }))
            }
            sections = out
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }
}

/// One section of the Files tab: a project's drives, or a team's outside any project.
private struct FilesSection: Identifiable {
    var id: String
    var title: String
    var files: [FilesItem]
}

private struct FilesItem: Identifiable, Hashable {
    var lead: Bot
    var file: TeamFile
    var id: String { "\(lead.id)/\(file.id)" }
}

/// One team's shared drive, reached through any bot on the team: the files a bot and
/// its helpers have saved for each other, by folder, and what was deleted recently.
/// Searching asks the server, which looks inside the files too and shows the text
/// around the first hit.
struct TeamFilesView: View {
    @Environment(Session.self) private var session
    let bot: Bot

    @State private var drive: TeamFiles?
    @State private var matches: [TeamFile]?
    @State private var error: String?
    @State private var query = ""
    @State private var showTrash = false
    @State private var uploading = 0

    @State private var newFile = false
    @State private var uploadSheet = false
    @State private var uploadChoice: (source: AttachSource, folder: String?)?
    @State private var uploadFolder: String?
    @State private var pickSource: AttachSource?

    @State private var renaming: TeamFile?
    @State private var newPath = ""
    @State private var deleting: TeamFile?
    @State private var uploaded = 0
    @State private var opened: TeamFile?

    private var api: API { session.api }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            // While files go up: what is happening, where the upload button was.
            if uploading > 0 {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.mini).tint(Palette.textDim)
                    Text(uploading == 1 ? "Uploading 1 file…" : "Uploading \(uploading) files…")
                        .font(.system(size: 14)).foregroundStyle(Palette.textDim)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Palette.raised)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            GlassSearchField(prompt: "Search names and contents", text: $query)
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            if let error, drive != nil {
                FilesNotice(error).padding(.horizontal, 16).padding(.vertical, 4)
            }
            content
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(FilesGround.page.ignoresSafeArea())
        .navigationTitle("Files")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if uploading == 0 {
                    Button {
                        Haptic.tap()
                        uploadSheet = true
                    } label: { Icon(.uploadOutlined) }
                        .accessibilityLabel("Upload")
                }
                Button {
                    Haptic.tap()
                    newFile = true
                } label: { Icon(.noteAddOutlined) }
                    .accessibilityLabel("New file")
            }
        }
        .animation(.smooth(duration: 0.2), value: uploading)
        .task { await load() }
        .task(id: query) {
            if !searching {
                matches = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            await search()
        }
        .sensoryFeedback(.success, trigger: uploaded)
        .navigationDestination(item: $opened) { f in FileDetailView(bot: bot, file: f) }
        .solidSheet(isPresented: $newFile) {
            FilesNewFileSheet(bot: bot) { Task { await load() } }
        }
        .solidSheet(isPresented: $uploadSheet, onDismiss: {
            if let choice = uploadChoice {
                uploadChoice = nil
                uploadFolder = choice.folder
                pickSource = choice.source
            }
        }) {
            FilesUploadSheet(folders: folders) { source, folder in
                uploadChoice = (source, folder)
                uploadSheet = false
            }
        }
        .attachmentPicker(source: $pickSource) { files in
            Task { await upload(files, folder: uploadFolder) }
        }
        .alert("Rename or move", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Path", text: $newPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let f = renaming { Task { await move(f) } } }
        } message: {
            Text("End it with / to move the file into that folder.")
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let f = deleting { Task { await delete(f) } } }
        } message: {
            Text("It goes to Recently deleted, where you can restore it.")
        }
    }

    /// The folders files are in now, for the upload sheet.
    private var folders: [String] {
        Array(Set((drive?.files ?? []).map(\.folder).filter { !$0.isEmpty })).sorted()
    }

    @ViewBuilder private var content: some View {
        if let drive {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if searching { results } else { folderSections(drive) }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable { await load() }
        } else if let error {
            FilesFailed(message: error) { await load() }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var results: some View {
        if let matches {
            if matches.isEmpty {
                Text("Nothing matches “\(query)”.")
                    .font(.system(size: 16)).foregroundStyle(Palette.textFaint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.top, 48)
            } else {
                FilesSectionLabel("\(matches.count) found")
                group(matches, place: true)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
        }
    }

    @ViewBuilder private func folderSections(_ drive: TeamFiles) -> some View {
        if drive.files.isEmpty {
            VStack(spacing: 12) {
                FilesEmpty(
                    icon: .folderOpenOutlined, iconSize: 48,
                    title: "No files yet", titleSize: 20, titleWeight: .bold,
                    message: "What \(bot.name) and its helpers save lands here, and so do your uploads.",
                    messageColor: Palette.textDim
                )
                FilesPill(label: "New file", icon: .add) {
                    Haptic.tap()
                    newFile = true
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.top, 48).padding(.bottom, 16)
            .riseIn()
        }
        // Folders in path order, the top level first; files by name within each.
        let byFolder = Dictionary(grouping: drive.files) { $0.folder.isEmpty ? "/" : $0.folder }
        let order = byFolder.keys.sorted { a, b in
            if a == "/" { return b != "/" }
            if b == "/" { return false }
            return a.lowercased() < b.lowercased()
        }
        ForEach(order, id: \.self) { folder in
            FilesSectionLabel(filesFolderLabel(folder))
            group((byFolder[folder] ?? []).sorted { $0.name.lowercased() < $1.name.lowercased() })
        }
        if !drive.trash.isEmpty {
            Button {
                Haptic.tap()
                withAnimation(.smooth(duration: 0.25)) { showTrash.toggle() }
            } label: {
                HStack(spacing: 16) {
                    Icon(.deleteOutline, size: 24).foregroundStyle(Palette.textDim)
                    Text("Recently deleted (\(drive.trash.count))").font(.system(size: 15)).foregroundStyle(Palette.textDim)
                    Spacer(minLength: 0)
                    Icon(showTrash ? .expandLess : .expandMore, size: 24).foregroundStyle(Palette.textFaint)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 56)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .accessibilityAddTraits(showTrash ? .isSelected : [])
            if showTrash {
                FilesRowGroup(face: FilesGround.card) {
                    ForEach(Array(drive.trash.enumerated()), id: \.element.id) { i, f in
                        if i > 0 { FilesRowDivider() }
                        HStack(spacing: 0) {
                            Button {
                                Haptic.tap()
                                opened = f
                            } label: {
                                FilesRow(file: f, place: f.folder, boxed: false)
                            }
                            .buttonStyle(FilesRowPress())
                            Button {
                                Haptic.tap()
                                Task { await restore(f) }
                            } label: {
                                Text("Restore").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                                    .padding(.horizontal, 12)
                                    .frame(minWidth: 48, minHeight: 48)
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(PressScale())
                            .padding(.trailing, 8)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// Files in one card, each opening on a tap, with its options on a long press.
    private func group(_ files: [TeamFile], place: Bool = false) -> some View {
        FilesRowGroup(face: FilesGround.card) {
            ForEach(Array(files.enumerated()), id: \.element.id) { i, f in
                if i > 0 { FilesRowDivider() }
                Button {
                    Haptic.tap()
                    opened = f
                } label: {
                    FilesRow(file: f, place: place ? f.folder : nil, boxed: false)
                }
                .buttonStyle(FilesRowPress())
                .contextMenu { menu(f) }
            }
        }
    }

    @ViewBuilder private func menu(_ f: TeamFile) -> some View {
        Button {
            newPath = f.path
            renaming = f
        } label: { Label { Text("Rename or move") } icon: { Icon(.driveFileMoveOutline) } }
        Button { Task { await lock(f) } } label: {
            Label { Text(f.locked ? "Unlock" : "Lock") } icon: { Icon(f.locked ? .filesLockOpen : .lockOutline) }
        }
        Divider()
        Button(role: .destructive) { deleting = f } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
    }

    // MARK: actions

    private func load() async {
        do {
            drive = try await api.listFiles(bot.id)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        if searching { await search() }
    }

    private func search() async {
        let q = query
        do {
            let found = try await api.listFiles(bot.id, q: q)
            // A newer search may have started while this one was out.
            if q == query { matches = found.matches ?? [] }
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    /// Photos, the camera or any file, into a folder of the person's choosing (by
    /// default, today's attachments folder, as the web app uploads).
    private func upload(_ files: [Upload], folder: String?) async {
        guard !files.isEmpty else { return }
        uploading += files.count
        defer { uploading -= files.count }
        do {
            _ = try await api.uploadFiles(bot.id, files, folder: folder)
            uploaded += 1
            session.say(files.count == 1 ? "Uploaded \(files[0].name)" : "Uploaded \(files.count) files")
            await load()
        } catch {
            session.say("Couldn’t upload: \(error.localizedDescription)")
        }
    }

    private func restore(_ f: TeamFile) async {
        do {
            try await api.restoreFile(bot.id, fileId: f.id)
            session.say("Restored \(f.name)")
            await load()
        } catch {
            session.say("Couldn’t restore: \(error.localizedDescription)")
        }
    }

    private func lock(_ f: TeamFile) async {
        await attempt(session, "Couldn’t change the lock") { try await api.lockFile(bot.id, fileId: f.id, locked: !f.locked) }
        await load()
    }

    private func move(_ f: TeamFile) async {
        let path = newPath.trimmingCharacters(in: .whitespaces)
        if path.isEmpty || path == f.path { return }
        await attempt(session, "Couldn’t move") { try await api.moveFile(bot.id, fileId: f.id, path: path) }
        await load()
    }

    private func delete(_ f: TeamFile) async {
        await attempt(session, "Couldn’t delete") { try await api.deleteFile(bot.id, fileId: f.id) }
        await load()
    }
}

/// A new text file: its path (folders are part of it) and what it says.
private struct FilesNewFileSheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let bot: Bot
    var onCreated: () -> Void

    @State private var path = "/notes/"
    @State private var content = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: FilesNewFileField?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FilesSectionLabel("Path")
                    TextField("/notes/ideas.md", text: $path)
                        .font(.system(size: 16)).foregroundStyle(Palette.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .path)
                        .filesField(face: FilesGround.card, focused: focus == .path)
                    Text("Folders are part of the path; they appear when a file is in them.")
                        .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                        .padding(.horizontal, 4).padding(.top, 8)
                    FilesSectionLabel("Contents")
                    TextField("Write anything. Markdown works.", text: $content, axis: .vertical)
                        .font(.system(size: 15.5)).lineSpacing(15.5 * 0.45 - 5).foregroundStyle(Palette.text)
                        .lineLimit(8...)
                        .focused($focus, equals: .content)
                        .filesField(face: FilesGround.card, focused: focus == .content)
                    Spacer().frame(height: 16)
                    if let error { FilesNotice(error).padding(.bottom, 12) }
                    FilesPill(label: "Create file", busy: busy) { Task { await create() } }
                }
                .padding(20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(FilesGround.page.ignoresSafeArea())
            .navigationTitle("New file")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Icon(.close) }
                        .accessibilityLabel("Cancel")
                }
            }
            .onAppear { focus = .path }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(!content.isEmpty)
    }

    private func create() async {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty || p.hasSuffix("/") {
            error = "Give the file a name, like /notes/ideas.md"
            return
        }
        if !p.hasPrefix("/") { p = "/\(p)" }
        busy = true
        error = nil
        defer { busy = false }
        do {
            _ = try await session.api.createFile(bot.id, path: p, content: content)
            Haptic.success()
            onCreated()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private enum FilesNewFileField { case path, content }

/// Where an upload goes, then where it comes from (Flutter's `_UploadSheet`).
private struct FilesUploadSheet: View {
    var folders: [String]
    var onPick: (AttachSource, String?) -> Void
    @State private var folder: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                FilesSectionLabel("Upload into").padding(.horizontal, 16)
                FilesFlow {
                    FilesChip(label: "Today’s attachments", on: folder == nil) { folder = nil }
                    ForEach(folders, id: \.self) { f in
                        FilesChip(label: filesFolderLabel(f), on: folder == f) { folder = f }
                    }
                }
                .padding(.horizontal, 16)
                Spacer().frame(height: 8)
                ForEach(AttachSource.allCases) { source in
                    FilesMenuRow(icon: source.icon, label: source.title) { onPick(source, folder) }
                }
                Spacer().frame(height: 8)
            }
            .padding(.top, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
