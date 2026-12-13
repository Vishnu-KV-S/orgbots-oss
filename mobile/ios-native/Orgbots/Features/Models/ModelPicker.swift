import SwiftUI

/// The catalog, read once and shared by every chat: it changes only when an admin
/// changes it, and a chat should not wait on it to open.
enum ModelCatalog {
    private static var api: API?
    private static var pending: Task<(models: [AiModel], canManage: Bool), Error>?

    /// The models people can pick, read once per server.
    static func load(_ api: API, fresh: Bool = false) async throws -> [AiModel] {
        try await catalog(api, fresh: fresh).models
    }

    /// The models, and whether this person may manage the catalog (Settings shows
    /// Models only to them).
    static func catalog(_ api: API, fresh: Bool = false) async throws -> (models: [AiModel], canManage: Bool) {
        if fresh || pending == nil || self.api !== api {
            self.api = api
            pending = Task { try await api.listModels() }
        }
        let task = pending!
        do {
            return try await task.value
        } catch {
            // A failure isn't kept: the next one asks again.
            if pending == task { pending = nil }
            throw error
        }
    }

    /// Forget the catalog: an admin changed it.
    static func invalidate() { pending = nil }

    /// "Pro 5" and "High", or "Auto" alone: what the composer's chip says of a choice.
    static func describe(_ models: [AiModel], modelId: String?, effort: String?) -> (name: String, effort: String?) {
        guard let model = models.first(where: { $0.id == modelId }) else { return ("Auto", nil) }
        return (model.name, effortLabel(effort ?? model.defaultEffort))
    }

    static func effortLabel(_ effort: String) -> String { effort.isEmpty ? "" : effort.prefix(1).uppercased() + effort.dropFirst() }

    static func effortHint(_ effort: String) -> String {
        switch effort {
        case "low": "Fastest, for simple asks"
        case "medium": "Balanced for everyday work"
        case "high": "More care on harder work"
        case "max": "Thinks longest, for the toughest problems"
        default: ""
        }
    }
}

/// A bot's model and effort, as the chat's model chip offers them: the catalog with what
/// each is for and its version, the one in use ticked, and below it how hard the model
/// thinks. Calls `onChosen` with (modelId, effort) — nils for automatic — or not at all
/// when dismissed.
struct ModelPickerView: View {
    let models: [AiModel]
    let modelId: String?
    let effort: String?
    var onChosen: (String?, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked = 0

    private var model: AiModel? { models.first { $0.id == modelId } }
    private var currentEffort: String? { effort ?? model?.defaultEffort }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ModelPickerGroup {
                        ModelPickerOption(title: "Auto",
                                          subtitle: "Picks a model for each step: quick ones for small steps, thinking when it’s stuck",
                                          selected: model == nil) { pick(nil, nil) }
                        ForEach(models) { m in
                            ModelPickerOption(title: m.name, subtitle: m.description, version: m.model, selected: m.id == model?.id) {
                                pick(m.id, nil)
                            }
                        }
                    }
                    if let model, model.efforts.count > 1 {
                        ModelPickerGroup {
                            NavigationLink {
                                efforts(model)
                            } label: {
                                ModelPickerOptionLabel(title: "Effort", trailing: ModelCatalog.effortLabel(currentEffort ?? ""))
                            }
                            .buttonStyle(SettingsRowPress())
                            .simultaneousGesture(TapGesture().onEnded { Haptic.tap() })
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Icon(.close) }
                        .accessibilityLabel("Close")
                }
            }
        }
        .sensoryFeedback(.selection, trigger: picked)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func efforts(_ model: AiModel) -> some View {
        ScrollView {
            ModelPickerGroup {
                ForEach(model.efforts, id: \.self) { e in
                    ModelPickerOption(title: ModelCatalog.effortLabel(e), subtitle: ModelCatalog.effortHint(e), selected: e == currentEffort) {
                        pick(model.id, e)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle("Effort")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ modelId: String?, _ effort: String?) {
        picked += 1
        onChosen(modelId, effort)
        dismiss()
    }
}

/// Rows on one rounded card, with hairlines between them inset from both edges.
private struct ModelPickerGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content()) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle().fill(Palette.line).frame(height: 0.5).padding(.horizontal, 20)
                    }
                    row
                }
            }
        }
        .settingsCard()
    }
}

/// One row of the picker: a name, its version, what it's for, and a tick when in use.
private struct ModelPickerOption: View {
    var title: String
    var subtitle = ""
    var version: String?
    var selected = false
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ModelPickerOptionLabel(title: title, subtitle: subtitle, version: version, selected: selected)
        }
        .buttonStyle(SettingsRowPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ModelPickerOptionLabel: View {
    var title: String
    var subtitle = ""
    var version: String?
    /// A value and a chevron, for a row that opens more.
    var trailing: String?
    var selected = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let version, !version.isEmpty {
                    Text("\(title)\(Text("  \(version)").font(.system(size: 13)).foregroundStyle(Palette.textFaint))")
                        .font(.system(size: 16.5)).tracking(-0.2).foregroundStyle(Palette.text)
                } else {
                    Text(title).font(.system(size: 16.5)).tracking(-0.2).foregroundStyle(Palette.text)
                }
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Palette.textDim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing {
                Text(trailing).font(.system(size: 16)).foregroundStyle(Palette.textDim)
                Icon(.chevronRight, size: 18).foregroundStyle(Palette.textFaint)
            } else if selected {
                Icon(.check, size: 20).foregroundStyle(Palette.text)
            }
        }
        .padding(.leading, 20).padding(.trailing, 16).padding(.vertical, 12)
        .frame(minHeight: 56)
        .contentShape(.rect)
    }
}
