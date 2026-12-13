import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A space's spreadsheets — the person's main space (their main agents') or a project's —
/// with a picker between them. Sheets are made here, imported from an `.xlsx` or `.csv`
/// file, renamed, exported and deleted; one opens in `SheetView`.
struct SheetsView: View {
    var projectId: String? = nil

    @Environment(Session.self) private var session
    @State private var selected: String??
    @State private var projects: [Project] = []
    @State private var space: SheetSpace?
    @State private var sheets: [SheetBrief]?
    @State private var error: String?
    @State private var importing = false
    @State private var picking = false
    @State private var naming: SheetListPrompt?
    @State private var name = ""
    @State private var deleting: SheetBrief?
    @State private var opened: SheetBrief?
    @State private var export: SheetExport?

    /// The space in view: a project, or nil for the main space.
    private var current: String? { selected ?? projectId }

    var body: some View {
        ShellPage("Sheets", subtitle: subtitle, leading: .back, refresh: load) {
            Button { Haptic.tap(); picking = true } label: { Icon(.uploadOutlined) }
                .accessibilityLabel("Import .xlsx or .csv")
                .disabled(importing)
            Button { startNew() } label: { Icon(.add) }
                .accessibilityLabel("New sheet")
        } header: {
            header
        } content: {
            content
        }
        .task {
            async let a: Void = load()
            async let b: Void = loadProjects()
            _ = await (a, b)
        }
        .onAppear {
            // Back from a sheet: it may have been renamed, changed or deleted.
            if sheets != nil { Task { await load() } }
        }
        .navigationDestination(item: $opened) { SheetView(sheetId: $0.id, title: $0.name) }
        .fileImporter(isPresented: $picking, allowedContentTypes: sheetFileTypes) { result in
            switch result {
            case .success(let url): Task { await importFile(url) }
            case .failure(let e): session.say("Couldn’t open files: \(e.localizedDescription)")
            }
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Budget", text: $name).textInputAutocapitalization(.sentences)
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming?.action ?? "OK") { submitName() }
        }
        .confirmationDialog(
            "Delete \(deleting?.name ?? "")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { sheet in
            Button("Delete", role: .destructive) { Task { await delete(sheet) } }
        } message: { _ in
            Text("Every tab goes with it, for everyone in this space. This can’t be undone.")
        }
        .solidSheet(item: $export) { SheetShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
    }

    private var subtitle: String? {
        guard let space else { return nil }
        return current == nil ? "Yours and your main agents’" : "Shared by \(sheetSpaceName(space.label))’s people and agents"
    }

    // MARK: header

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetSpacePicker(projects: projects, selected: current, onSelect: switchTo)
            if importing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.mini).tint(Palette.textDim)
                    Text("Importing…").font(.system(size: 14)).foregroundStyle(Palette.textDim)
                }
            }
            if let error, sheets != nil { FilesNotice(error) }
        }
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if let sheets {
            if sheets.isEmpty {
                FilesEmpty(
                    icon: .sheets, iconSize: 40,
                    title: "No sheets here yet", titleSize: 19,
                    message: "Budgets, trackers and lists, with formulas, shared with \(current == nil ? "your main agents" : "the agents in this project"). Start one, or import an Excel or CSV file."
                ) {
                    VStack(spacing: 12) {
                        FilesPill(label: "New sheet", icon: .add, expand: false) { startNew() }
                        FilesPill(label: "Import a file", icon: .uploadOutlined, kind: .secondary, expand: false) { Haptic.tap(); picking = true }
                            .disabled(importing)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 32).padding(.top, 48).padding(.bottom, 16)
                .riseIn()
            } else {
                FilesRowGroup {
                    ForEach(Array(sheets.enumerated()), id: \.element.id) { i, sheet in
                        if i > 0 { FilesRowDivider() }
                        HStack(spacing: 0) {
                            Button {
                                Haptic.tap()
                                opened = sheet
                            } label: {
                                SheetListRow(sheet: sheet)
                            }
                            .buttonStyle(FilesRowPress())
                            Menu { menu(sheet) } label: {
                                Icon(.more, size: 24).foregroundStyle(Palette.textFaint)
                                    .frame(width: 48, height: 48)
                                    .contentShape(.rect)
                            }
                            .accessibilityLabel("More")
                            .padding(.trailing, 4)
                        }
                        .contextMenu { menu(sheet) }
                    }
                }
                .padding(.horizontal, 16)
                .riseIn()
            }
        } else if let error {
            VStack(spacing: 10) {
                FilesNotice(error)
                FilesPill(label: "Try again", kind: .secondary) { Task { await load() } }
            }
            .padding(24).padding(.top, 40)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
        }
    }

    @ViewBuilder private func menu(_ sheet: SheetBrief) -> some View {
        Button { Haptic.tap(); opened = sheet } label: { Label { Text("Open") } icon: { Icon(.sheets) } }
        Button { askRename(sheet) } label: { Label { Text("Rename") } icon: { Icon(.editOutlined) } }
        Button { Task { await exportSheet(sheet, format: "xlsx") } } label: {
            Label { Text("Export as Excel (.xlsx)") } icon: { Icon(.downloadOutlined) }
        }
        Button { Task { await exportSheet(sheet, format: "csv") } } label: {
            Label { Text("Export first tab as .csv") } icon: { Icon(.downloadOutlined) }
        }
        Divider()
        Button(role: .destructive) { deleting = sheet } label: { Label { Text("Delete") } icon: { Icon(.deleteOutline) } }
    }

    // MARK: work

    private func loadProjects() async {
        // On failure the picker keeps to the space it opened on.
        if let found = try? await session.api.listProjects() { projects = found }
    }

    private func load() async {
        let asked = current
        do {
            let found = try await session.api.listSheets(projectId: asked)
            // The person may have switched spaces while this was out.
            guard asked == current else { return }
            space = found.space
            sheets = found.sheets
            error = nil
        } catch is CancellationError {
        } catch {
            if asked == current { self.error = error.localizedDescription }
        }
    }

    private func switchTo(_ id: String?) {
        guard id != current else { return }
        Haptic.tap()
        selected = .some(id)
        sheets = nil
        error = nil
        Task { await load() }
    }

    private func startNew() {
        Haptic.tap()
        name = ""
        naming = .new
    }

    private func askRename(_ sheet: SheetBrief) {
        name = sheet.name
        naming = .rename(sheet)
    }

    private func submitName() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = naming
        naming = nil
        guard !typed.isEmpty, let prompt else { return }
        switch prompt {
        case .new:
            Task {
                do {
                    let made = try await session.api.createSheet(name: typed, projectId: current)
                    opened = made.brief
                } catch {
                    session.say("Couldn’t create it: \(error.localizedDescription)")
                }
            }
        case .rename(let sheet):
            guard typed != sheet.name else { return }
            Task {
                do {
                    _ = try await session.api.renameSheet(sheet.id, name: typed)
                    await load()
                } catch {
                    session.say("Couldn’t rename it: \(error.localizedDescription)")
                }
            }
        }
    }

    private func delete(_ sheet: SheetBrief) async {
        do {
            try await session.api.deleteSheet(sheet.id)
            withAnimation { sheets?.removeAll { $0.id == sheet.id } }
            await load()
        } catch {
            session.say("Couldn’t delete it: \(error.localizedDescription)")
        }
    }

    private func importFile(_ url: URL) async {
        let file: (name: String, data: Data)
        do {
            file = try await sheetReadPicked(url)
        } catch {
            session.say(error is SheetTooBig ? error.localizedDescription : "Couldn’t open files: \(error.localizedDescription)")
            return
        }
        importing = true
        defer { importing = false }
        do {
            let made = try await session.api.importSheet(fileName: file.name, data: file.data, projectId: current)
            session.say("Imported \(made.name)")
            await load()
        } catch {
            session.say("Couldn’t import \(file.name): \(error.localizedDescription)")
        }
    }

    private func exportSheet(_ sheet: SheetBrief, format: String) async {
        export = await sheetExport(session, id: sheet.id, name: sheet.name, format: format)
    }
}

