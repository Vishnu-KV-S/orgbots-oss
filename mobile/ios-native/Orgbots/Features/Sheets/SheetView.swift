import SwiftUI

/// One sheet, as a spreadsheet grid the size of the phone: column letters and row
/// numbers that stay put, both ways scrolling that draws only the cells on screen, and
/// a formula bar showing what the selected cell holds. Tap a cell to select it; tap it
/// again (or the bar) to type, and Return goes on to the cell below. A long press
/// offers rows, columns, sorting and formats; the tabs are along the foot. While it is
/// open it checks every few seconds whether someone (a person or an agent) changed it.
struct SheetView: View {
    let sheetId: String
    /// Shown until the sheet arrives.
    var title: String? = nil
    /// The tab to open on, by name.
    var tab: String? = nil

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var sheet: SheetFull?
    @State private var error: String?
    @State private var tabIndex = 0
    @State private var row = 0
    @State private var col = 0
    @State private var editing = false
    @State private var input = ""
    @FocusState private var focused: Bool

    /// What the person typed and has not come back from the server yet, by tab and
    /// cell, so the grid shows it at once.
    @State private var typed: [String: [String: String]] = [:]
    @State private var typedRevision = 0
    @State private var inFlight = 0
    @State private var queue: Task<Void, Never>?

    @State private var checking = false
    @State private var updatedBy: String?
    @State private var noticeID = 0

    @State private var naming: SheetNamePrompt?
    @State private var name = ""
    @State private var confirming: SheetConfirm?
    @State private var picking = false
    @State private var export: SheetExport?
    @State private var bump = 0

    private var current: SheetTab? {
        guard let sheet, !sheet.tabs.isEmpty else { return nil }
        return sheet.tabs[min(max(tabIndex, 0), sheet.tabs.count - 1)]
    }

    private var ref: String { sheetCellRef(row, col) }

