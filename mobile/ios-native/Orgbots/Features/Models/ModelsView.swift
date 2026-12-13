import SwiftUI

/// The providers the server can call; a model names one of them.
enum ModelsCatalogOptions {
    static let providers = ["deepseek"]
    static let efforts = ["low", "medium", "high", "max"]
}

/// The organisation's AI models: what people may pick, and, for an admin, the catalog —
/// added, edited, turned off, made the default, or removed.
struct ModelsView: View {
    @Environment(Session.self) private var session
    /// What people can pick (everyone sees this).
    @State private var offered: [AiModel]?
    /// Every model, turned-off ones too: an admin's.
    @State private var managed: [AiModel]?
    @State private var canManage = false
    @State private var error: String?
    @State private var route: ModelsRoute?
    @State private var removing: AiModel?

    var body: some View {
        content
            .settingsGroupedPage("Models")
            .toolbar {
                if canManage {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptic.tap()
                            route = .new
                        } label: { Icon(.add) }
                        .accessibilityLabel("Add a model")
                    }
                }
            }
            .task { await load() }
            .navigationDestination(item: $route) { r in
                switch r {
                case .new: EditModelView(model: nil) { Task { await load() } }
                case .edit(let m): EditModelView(model: m) { Task { await load() } }
                }
            }
            .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    guard let m = removing else { return }
                    Task {
                        await attempt(session, "Couldn’t remove it") { try await session.api.deleteModel(m.id) }
                        await load()
                    }
                }
            } message: {
                Text("Chats on it go back to Auto.")
            }
    }

    @ViewBuilder private var content: some View {
        if canManage, let managed {
            page { adminList(managed) }
        } else if let offered {
            page { peopleList(offered) }
        } else if let error {
            SettingsNotice(error).padding(24).frame(maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func page<C: View>(@ViewBuilder _ list: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("People pick from these in a chat’s composer. Auto, which picks for each step, is always there too.")
                    .font(.system(size: 14)).lineSpacing(4)
                    .foregroundStyle(Palette.textDim)
                    .padding(.horizontal, 6).padding(.bottom, 14)
                if let error { SettingsNotice(error).padding(.bottom, 14) }
                list()
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await load() }
    }

    private var empty: some View {
        Text("No models yet.").font(.system(size: 16)).foregroundStyle(Palette.textFaint)
            .frame(maxWidth: .infinity).padding(24)
    }

    @ViewBuilder private func peopleList(_ models: [AiModel]) -> some View {
        if models.isEmpty {
            empty
        } else {
            SettingsGroup {
                ForEach(models) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.isDefault ? "\(m.name) · default" : m.name).font(.system(size: 16.5)).foregroundStyle(Palette.text)
                        if !m.description.isEmpty {
                            Text(m.description).font(.system(size: 14)).foregroundStyle(Palette.textDim)
                        }
                        Text(m.efforts.isEmpty ? m.model : "\(m.model) · \(m.efforts.map(ModelCatalog.effortLabel).joined(separator: ", "))")
                            .font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
        }
    }

    @ViewBuilder private func adminList(_ models: [AiModel]) -> some View {
        if models.isEmpty {
            empty
        } else {
            SettingsGroup {
                ForEach(models) { m in
                    HStack(spacing: 12) {
                        Button {
                            Haptic.tap()
                            route = .edit(m)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(m.isDefault ? "\(m.name) · default" : m.name)
                                    .font(.system(size: 16.5))
                                    .foregroundStyle(m.enabled ? Palette.text : Palette.textFaint)
                                Text("\(m.provider) · \(m.model)").font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                            }
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            .padding(.leading, 16)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Toggle("Offer \(m.name)", isOn: Binding(get: { m.enabled }, set: { update(m, ["enabled": .bool($0)]) }))
                            .labelsHidden()
                            .padding(.trailing, 16)
                    }
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button { route = .edit(m) } label: { Label { Text("Edit") } icon: { Icon(.editOutlined) } }
                        if !m.isDefault {
                            Button { update(m, ["is_default": true]) } label: { Label { Text("Make default") } icon: { Icon(.pushPin) } }
                        }
                        Button { update(m, ["enabled": .bool(!m.enabled)]) } label: {
                            Label { Text(m.enabled ? "Stop offering" : "Offer") } icon: { Icon(m.enabled ? SettingsIc.eyeOff : SettingsIc.eye) }
                        }
                        Button(role: .destructive) { removing = m } label: { Label { Text("Remove") } icon: { Icon(.deleteOutline) } }
                    }
                }
            }
            .animation(.smooth, value: models)
        }
    }

    private func load() async {
        do {
            let (models, manage) = try await session.api.listModels()
            offered = models
            canManage = manage
            if manage { managed = try await session.api.manageModels() }
            // Chats read the catalog once; tell them it changed.
            ModelCatalog.invalidate()
            error = nil
        } catch is CancellationError {} catch {
            self.error = error.localizedDescription
        }
    }

    private func update(_ m: AiModel, _ fields: JSON) {
        Haptic.tap()
        if case .object(let o) = fields, let on = o["enabled"]?.boolOrNil, let i = managed?.firstIndex(where: { $0.id == m.id }) {
            managed?[i].enabled = on
        }
        Task {
            await attempt(session, "Couldn’t change it") { _ = try await session.api.updateModel(m.id, fields) }
            await load()
        }
    }
}