private enum SheetListPrompt {
    case new, rename(SheetBrief)
    var title: String { if case .new = self { "New sheet" } else { "Rename sheet" } }
    var action: String { if case .new = self { "Create" } else { "Rename" } }
}

/// What a space is called on screen: "Main", or the project's name.
func sheetSpaceName(_ label: String) -> String { label.isEmpty || label == "main" ? "Main" : label }

/// Who changed a sheet last, and when: "Updated by Asha · 2h ago".
func sheetChanged(_ s: SheetBrief) -> String {
    let when = timeAgo(s.updatedAt)
    let ago = when == "now" ? "just now" : "\(when) ago"
    return s.updatedBy.isEmpty ? "Updated \(ago)" : "Updated by \(s.updatedBy) · \(ago)"
}

/// "Main" and each project, as a row of chips.
private struct SheetSpacePicker: View {
    var projects: [Project]
    var selected: String?
    var onSelect: (String?) -> Void

    var body: some View {
        // The space it opened on stays a choice even before the projects arrive.
        let known = selected == nil || projects.contains { $0.id == selected }
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(nil, "Main", .bots)
                if !known { chip(selected, "This project", .projects) }
                ForEach(projects) { chip($0.id, $0.name, .projects) }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(height: 40)
    }

    private func chip(_ id: String?, _ label: String, _ icon: Ic) -> some View {
        FilesChip(label: label, icon: icon, on: selected == id, minHeight: 40, maxWidth: 220) { onSelect(id) }
    }
}

