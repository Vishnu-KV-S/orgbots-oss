import SwiftUI

/// Apps (connectors) the organization connected, and the marketplace.
///
/// Apps are what agents call directly instead of using a website: mail, calendars,
/// files, chat, trackers. The organization's, shared by every agent. Connected ones
/// first, with what each can do; then the marketplace, where an app is connected by
/// signing in to it, by a short form (a mailbox's address and app password), or with a
/// token.
///
/// Signing in happens in the system's sign-in browser (Google refuses web views). The
/// app says it started the sign-in, so the server sends the browser back to
/// `orgbots://connected` with the provider's answer, and the app finishes it under its
/// own session: the server connects the app only for the member who started it.
struct AppsView: View {
    @Environment(Session.self) private var session
    @State private var connected: [Connector]?
    @State private var market: [MarketConnector] = []
    @State private var error: String?
    @State private var note: String?
    @State private var query = ""

    @State private var detail: Connector?
    /// What the detail sheet asked for, done once it has closed.
    @State private var chosen: AppsAction?
    @State private var login: AppsLoginRequest?
    @State private var token: AppsTokenRequest?
    @State private var addingByAddress = false
    @State private var explaining: MarketConnector?
    @State private var removing: Connector?

    private var api: API { session.api }

    var body: some View {
        SwiftUI.Group {
            if let connected {
                list(connected)
            } else if let error {
                SettingsNotice(error).padding(20).frame(maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .settingsGroupedPage("Apps")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptic.tap()
                    addingByAddress = true
                } label: { Icon(.add) }
                .accessibilityLabel("Add an app by its address")
            }
        }
        .task { await load() }
        .solidSheet(item: $detail, onDismiss: performChosen) { app in
            AppsDetailSheet(app: app) { action in
                chosen = action
                detail = nil
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .solidSheet(item: $login) { request in
            AppsLoginForm(request: request)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .solidSheet(item: $token) { request in
            AppsTokenForm(request: request)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .solidSheet(isPresented: $addingByAddress) {
            AppsAddressForm { added in Task { await addByAddress(added) } }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert(explaining.map { "\($0.title) isn’t available yet" } ?? "", isPresented: Binding(get: { explaining != nil }, set: { if !$0 { explaining = nil } }),
               presenting: explaining)
        { _ in
            Button("OK", role: .cancel) {}
        } message: { app in
            Text(app.setup)
        }
        .confirmationDialog(removing.map { "Remove \($0.title)?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing)
        { app in
            Button("Remove", role: .destructive) { Task { await run { try await api.deleteConnector(app.id) } } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Your agents won’t be able to use it until it’s connected again.")
        }
    }

    private func list(_ connected: [Connector]) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = market.filter { q.isEmpty || "\($0.title) \($0.category) \($0.blurb)".lowercased().contains(q) }
        var order: [String] = []
        var categories: [String: [MarketConnector]] = [:]
        for m in shown {
            if categories[m.category] == nil { order.append(m.category) }
            categories[m.category, default: []].append(m)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Apps your agents use directly — your mail, calendar, files and chat — instead of their websites. They can read without asking; sending, posting or changing anything asks you first. Passwords and tokens stay encrypted on the server; no agent ever sees them.")
                    .font(.system(size: 14)).lineSpacing(5)
                    .foregroundStyle(Palette.textDim)
                if let error { SettingsNotice(error).padding(.top, 12) }
                if let note { SettingsNotice(note, error: false).padding(.top, 12) }

                SettingsSectionLabel("Connected")
                if connected.isEmpty {
                    Text("No apps yet. Connect one below.")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                ForEach(Array(connected.enumerated()), id: \.element.id) { i, app in
                    Button {
                        Haptic.tap()
                        detail = app
                    } label: { AppsConnectedRow(app: app) }
                        .buttonStyle(SettingsRowPress())
                        .settingsCard()
                        .padding(.bottom, 10)
                        .riseIn(i)
                        .contextMenu {
                            Button { Task { await toggle(app) } } label: {
                                Label { Text(app.enabled ? "Turn off" : "Turn on") } icon: { Icon(app.enabled ? .pauseCircleOutline : .playCircleOutline) }
                            }
                            Button { Task { await perform(.refresh, on: app) } } label: {
                                Label { Text("Check the connection") } icon: { Icon(.update) }
                            }
                            Button(role: .destructive) { removing = app } label: {
                                Label { Text("Remove") } icon: { Icon(.deleteOutline) }
                            }
                        }
                }

                SettingsSectionLabel("Add apps")
                GlassSearchField(prompt: "Search apps", text: $query)
                if order.isEmpty && !q.isEmpty {
                    Text("Nothing matches “\(query)”.")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.textFaint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
                ForEach(order, id: \.self) { category in
                    Text(category)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textFaint)
                        .padding(.top, 18).padding(.bottom, 8).padding(.leading, 6)
                    ForEach(categories[category] ?? []) { app in
                        AppsMarketRow(app: app) { await add(app) }
                            .padding(.bottom, 10)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .animation(.smooth, value: connected)
    }

    // MARK: actions

    private func load() async {
        do {
            async let c = api.listConnectors()
            async let m = api.listMarketConnectors()
            let (cs, ms) = try await (c, m)
            withAnimation(.smooth) {
                connected = cs
                market = ms
            }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func run(done: String? = nil, _ action: () async throws -> Void) async {
        error = nil
        note = nil
        do {
            try await action()
            if let done {
                note = done
                Haptic.success()
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        await load()
    }

    private func toggle(_ app: Connector) async {
        await run { _ = try await api.updateConnector(app.id, ["enabled": .bool(!app.enabled)]) }
    }

    /// "Connect with …" in the system's sign-in browser, ephemeral: the browser's own
    /// session for our site (someone signed in to the web app there) must not finish the
    /// sign-in in the browser instead.
    private func openSignIn(_ title: String, _ link: () async throws -> String) async {
        error = nil
        note = nil
        do {
            let address = try await link()
            guard let url = URL(string: address) else { throw APIError(message: "The sign-in link isn’t one the phone can open", status: 0) }
            let back: URL
            do {
                back = try await WebAuth.run(url, scheme: "orgbots", ephemeral: true)
            } catch {
                // Closed before the app was called back: show what is connected.
                await load()
                return
            }
            let answer = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String { answer.first { $0.name == name }?.value ?? "" }
            guard !value("state").isEmpty else { return }
            let name = try await api.finishConnector(state: value("state"), code: value("code"), error: value("error"))
            await load()
            note = "Connected \(name.isEmpty ? title : name). Your agents can use it now."
            Haptic.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func add(_ app: MarketConnector) async {
        switch app.connect {
        case "oauth":
            if !app.ready {
                explaining = app
                return
            }
            await openSignIn(app.title) { try await api.authorizeConnector(app.key) }
        case "login":
            login = AppsLoginRequest(title: app.title, fields: app.fields, changing: false) { fields in
                Task { await run(done: "Connected \(app.title).") { _ = try await api.installConnector(app.key, fields: fields) } }
            }
        case "token":
            token = AppsTokenRequest(title: app.title, help: app.keyHelp, optional: !app.needsToken) { value in
                Task { await run(done: "Connected \(app.title).") { _ = try await api.installConnector(app.key, token: value) } }
            }
        default:
            await run(done: "Connected \(app.title).") { _ = try await api.installConnector(app.key) }
        }
    }

    private func addByAddress(_ added: AppsByAddress) async {
        if added.signIn {
            await openSignIn(added.title) { try await api.authorizeConnectorURL(title: added.title, url: added.url) }
        } else {
            await run(done: "Connected \(added.title).") {
                _ = try await api.addConnector(title: added.title, url: added.url, authKind: added.header.isEmpty ? "bearer" : "header",
                                               headerName: added.header, token: added.token)
            }
        }
    }

    private func performChosen() {
        guard let chosen else { return }
        self.chosen = nil
        Task { await perform(chosen.kind, on: chosen.app) }
    }

    private func perform(_ kind: AppsAction.Kind, on app: Connector) async {
        switch kind {
        case .toggle:
            await toggle(app)
        case .refresh:
            await run(done: "\(app.title) is up to date.") { _ = try await api.refreshConnector(app.id) }
        case .reconnect:
            await openSignIn(app.title) { try await api.reconnectConnector(app.id) }
        case .change:
            if app.connect == "login" {
                let listed = market.first { $0.key == app.catalogKey }
                login = AppsLoginRequest(title: app.title, fields: listed?.fields ?? [], changing: true) { fields in
                    Task { await run(done: "Saved.") { _ = try await api.updateConnector(app.id, ["fields": .object(fields.mapValues { .string($0) })]) } }
                }
            } else {
                token = AppsTokenRequest(title: app.title, help: "", optional: true) { value in
                    Task { await run(done: "Saved.") { _ = try await api.updateConnector(app.id, ["token": .string(value)]) } }
                }
            }
        case .remove:
            removing = app
        }
    }
}

/// What a connected app's sheet asked for.
struct AppsAction {
    enum Kind { case toggle, refresh, reconnect, change, remove }
    var kind: Kind
    var app: Connector
}

// MARK: rows

private struct AppsConnectedRow: View {
    var app: Connector
    @Environment(\.settingsGrouped) private var grouped

    var body: some View {
        let detail = !app.ok
            ? (app.lastError.isEmpty ? "Not working" : app.lastError)
            : [app.enabled ? nil : "Off", app.builtIn ? "Built in" : "Hosted", "\(app.tools.count) tool\(app.tools.count == 1 ? "" : "s")"]
            .compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 12) {
            AppTile(icon: app.icon, faded: !app.enabled)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(!app.ok ? Palette.danger : (app.enabled ? Palette.signal : Palette.textFaint))
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(grouped ? SettingsTone.card : Palette.surface, lineWidth: 2))
                        .offset(x: 2, y: 2)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Text(detail)
                    .font(.system(size: 13.5))
                    .foregroundStyle(app.ok ? Palette.textDim : Palette.danger)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Icon(.chevronRight, size: 20).foregroundStyle(Palette.textFaint)
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct AppsMarketRow: View {
    var app: MarketConnector
    var onAdd: () async -> Void
    @State private var running = false

    var body: some View {
        let label: String = if app.installed { "Connected" } else {
            switch app.connect {
            case "oauth": app.ready ? "Sign in" : "Set up"
            case "login": "Set up"
            default: "Connect"
            }
        }
        HStack(spacing: 12) {
            AppTile(icon: app.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.text)
                Text(app.blurb).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Palette.textDim).lineLimit(3)
            }
            Spacer(minLength: 10)
            Button {
                guard !running else { return }
                Haptic.tap()
                running = true
                Task {
                    await onAdd()
                    running = false
                }
            } label: {
                ZStack {
                    Text(label).font(.system(size: 14.5, weight: .medium)).opacity(running ? 0 : 1)
                    if running { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(app.installed ? Palette.textFaint : Palette.text)
                .padding(.horizontal, 12).frame(minHeight: 40)
                .contentShape(.rect)
            }
            .buttonStyle(PressScale())
            .disabled(app.installed || running)
            .accessibilityLabel("\(label) \(app.title)")
        }
        .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 12)
        .settingsCard()
    }
}

// MARK: a connected app

/// A connected app: what it lets agents do, and what can be done to it.
private struct AppsDetailSheet: View {
    var app: Connector
    var choose: (AppsAction) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    AppTile(icon: app.icon, size: 44)
                    Text(app.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                }
                .padding(.horizontal, 16)
                if !app.ok && !app.lastError.isEmpty {
                    SettingsNotice(app.lastError).padding(.horizontal, 16).padding(.top, 10)
                }
                VStack(spacing: 0) {
                    HStack {
                        Text("Agents can use it").font(.system(size: 16)).foregroundStyle(Palette.text)
                        Spacer()
                        Toggle("Agents can use it", isOn: Binding(get: { app.enabled }, set: { _ in pick(.toggle) })).labelsHidden()
                    }
                    .padding(.horizontal, 16).frame(minHeight: 56)
                    if app.connect == "oauth" { row(.reconnect, .refresh, "Sign in again") }
                    if app.connect == "login" { row(.change, .keyOutlined, "Change login") }
                    if app.connect == "token" && (!app.builtIn || app.hasToken) { row(.change, .keyOutlined, "Change token") }
                    row(.refresh, .update, "Check the connection")
                    row(.remove, .deleteOutline, "Remove", danger: true)
                }
                .padding(.top, 8)
                if !app.tools.isEmpty {
                    Text("What agents can do").font(.system(size: 14)).foregroundStyle(Palette.textDim)
                        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
                    ForEach(app.tools, id: \.name) { t in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.system(size: 14.5)).foregroundStyle(Palette.text)
                                if !t.description.isEmpty {
                                    Text(t.description).font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(2)
                                }
                            }
                            Spacer()
                            Text(t.readOnly ? "reads" : "asks first")
                                .font(.system(size: 12.5))
                                .foregroundStyle(t.readOnly ? Palette.textFaint : Palette.text)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.top, 24).padding(.bottom, 8)
        }
    }

    private func row(_ kind: AppsAction.Kind, _ icon: Ic, _ label: String, danger: Bool = false) -> some View {
        Button { pick(kind) } label: {
            HStack(spacing: 16) {
                Icon(icon, size: 22)
                Text(label).font(.system(size: 16))
                Spacer()
            }
            .foregroundStyle(danger ? Palette.danger : Palette.text)
            .padding(.horizontal, 16).frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(SettingsRowPress())
    }

    private func pick(_ kind: AppsAction.Kind) {
        Haptic.tap()
        choose(AppsAction(kind: kind, app: app))
    }
}

// MARK: forms

struct AppsLoginRequest: Identifiable {
    let id = UUID()
    var title: String
    var fields: [ConnectorField]
    /// Blank fields stay as they were.
    var changing: Bool
    var done: ([String: String]) -> Void
}

/// A login app's form: its required fields, and the rest under More settings.
private struct AppsLoginForm: View {
    @Environment(\.dismiss) private var dismiss
    var request: AppsLoginRequest
    @State private var values: [String: String] = [:]
    @State private var missing: String?
    @State private var more = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(request.changing ? "Change \(request.title)" : "Connect \(request.title)")
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                    .padding(.bottom, 14)
                ForEach(request.fields.filter { !$0.optional }, id: \.key) { field($0) }
                let optional = request.fields.filter(\.optional)
                if !optional.isEmpty {
                    Button {
                        Haptic.tap()
                        withAnimation(.smooth) { more.toggle() }
                    } label: {
                        HStack {
                            Text("More settings").font(.system(size: 14)).foregroundStyle(Palette.textDim)
                            Spacer()
                            Icon(more ? .expandLess : .expandMore, size: 20).foregroundStyle(Palette.textDim)
                        }
                        .frame(minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if more {
                        ForEach(optional, id: \.key) { field($0) }
                    }
                }
                if let missing { SettingsNotice(missing).padding(.bottom, 10) }
                SettingsWidePill(label: request.changing ? "Save" : "Connect", action: save)
            }
            .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func field(_ f: ConnectorField) -> some View {
        let binding = Binding(get: { values[f.key] ?? "" }, set: { values[f.key] = $0 })
        let hint = request.changing ? "Unchanged" : f.placeholder
        return VStack(alignment: .leading, spacing: 6) {
            Text(f.label).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
            AppsField(prompt: hint, text: binding, secure: f.secret, email: f.key == "email")
            if !f.help.isEmpty {
                Text(f.help).font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Palette.textFaint)
            }
        }
        .padding(.bottom, 12)
    }

    private func save() {
        var out: [String: String] = [:]
        for f in request.fields {
            let v = (values[f.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { out[f.key] = v }
        }
        let gaps = request.changing ? [] : request.fields.filter { !$0.optional && out[$0.key] == nil }.map(\.label)
        if !gaps.isEmpty {
            withAnimation(.smooth) { missing = "Fill in: \(gaps.joined(separator: ", "))" }
            return
        }
        dismiss()
        request.done(out)
    }
}

struct AppsTokenRequest: Identifiable {
    let id = UUID()
    var title: String
    var help: String
    var optional: Bool
    var done: (String) -> Void
}

/// A token for an app that takes one.
private struct AppsTokenForm: View {
    @Environment(\.dismiss) private var dismiss
    var request: AppsTokenRequest
    @State private var value = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Connect \(request.title)").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                if !request.help.isEmpty {
                    Text(request.help).font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(Palette.textDim).padding(.top, 8)
                }
                AppsField(prompt: request.optional ? "Token (optional)" : "Token", text: $value, secure: true)
                    .onSubmit(connect)
                    .padding(.top, 14)
                SettingsWidePill(label: "Connect", action: connect).padding(.top, 14)
            }
            .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func connect() {
        dismiss()
        request.done(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

struct AppsByAddress {
    var title, url, token, header: String
    var signIn: Bool
}

/// An MCP server by its address: with a token, or by signing in to it.
private struct AppsAddressForm: View {
    @Environment(\.dismiss) private var dismiss
    var done: (AppsByAddress) -> Void
    @State private var title = ""
    @State private var url = "https://"
    @State private var token = ""
    @State private var header = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add an app by address").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                Text("Any app with an MCP server. If it signs you in, use Sign in; if it gave you a token, paste it.")
                    .font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(Palette.textDim)
                AppsField(prompt: "Name, like Linear", text: $title, plain: false)
                AppsField(prompt: "https://mcp.example.com/mcp", text: $url, url: true)
                AppsField(prompt: "Token (if it uses one)", text: $token, secure: true)
                AppsField(prompt: "Header name (blank for a bearer token)", text: $header)
                HStack(spacing: 10) {
                    SettingsWidePill(label: "Sign in", kind: .ghost) { finish(signIn: true) }
                    SettingsWidePill(label: "Connect") { finish(signIn: false) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func finish(signIn: Bool) {
        dismiss()
        let t = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        done(AppsByAddress(title: t(title), url: t(url), token: t(token), header: t(header), signIn: signIn))
    }
}

/// A filled field in an Apps form (Flutter's `fieldDecoration`), with its ring while typing.
private struct AppsField: View {
    var prompt: String
    @Binding var text: String
    var secure = false
    var email = false
    var url = false
    /// Plain text with no capitals or corrections (an address, a header, a token).
    var plain = true
    @FocusState private var focused: Bool

    var body: some View {
        SwiftUI.Group {
            if secure {
                SecureField(prompt, text: $text).textContentType(.password)
            } else {
                TextField(prompt, text: $text)
                    .keyboardType(email ? .emailAddress : url ? .URL : .default)
                    .textContentType(email ? .emailAddress : nil)
            }
        }
        .textInputAutocapitalization(plain ? .never : .words)
        .autocorrectionDisabled(plain)
        .focused($focused)
        .settingsField(focused: focused)
    }
}