    var body: some View {
        content
            .navigationTitle(sheet?.name ?? title ?? "Sheet")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if inFlight > 0 {
                    ToolbarItem(placement: .topBarTrailing) { ProgressView().controlSize(.mini).tint(Palette.textFaint) }
                        .sharedBackgroundVisibility(.hidden)
                }
                if sheet != nil {
                    ToolbarItem(placement: .topBarTrailing) { moreMenu }
                }
            }
            .task { await load(first: true) }
            .task {
                // Only the sheet in view polls; leaving it cancels this.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    if Task.isCancelled { break }
                    await check()
                }
            }
            .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(naming?.placeholder ?? "", text: $name)
                Button("Cancel", role: .cancel) { naming = nil }
                Button(naming?.action ?? "OK") { submitName() }
            }
            .confirmationDialog(
                confirming?.title ?? "",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible,
                presenting: confirming
            ) { c in
                switch c {
                case .replace: Button("Choose a file") { picking = true }
                case .deleteSheet: Button("Delete", role: .destructive) { Task { await deleteSheet() } }
                case .deleteTab(let i, _): Button("Delete", role: .destructive) { deleteTab(i) }
                }
            } message: { c in
                Text(c.message)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: sheetFileTypes) { result in
                switch result {
                case .success(let url): Task { await replace(from: url) }
                case .failure(let e): session.say(e.localizedDescription)
                }
            }
            .solidSheet(item: $export) { SheetShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
            .sensoryFeedback(.selection, trigger: bump)
            .pageBackground()
    }

    @ViewBuilder private var content: some View {
        if let sheet, let tab = current {
            VStack(spacing: 0) {
                formulaBar
                if let updatedBy {
                    Text("Updated by \(updatedBy)")
                        .font(.system(size: 13)).foregroundStyle(Palette.textDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .background(Palette.raised)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                SheetGrid(
                    tab: tab,
                    typed: typed[tab.name] ?? [:],
                    contentKey: "\(sheet.version)|\(tabIndex)|\(tab.name)|\(typedRevision)",
                    row: row,
                    col: col,
                    onTap: tapCell,
                    onSelect: { r, c in select(r, c) },
                    onAction: cellAction
                )
                .id("\(sheet.id)/\(tabIndex)")
                tabsBar(sheet)
            }
            .animation(.smooth(duration: 0.2), value: updatedBy)
        } else if let error {
            FilesFailed(message: error) { await load() }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: loading and polling

    private func load(first: Bool = false) async {
        do {
            let loaded = try await session.api.getSheet(sheetId)
            sheet = loaded
            error = nil
            if first, let tab, let i = loaded.tabs.firstIndex(where: { $0.name == tab }) { tabIndex = i }
            if tabIndex >= loaded.tabs.count { tabIndex = max(0, loaded.tabs.count - 1) }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Has anyone changed it since it loaded? Then load it again, and say who.
    private func check() async {
        guard let sheet, !checking, inFlight == 0 else { return }
        checking = true
        defer { checking = false }
        guard let v = try? await session.api.sheetVersion(sheet.id) else { return } // the next check tries again
        guard inFlight == 0, v.version > (self.sheet?.version ?? 0) else { return }
        await load()
        updatedBy = v.updatedBy.isEmpty ? "someone" : v.updatedBy
        noticeID += 1
        let mine = noticeID
        Task {
            try? await Task.sleep(for: .seconds(4))
            if noticeID == mine { updatedBy = nil }
        }
    }

    /// Sends edits, one batch after another, and shows what comes back. `shown` is what
    /// the grid shows meanwhile.
    @discardableResult
    private func apply(_ ops: [JSON], shown: [String: String]? = nil) -> Task<Void, Never> {
        let tabName = current?.name ?? ""
        if let shown {
            typed[tabName, default: [:]].merge(shown) { $1 }
            typedRevision += 1
        }
        inFlight += 1
        let previous = queue
        let next = Task {
            await previous?.value
            do {
                let updated = try await session.api.editSheet(sheetId, ops: ops)
                sheet = updated
                if tabIndex >= updated.tabs.count { tabIndex = max(0, updated.tabs.count - 1) }
            } catch {
                session.say(error.localizedDescription)
            }
            inFlight -= 1
            if let shown, var mine = typed[tabName] {
                for (k, v) in shown where mine[k] == v { mine.removeValue(forKey: k) }
                typed[tabName] = mine
                typedRevision += 1
            }
        }
        queue = next
        return next
    }

    private func op(_ name: String, _ more: Json = [:]) -> JSON {
        var o: Json = ["op": .string(name), "tab": JSON(current?.name)]
        o.merge(more) { $1 }
        return .object(o)
    }

    // MARK: cells

    /// What a cell holds, as it would be typed.
    private func rawOf(_ row: Int, _ col: Int) -> String {
        guard let tab = current else { return "" }
        let ref = sheetCellRef(row, col)
        if let t = typed[tab.name]?[ref] { return t }
        guard let cell = tab.cells[ref] else { return "" }
        let kind = tab.formats[ref]?.numFormat ?? ""
        if cell.raw == nil && cell.isNumber && ["date", "datetime", "time"].contains(kind) { return cell.text }
        return cell.input
    }

    private func select(_ r: Int, _ c: Int) {
        if editing { commit() }
        row = min(max(r, 0), sheetMaxRows - 1)
        col = min(max(c, 0), sheetMaxCols - 1)
    }

    private func tapCell(_ r: Int, _ c: Int) {
        if r == row && c == col && !editing {
            startEdit()
        } else {
            bump += 1
            select(r, c)
        }
    }

    private func startEdit() {
        Haptic.tap()
        input = rawOf(row, col)
        editing = true
        focused = true
    }

    /// Writes what was typed, if it changed. With `next`, typing goes on in the cell below.
    private func commit(next: Bool = false) {
        guard editing else { return }
        let text = input
        let ref = ref
        if text != rawOf(row, col) {
            apply([op("set", ["cells": [ref: .string(text)]])], shown: [ref: text])
        }
        if next && row < sheetMaxRows - 1 {
            row += 1
            input = rawOf(row, col)
            focused = true
        } else {
            editing = false
            focused = false
        }
    }

    private func cancelEdit() {
        editing = false
        focused = false
    }

    private func cellAction(_ action: SheetCellAction, _ row: Int, _ col: Int) {
        guard let tab = current else { return }
        let ref = sheetCellRef(row, col)
        let format = tab.formats[ref]
        let letter = sheetColumnLetter(col)
        func fmt(_ f: Json) { apply([op("format", ["range": .string(ref), "format": .object(f)])]) }
        switch action {
        case .edit:
            self.row = row; self.col = col
            startEdit()
        case .clear: apply([op("clear", ["range": .string(ref)])], shown: [ref: ""])
        case .bold: fmt(["b": .bool(format?.bold != true)])
        case .italic: fmt(["i": .bool(format?.italic != true)])
        case .underline: fmt(["u": .bool(format?.underline != true)])
        case .align(let a): fmt(["align": JSON(a)])
        case .color(let c): fmt(["color": JSON(c)])
        case .fill(let c): fmt(["fill": JSON(c)])
        case .number(let kind):
            var f: Json = ["num": .string(kind)]
            if kind == "number" { f["dp"] = 2 }
            fmt(f)
        case .sortAscending, .sortDescending:
            let first = tab.freezeRows + 1
            if tab.rows < first || tab.cols == 0 { return session.say("Nothing to sort.") }
            let range = "A\(first):\(sheetColumnLetter(max(tab.cols, col + 1) - 1))\(tab.rows)"
            if case .sortDescending = action {
                apply([op("sort", ["range": .string(range), "by": .string(letter), "desc": true])])
            } else {
                apply([op("sort", ["range": .string(range), "by": .string(letter), "desc": false])])
            }
        case .rowAbove: apply([op("insert_rows", ["at": JSON(row + 1), "count": 1])])
        case .rowBelow: apply([op("insert_rows", ["at": JSON(row + 2), "count": 1])])
        case .rowDelete: apply([op("delete_rows", ["at": JSON(row + 1), "count": 1])])
        case .columnLeft: apply([op("insert_cols", ["at": .string(letter), "count": 1])])
        case .columnRight: apply([op("insert_cols", ["at": .string(sheetColumnLetter(col + 1)), "count": 1])])
        case .columnDelete: apply([op("delete_cols", ["at": .string(letter), "count": 1])])
        case .wider, .narrower:
            let width = tab.widths[letter] ?? sheetDefaultColumnWidth
            let factor: Double = if case .wider = action { 1.3 } else { 0.77 }
            let px = min(max(Int((width * factor).rounded()), 30), 600)
            apply([op("width", ["col": .string(letter), "px": JSON(px)])])
        case .defaultWidth: apply([op("width", ["col": .string(letter), "px": 0])])
        case .freeze: apply([op("freeze", ["rows": JSON(row), "cols": JSON(col)])])
        case .unfreeze: apply([op("freeze", ["rows": 0, "cols": 0])])
        }
    }

    // MARK: tabs

    private func switchTab(_ i: Int) {
        if editing { commit() }
        Haptic.tap()
        tabIndex = i
        row = 0
        col = 0
    }

    private func addTab() {
        guard let sheet else { return }
        var n = sheet.tabs.count + 1
        while sheet.tabs.contains(where: { $0.name == "Sheet\(n)" }) { n += 1 }
        name = "Sheet\(n)"
        naming = .newTab
    }

    private func deleteTab(_ i: Int) {
        guard let sheet, sheet.tabs.indices.contains(i) else { return }
        let tab = sheet.tabs[i]
        if i <= tabIndex && tabIndex > 0 { tabIndex -= 1 }
        apply([["op": "delete_tab", "tab": .string(tab.name)]])
    }

    private func exportTab(_ tab: SheetTab) async {
        guard let sheet else { return }
        export = await sheetExport(session, id: sheet.id, name: "\(sheet.name) - \(tab.name)", format: "csv", tab: tab.name)
    }

    // MARK: the sheet

    private func submitName() {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = naming
        naming = nil
        guard !typed.isEmpty, let prompt, let sheet else { return }
        switch prompt {
        case .renameSheet:
            guard typed != sheet.name else { return }
            Task {
                do {
                    _ = try await session.api.renameSheet(sheet.id, name: typed)
                    await load()
                } catch {
                    session.say(error.localizedDescription)
                }
            }
        case .newTab:
            let done = apply([["op": "add_tab", "name": .string(typed)]])
            Task {
                await done.value
                if let i = self.sheet?.tabs.firstIndex(where: { $0.name == typed }) { switchTab(i) }
            }
        case .renameTab(let old):
            guard typed != old else { return }
            apply([["op": "rename_tab", "tab": .string(old), "name": .string(typed)]])
        }
    }

    private func replace(from url: URL) async {
        guard let sheet else { return }
        do {
            let file = try await sheetReadPicked(url)
            self.sheet = try await session.api.importSheet(fileName: file.name, data: file.data, sheetId: sheet.id)
        } catch {
            session.say(error.localizedDescription)
        }
    }

    private func deleteSheet() async {
        guard let sheet else { return }
        do {
            try await session.api.deleteSheet(sheet.id)
            dismiss()
        } catch {
            session.say(error.localizedDescription)
        }
    }

    private var moreMenu: some View {
        Menu {
            if let sheet, let tab = current {
                Button {
                    name = sheet.name
                    naming = .renameSheet
                } label: { Label { Text("Rename sheet") } icon: { Icon(.editOutlined) } }
                Button {
                    apply([op("freeze", ["rows": JSON(row), "cols": JSON(col)])])
                } label: { Label { Text("Freeze rows above and columns left of \(ref)") } icon: { Icon(.freeze) } }
                if tab.freezeRows > 0 || tab.freezeCols > 0 {
                    Button { apply([op("freeze", ["rows": 0, "cols": 0])]) } label: {
                        Label { Text("Unfreeze") } icon: { Icon(.freeze) }
                    }
                }
                Button {
                    Task { export = await sheetExport(session, id: sheet.id, name: sheet.name) }
                } label: { Label { Text("Export as Excel (.xlsx)") } icon: { Icon(.downloadOutlined) } }
                Button { confirming = .replace(sheet.name) } label: {
                    Label { Text("Replace from a file…") } icon: { Icon(.uploadOutlined) }
                }
                Divider()
                Button(role: .destructive) { confirming = .deleteSheet(sheet.name) } label: {
                    Label { Text("Delete sheet") } icon: { Icon(.deleteOutline) }
                }
            }
        } label: {
            Icon(.more)
        }
        .accessibilityLabel("More")
    }

    // MARK: layout

    private var formulaBar: some View {
        let raw = rawOf(row, col)
        return HStack(spacing: 0) {
            Text(ref)
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Palette.textDim)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(minWidth: 52)
                .background(Palette.raised, in: .rect(cornerRadius: Radii.sm))
            Text("fx").font(.system(size: 13).italic()).foregroundStyle(Palette.textFaint)
                .padding(.horizontal, 8)
            if editing {
                TextField("", text: $input)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.next)
                    // Return writes the cell and goes on to the one below, keyboard up.
                    .onSubmit { commit(next: true) }
                    .padding(.vertical, 10)
                Button { cancelEdit() } label: {
                    Icon(.close, size: 20).foregroundStyle(Palette.textDim).frame(width: 48, height: 48).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel")
                Button { commit() } label: {
                    Icon(.check, size: 20).foregroundStyle(Palette.text).frame(width: 48, height: 48).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
            } else {
                Button { startEdit() } label: {
                    Text(raw.isEmpty ? "Tap to type" : raw)
                        .font(.system(size: 15))
                        .foregroundStyle(raw.isEmpty ? Palette.textFaint : Palette.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit \(ref)")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
        .frame(minHeight: 48)
        .background(Palette.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    private func tabsBar(_ sheet: SheetFull) -> some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(sheet.tabs.enumerated()), id: \.offset) { i, t in
                            tabButton(sheet, i, t).id(i)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .onChange(of: tabIndex) { _, i in withAnimation { proxy.scrollTo(i) } }
            }
            Button { addTab() } label: {
                Icon(.add, size: 24).foregroundStyle(Palette.textDim).frame(width: 48, height: 46).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add tab")
        }
        .frame(height: 46)
        .background(Palette.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    @ViewBuilder private func tabButton(_ sheet: SheetFull, _ i: Int, _ t: SheetTab) -> some View {
        let on = i == tabIndex
        let label = Text(t.name)
            .font(.system(size: 14, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Palette.text : Palette.textDim)
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .background(on ? Palette.raised : .clear, in: .rect(cornerRadius: Radii.sm))
            .contentShape(.rect)
        if on {
            // The open tab's own menu: a tap on it, as a long press on any.
            Menu { tabMenu(sheet, i, t) } label: { label }
                .buttonStyle(.plain)
        } else {
            Button { switchTab(i) } label: { label }
                .buttonStyle(.plain)
                .contextMenu { tabMenu(sheet, i, t) }
        }
    }

    @ViewBuilder private func tabMenu(_ sheet: SheetFull, _ i: Int, _ t: SheetTab) -> some View {
        Button {
            name = t.name
            naming = .renameTab(t.name)
        } label: { Label { Text("Rename tab") } icon: { Icon(.editOutlined) } }
        Button { Task { await exportTab(t) } } label: { Label { Text("Export tab as .csv") } icon: { Icon(.downloadOutlined) } }
        if sheet.tabs.count > 1 {
            Divider()
            Button(role: .destructive) { confirming = .deleteTab(i, t.name) } label: {
                Label { Text("Delete tab") } icon: { Icon(.deleteOutline) }
            }
        }
    }
}

private enum SheetNamePrompt {
    case renameSheet, newTab, renameTab(String)
    var title: String {
        switch self {
        case .renameSheet: "Rename sheet"
        case .newTab: "New tab"
        case .renameTab: "Rename tab"
        }
    }
    var action: String {
        switch self {
        case .newTab: "Add"
        default: "Rename"
        }
    }
    var placeholder: String { if case .renameSheet = self { "Budget" } else { "Sheet1" } }
}

private enum SheetConfirm {
    case replace(String), deleteSheet(String), deleteTab(Int, String)
    var title: String {
        switch self {
        case .replace(let n): "Replace \(n)?"
        case .deleteSheet(let n): "Delete \(n)?"
        case .deleteTab(_, let n): "Delete \(n)?"
        }
    }
    var message: String {
        switch self {
        case .replace: "Its tabs are replaced by the file’s, for everyone."
        case .deleteSheet: "Every tab goes with it, for everyone. This can’t be undone."
        case .deleteTab: "Its cells go with it, for everyone. Formulas that point at it show #REF!."
        }
    }
}
