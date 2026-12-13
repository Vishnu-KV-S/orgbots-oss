import SwiftUI

/// Saved logins, as far as anyone can see them: sites and hints, never a value. Every
/// bot shares the vault, the way they share the browser's cookies; a login is changed by
/// entering it again on a sign-in card.
struct VaultView: View {
    @Environment(Session.self) private var session
    @State private var entries: [VaultEntry]?
    @State private var error: String?
    @State private var query = ""
    @State private var forgetting: VaultEntry?

    private var shown: [VaultEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return entries ?? [] }
        return (entries ?? []).filter { $0.host.lowercased().contains(q) || $0.label.lowercased().contains(q) }
    }

    var body: some View {
        content
            .settingsGroupedPage("Saved logins")
            .task { await load() }
            .confirmationDialog("Forget the login for \(forgetting?.host ?? "")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
                Button("Forget", role: .destructive) { if let e = forgetting { forget(e) } }
            } message: {
                Text("Your agents will ask you for it again next time.")
            }
    }

    @ViewBuilder private var content: some View {
        if let entries {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("When an agent reaches a sign-in page, it asks you in the chat. What you enter is encrypted and typed straight into the browser; no agent ever sees it. Saved logins are shared by all your agents and filled in automatically unless you switch that off. Codes are never saved.")
                        .font(.system(size: 14)).lineSpacing(5)
                        .foregroundStyle(Palette.textDim)
                    if let error { SettingsNotice(error).padding(.top, 12) }
                    SettingsSectionLabel("Logins")
                    if entries.isEmpty {
                        Text("No saved logins yet.")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.textFaint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else if shown.isEmpty {
                        Text("Nothing matches “\(query)”.")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.textFaint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, e in
                        VaultRow(entry: e, onAutoUse: { on in autoUse(e, on) }, onDelete: { forgetting = e })
                            .padding(.bottom, 10)
                            .riseIn(i)
                            .contextMenu {
                                Button { autoUse(e, !e.autoUse) } label: {
                                    Label { Text(e.autoUse ? "Ask before filling in" : "Fill in without asking") } icon: { Icon(e.autoUse ? .backHandOutlined : .check) }
                                }
                                Button(role: .destructive) { forgetting = e } label: {
                                    Label { Text("Forget") } icon: { Icon(.deleteOutline) }
                                }
                            }
                    }
                }
                .padding(20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await load() }
            .searchable(text: $query, prompt: "Search logins")
            .animation(.smooth, value: shown.map(\.id))
        } else if let error {
            SettingsNotice(error).padding(20).frame(maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        do {
            entries = try await session.api.listVault()
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func autoUse(_ e: VaultEntry, _ on: Bool) {
        Haptic.tap()
        if let i = entries?.firstIndex(where: { $0.id == e.id }) { entries?[i].autoUse = on }
        Task {
            do { try await session.api.setVaultAutoUse(e.id, on) } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func forget(_ e: VaultEntry) {
        Task {
            do { try await session.api.deleteVaultEntry(e.id) } catch { self.error = error.localizedDescription }
            await load()
        }
    }
}

/// One login: the site, what it holds, how often it's used, and whether it fills itself in.
private struct VaultRow: View {
    let entry: VaultEntry
    var onAutoUse: (Bool) -> Void
    var onDelete: () -> Void

    var body: some View {
        let e = entry
        let used = e.useCount > 0 ? "used \(e.useCount)×\(e.lastUsedAt.map { " · \(timeAgo($0))" } ?? "")" : "not used yet"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Icon(.keyOutlined, size: 20).foregroundStyle(Palette.textDim)
                Text(e.host).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onDelete) {
                    Icon(.deleteOutline, size: 22).foregroundStyle(Palette.danger).frame(width: 48, height: 48).contentShape(.rect)
                }
                .buttonStyle(PressScale(scale: 0.88))
                .accessibilityLabel("Forget the login for \(e.host)")
            }
            Text(([e.label] + (e.kinds.isEmpty ? [] : [e.kinds.joined(separator: ", ")]) + [used]).filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 13.5))
                .foregroundStyle(Palette.textDim)
                .lineLimit(2)
                .padding(.leading, 30).padding(.trailing, 12)
            Toggle(isOn: Binding(get: { e.autoUse }, set: onAutoUse)) {
                Text("Fill in without asking").font(.system(size: 14.5)).foregroundStyle(Palette.text)
            }
            .padding(.leading, 30).padding(.trailing, 8).padding(.top, 6)
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 12)
        .settingsCard()
    }
}