enum ModelsRoute: Hashable {
    case new
    case edit(AiModel)
}

/// A model's details: what people see (name, what it's for) and what the server calls
/// (provider, the provider's model name, the efforts it takes).
struct EditModelView: View {
    let model: AiModel?
    var onSaved: () -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var providerModel: String
    @State private var provider: String
    @State private var efforts: Set<String>
    @State private var defaultEffort: String
    @State private var isDefault: Bool
    @State private var error: String?
    @State private var confirmingRemove = false
    @State private var saving = false

    init(model: AiModel?, onSaved: @escaping () -> Void) {
        self.model = model
        self.onSaved = onSaved
        _name = State(initialValue: model?.name ?? "")
        _description = State(initialValue: model?.description ?? "")
        _providerModel = State(initialValue: model?.model ?? "")
        _provider = State(initialValue: model?.provider ?? ModelsCatalogOptions.providers[0])
        let given = Set(model?.efforts ?? [])
        _efforts = State(initialValue: given.isEmpty ? ["low", "high", "max"] : given)
        _defaultEffort = State(initialValue: model?.defaultEffort ?? "high")
        _isDefault = State(initialValue: model?.isDefault ?? false)
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !providerModel.trimmingCharacters(in: .whitespaces).isEmpty && !efforts.isEmpty
    }

    /// The efforts in their order, as picked.
    private var ordered: [String] { ModelsCatalogOptions.efforts.filter(efforts.contains) }

    /// Providers to offer: the server's, and this model's own if it names another.
    private var providers: [String] {
        ModelsCatalogOptions.providers.contains(provider) ? ModelsCatalogOptions.providers : ModelsCatalogOptions.providers + [provider]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SettingsFieldLabel("Name")
                ModelsTextField(prompt: "Opus 5.5", text: $name).textInputAutocapitalization(.words)
                SettingsFieldLabel("What it’s for")
                ModelsTextField(prompt: "For complex work and everyday tasks", text: $description)
                SettingsFieldLabel("Provider")
                SettingsFlow {
                    ForEach(providers, id: \.self) { name in
                        SettingsPick(label: name, selected: provider == name) { provider = name }
                    }
                }
                SettingsFieldLabel("Model and version, as the provider names it")
                ModelsTextField(prompt: "deepseek-v4-pro", text: $providerModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SettingsFieldLabel("Efforts people can pick")
                SettingsFlow {
                    ForEach(ModelsCatalogOptions.efforts, id: \.self) { e in
                        SettingsPick(label: ModelCatalog.effortLabel(e), selected: efforts.contains(e)) {
                            if efforts.contains(e) { efforts.remove(e) } else { efforts.insert(e) }
                        }
                    }
                }
                SettingsFieldLabel("Effort unless someone picks one")
                SettingsFlow {
                    ForEach(ordered, id: \.self) { e in
                        SettingsPick(label: ModelCatalog.effortLabel(e), selected: defaultEffort == e) { defaultEffort = e }
                    }
                }
                SettingsGroup {
                    SettingsRowLabel(icon: nil, label: "Default", detail: "Listed first") {
                        Toggle("Default", isOn: $isDefault).labelsHidden()
                    }
                }
                .padding(.top, 18)
                if let error { SettingsNotice(error).padding(.top, 16) }
                SettingsWidePill(label: "Save", busy: saving) {
                    saving = true
                    Task {
                        await save()
                        saving = false
                    }
                }
                .padding(.top, 22)
                if model != nil {
                    SettingsWidePill(label: "Remove", kind: .danger) { confirmingRemove = true }
                        .padding(.top, 10)
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .settingsGroupedPage(model == nil ? "Add a model" : "Edit model")
        .confirmationDialog("Remove \(model?.name ?? "")?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await remove() } }
        } message: {
            Text("Chats on it go back to Auto.")
        }
    }

    private func save() async {
        guard valid else {
            error = "A model needs a name, the provider’s name for it and an effort."
            return
        }
        error = nil
        let fields: JSON = [
            "name": .string(name.trimmingCharacters(in: .whitespaces)),
            "description": .string(description.trimmingCharacters(in: .whitespacesAndNewlines)),
            "provider": .string(provider),
            "model": .string(providerModel.trimmingCharacters(in: .whitespaces)),
            "efforts": JSON(ordered),
            "default_effort": .string(efforts.contains(defaultEffort) ? defaultEffort : ordered[0]),
            "is_default": .bool(isDefault),
        ]
        do {
            if let model { _ = try await session.api.updateModel(model.id, fields) } else { _ = try await session.api.createModel(fields) }
            Haptic.success()
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove() async {
        guard let model else { return }
        do {
            try await session.api.deleteModel(model.id)
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A filled field on a grouped page, with its ring while typing.
private struct ModelsTextField: View {
    var prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool
    var body: some View {
        TextField(prompt, text: $text)
            .focused($focused)
            .settingsField(focused: focused)
    }
}