/// One sheet in the list: its tabs, and who changed it last.
private struct SheetListRow: View {
    var sheet: SheetBrief

    var body: some View {
        let tabs = sheet.tabs.count
        HStack(spacing: 16) {
            Icon(.sheets, size: 24).foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 2) {
                Text(sheet.name).font(.system(size: 16.5, weight: .semibold)).tracking(-0.2)
                    .foregroundStyle(Palette.text).lineLimit(1)
                Text(tabs <= 1 ? (sheet.tabs.first ?? "No tabs") : "\(tabs) tabs · \(sheet.tabs.joined(separator: ", "))")
                    .font(.system(size: 13.5)).foregroundStyle(Palette.textDim).lineLimit(1)
                Text(sheetChanged(sheet)).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 18).padding(.trailing, 4).padding(.vertical, 8)
        .frame(minHeight: 72)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: files in and out

/// The files a sheet can be made from.
let sheetFileTypes: [UTType] = [
    UTType(filenameExtension: "xlsx"), UTType(filenameExtension: "xlsm"), .commaSeparatedText, .tabSeparatedText,
].compactMap { $0 }

/// The largest file the server takes.
let sheetMaxUploadBytes = 200 * 1024 * 1024

struct SheetTooBig: LocalizedError {
    var name: String
    var errorDescription: String? { "\(name) is over \(sheetMaxUploadBytes / (1024 * 1024)) MB" }
}

/// A picked file's name and bytes, read off the main thread.
nonisolated func sheetReadPicked(_ url: URL) async throws -> (name: String, data: Data) {
    try await Task.detached {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > sheetMaxUploadBytes {
            throw SheetTooBig(name: name)
        }
        return (name, try Data(contentsOf: url))
    }.value
}

/// A downloaded export, ready for the share sheet.
struct SheetExport: Identifiable {
    let id = UUID()
    var url: URL
}

/// Downloads the sheet as a file (every tab as `.xlsx`, or one tab as `.csv`) for the
/// share sheet, from which it can be saved to Files or opened in another app.
func sheetExport(_ session: Session, id: String, name: String, format: String = "xlsx", tab: String? = nil) async -> SheetExport? {
    session.say("Exporting \(name)…")
    do {
        let data = try await session.api.data(session.api.sheetExportURL(id, format: format, tab: tab))
        let safe = name.replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "_", options: .regularExpression)
        let dir = FileManager.default.temporaryDirectory.appending(path: "sheets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "\(safe).\(format)")
        try data.write(to: url)
        session.toast = nil
        return SheetExport(url: url)
    } catch {
        session.say("Couldn’t export \(name): \(error.localizedDescription)")
        return nil
    }
}

/// The system share sheet for one file.
struct SheetShareSheet: UIViewControllerRepresentable {
    var url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
