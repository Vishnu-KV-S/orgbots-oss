import QuickLook
import SwiftUI

/// One file from the team's drive. Text reads as a reply does and can be edited; an
/// image shows itself; a PDF or a document opens in QuickLook and shows the text read
/// out of it. A save names the version that was opened, so it never silently undoes a
/// bot's newer change: the server refuses it (409), and this says so.
struct FileDetailView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let bot: Bot

    /// From the listing (no contents); the full file loads on open.
    @State private var file: TeamFile
    @State private var loaded = false
    @State private var error: String?

    /// Editing: the draft, and whether the save was refused for a newer change.
    @State private var draft: String?
    @State private var saving = false
    @State private var conflict = false
    @State private var saved = 0

    @State private var opening = false
    @State private var previewURL: URL?
    @State private var renaming = false
    @State private var newPath = ""
    @State private var confirmDelete = false
    @FocusState private var editorFocused: Bool

    init(bot: Bot, file: TeamFile) {
        self.bot = bot
        _file = State(initialValue: file)
    }

    private var api: API { session.api }
    private var trashed: Bool { file.deletedAt != nil }
    private var editing: Bool { draft != nil }
    private var canEdit: Bool { loaded && !file.binary && !trashed && !editing }
    private var rawURL: URL { api.rawFileURL(bot.id, fileId: file.id) }

    var body: some View {
        content
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .pageBackground()
            .navigationTitle(file.name)
            .toolbarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task { if !loaded { await load() } }
            .quickLookPreview($previewURL)
            .sensoryFeedback(.success, trigger: saved)
            .alert("Rename or move", isPresented: $renaming) {
                TextField("Path", text: $newPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Save") { Task { await rename() } }
            } message: {
                Text("End it with / to move the file into that folder.")
            }
            .confirmationDialog("Delete \(file.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            } message: {
                Text("It goes to Recently deleted, where you can restore it.")
            }
    }

    @ViewBuilder private var content: some View {
        if !loaded {
            if let error {
                FilesFailed(message: error) { await load() }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if editing {
            editor
        } else {
            reader
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if loaded && !editing {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if canEdit {
                    Button { edit() } label: { Icon(.editOutlined) }
                        .accessibilityLabel("Edit")
                }
                if !trashed {
                    ShareLink(item: FilesSharedFile(request: api.request(rawURL), name: file.name),
                              preview: SharePreview(file.name)) {
                        Icon(.filesShare)
                    }
                    .accessibilityLabel("Share")
                    Menu {
                        Button {
                            newPath = file.path
                            renaming = true
                        } label: { Label { Text("Rename or move") } icon: { Icon(.driveFileMoveOutline) } }
                        Button {
                            Task { await act("Couldn’t change the lock") { try await api.lockFile(bot.id, fileId: file.id, locked: !file.locked) } }
                        } label: {
                            Label { Text(file.locked ? "Unlock" : "Lock") } icon: { Icon(file.locked ? .filesLockOpen : .lockOutline) }
                        }
                        Divider()
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label { Text("Delete") } icon: { Icon(.deleteOutline) }
                        }
                    } label: {
                        Icon(.moreVert)
                    }
                    .accessibilityLabel("More")
                }
            }
        }
    }

    // MARK: reading

    private var info: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.path).font(.system(size: 13.5)).foregroundStyle(Palette.textDim).textSelection(.enabled)
            Text([filesChangedBy(file), "version \(file.version)", file.locked ? "locked: agents can read it but not change it" : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reader: some View {
        let text = file.content ?? ""
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                info.padding(.bottom, 16)
                if let error { FilesNotice(error).padding(.bottom, 12) }
                if trashed {
                    FilesNotice("This file is in Recently deleted.", error: false).padding(.bottom, 10)
                    FilesPill(label: "Restore", icon: .restore) {
                        Task { await act("Couldn’t restore") { try await api.restoreFile(bot.id, fileId: file.id) } }
                    }
                    .padding(.bottom, 16)
                }
                if file.kind == "image" {
                    FilesImage(url: rawURL, name: file.name) { Task { await open() } }
                } else {
                    if file.binary {
                        if !trashed {
                            FilesPill(label: "Open", icon: .openInNew, kind: .secondary, busy: opening) { Task { await open() } }
                                .padding(.bottom, 12)
                        }
                        FilesNotice("A \(file.kind == "file" ? "file" : file.kind) can’t be edited here. \(blank ? "There’s no text in it to show." : "This is the text read out of it.")",
                                    error: false)
                            .padding(.bottom, 16)
                    }
                    if blank && !file.binary {
                        Text("This file is empty.").font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                    } else if !blank {
                        RichText(text: text)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .refreshable { await load() }
    }

    // MARK: editing

    private var editor: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if conflict {
                        FilesNotice("Someone changed this file while you were editing, so it wasn’t saved. Reload to see their version; copy anything of yours you want to keep first.")
                            .padding(.bottom, 10)
                        FilesPill(label: "Reload", kind: .secondary) { Task { await reload() } }
                            .padding(.bottom, 12)
                    }
                    if let error { FilesNotice(error).padding(.bottom, 12) }
                    TextField("", text: Binding(get: { draft ?? "" }, set: { draft = $0 }), axis: .vertical)
                        .font(.system(size: 15.5)).lineSpacing(15.5 * 0.45 - 5)
                        .foregroundStyle(Palette.text)
                        .lineLimit(12...)
                        .focused($editorFocused)
                        .filesField(focused: editorFocused)
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .all)
            HStack(spacing: 10) {
                FilesPill(label: "Cancel", kind: .secondary) { cancelEdit() }
                    .disabled(saving)
                FilesPill(label: "Save", busy: saving) { Task { await save() } }
                    .disabled(conflict)
                    .opacity(conflict ? 0.5 : 1)
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
        }
        .onAppear { editorFocused = true }
    }

    // MARK: actions

    private func load() async {
        do {
            file = try await api.getFile(bot.id, fileId: file.id)
            loaded = true
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func edit() {
        Haptic.tap()
        withAnimation(.smooth) {
            draft = file.content ?? ""
            conflict = false
        }
    }

    private func cancelEdit() {
        withAnimation(.smooth) {
            draft = nil
            conflict = false
        }
    }

    private func save() async {
        guard let text = draft else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let result = try await api.saveFile(bot.id, fileId: file.id, content: text, baseVersion: file.version)
            if !result.id.isEmpty { file = result }
            withAnimation(.smooth) { draft = nil }
            await load()
            saved += 1
            session.say("Saved")
        } catch let e as APIError where e.status == 409 {
            withAnimation(.smooth) { conflict = true }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Someone saved first: take their version, keeping nothing of the draft.
    private func reload() async {
        cancelEdit()
        await load()
    }

    private func rename() async {
        let path = newPath.trimmingCharacters(in: .whitespaces)
        if path.isEmpty || path == file.path { return }
        await act("Couldn’t move") { try await api.moveFile(bot.id, fileId: file.id, path: path) }
    }

    private func delete() async {
        do {
            try await api.deleteFile(bot.id, fileId: file.id)
            dismiss()
        } catch {
            session.say("Couldn’t delete: \(error.localizedDescription)")
        }
    }

    private func act(_ failure: String, _ work: () async throws -> Void) async {
        do {
            try await work()
            await load()
        } catch is CancellationError {} catch {
            session.say("\(failure): \(error.localizedDescription)")
        }
    }

    /// A PDF, a document or an image, in QuickLook: downloaded with the session first.
    private func open() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let url = try await FilesDownload.fetch(api.request(rawURL), name: file.name)
            if QLPreviewController.canPreview(url as NSURL) {
                previewURL = url
            } else {
                session.say("Nothing on this phone could open \(file.name).")
            }
        } catch {
            session.say("Nothing on this phone could open \(file.name).")
        }
    }
}

/// An image from the drive, loaded with the session; a tap opens it in QuickLook.
private struct FilesImage: View {
    @Environment(Session.self) private var session
    var url: URL
    var name: String
    var onOpen: () -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        SwiftUI.Group {
            if let image {
                Button(action: onOpen) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: Radii.md))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
            } else if failed {
                FilesNotice("The image couldn’t be loaded.", error: false)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(48)
            }
        }
        .task(id: url) {
            do {
                image = UIImage(data: try await session.api.data(url))
                failed = image == nil
            } catch is CancellationError {} catch { failed = true }
        }
    }
}
