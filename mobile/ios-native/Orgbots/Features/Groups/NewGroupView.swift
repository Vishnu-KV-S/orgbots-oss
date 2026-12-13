import SwiftUI

/// The most bots one group takes, as on the web.
let groupChatMaxMembers = 6

/// Start a group chat: a name, two to six bots, and a lead — the bot that answers a
/// message naming nobody. Calls `onSaved` with the new group. Given a `group`, it edits
/// that one's name, members and lead instead, and calls `onSaved` with it as saved.
struct NewGroupView: View {
    var bots: [Bot]
    var group: ChatGroup? = nil
    /// Shows a close button: in a sheet, where there is no back.
    var closable = true
    var onSaved: (ChatGroup) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var members: [String]
    @State private var lead: String?
    @State private var busy = false
    @State private var error: String?
    @State private var toggles = 0
    @FocusState private var naming: Bool

    init(bots: [Bot], group: ChatGroup? = nil, closable: Bool = true, onSaved: @escaping (ChatGroup) -> Void) {
        self.bots = bots
        self.group = group
        self.closable = closable
        self.onSaved = onSaved
        _name = State(initialValue: group?.name ?? "")
        _members = State(initialValue: group?.members.map(\.id) ?? [])
        _lead = State(initialValue: group?.leadBotId)
    }

    /// The bots to choose from. A member that is hidden (or not in the list at all) still
    /// shows, so it can be taken out.
    private var choices: [Bot] {
        bots.filter { !$0.hidden || members.contains($0.id) }
            + (group?.members ?? []).filter { m in !bots.contains { $0.id == m.id } }.map {
                Bot(["id": .string($0.id), "name": .string($0.name), "label": .string($0.label)])
            }
    }

    private var chosen: [Bot] {
        let all = choices
        return members.compactMap { id in all.first { $0.id == id } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Talk to several agents at once. Name one with @ to give it the request, or @everyone; a message naming nobody goes to the lead.")
                    .font(.system(size: 14.5)).lineSpacing(5).foregroundStyle(Palette.textDim)
                NewGroupLabel("Name")
                TextField(text: $name) { Text("Book buying").foregroundStyle(Palette.textFaint) }
                    .textInputAutocapitalization(.sentences)
                    .font(.system(size: 17)).foregroundStyle(Palette.text)
                    .focused($naming)
                    .padding(.horizontal, 16).padding(.vertical, 15)
                    .background(ChatColors.sheetCard, in: .rect(cornerRadius: Radii.md))
                    .overlay { if naming { RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.lineStrong, lineWidth: 1.5) } }
                NewGroupLabel("Agents · \(members.count) of up to \(groupChatMaxMembers)")
                ForEach(choices) { bot in
                    let selected = members.contains(bot.id)
                    let enabled = selected || members.count < groupChatMaxMembers
                    Button { toggle(bot) } label: {
                        HStack(spacing: 12) {
                            BotAvatar(botId: bot.id, appearance: bot.appearance, mood: selected ? "happy" : Look.mood(of: bot), size: 44)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(bot.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                                if !bot.label.isEmpty {
                                    Text(bot.label).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Icon(selected ? .checkCircleOutline : .radioButtonUnchecked)
                                .foregroundStyle(selected ? Palette.text : Palette.textFaint)
                                .contentTransition(.opacity)
                        }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.45)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if chosen.count >= 2 {
                    NewGroupLabel("Lead")
                    NewGroupFlow(spacing: 8) {
                        ForEach(chosen) { bot in
                            let on = lead == bot.id
                            Button {
                                Haptic.tap()
                                lead = bot.id
                            } label: {
                                HStack(spacing: 6) {
                                    if on { Icon(.check, size: 16) }
                                    Text(bot.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                }
                                .foregroundStyle(on ? Palette.onAccent : Palette.text)
                                .padding(.horizontal, 14).frame(minHeight: 36)
                                .background(on ? Palette.accent : ChatColors.sheetCard, in: .capsule)
                                .overlay { if !on { Capsule().strokeBorder(Palette.line) } }
                                .frame(minHeight: 48)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .background(ChatColors.sheet.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let error { ChatNotice(error) }
                // Never dimmed: a faded label is hard to read, so a tap says what is
                // missing instead.
                ChatPill(label: group == nil ? "Start the group" : "Save", busy: busy) {
                    if members.count < 2 {
                        withAnimation { error = "Pick at least two agents" }
                    } else {
                        Task { await save() }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
            .frame(maxWidth: 720)
        }
        .navigationTitle(group == nil ? "New group" : "Edit group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if closable {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Icon(.close) }.accessibilityLabel("Close")
                }
            }
        }
        .sensoryFeedback(.selection, trigger: toggles)
    }

    private func toggle(_ bot: Bot) {
        toggles += 1
        error = nil
        if let at = members.firstIndex(of: bot.id) {
            members.remove(at: at)
            if lead == bot.id { lead = members.first }
        } else if members.count < groupChatMaxMembers {
            members.append(bot.id)
            if lead == nil { lead = bot.id }
        }
    }

    private func save() async {
        busy = true
        error = nil
        let names = Dictionary(choices.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = typed.isEmpty ? members.compactMap { names[$0] }.joined(separator: ", ") : typed
        do {
            let saved: ChatGroup
            if let editing = group {
                var fields: Json = ["members": JSON(members), "lead": JSON(lead)]
                if finalName != editing.name { fields["name"] = .string(finalName) }
                saved = try await session.api.updateGroup(editing.id, .object(fields))
            } else {
                saved = try await session.api.createGroup(name: finalName, members: members, lead: lead)
            }
            Haptic.success()
            onSaved(saved)
        } catch {
            busy = false
            withAnimation { self.error = error.localizedDescription }
        }
    }
}

/// A quiet label over a part of the form (Flutter's `SectionLabel`).
private struct NewGroupLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            .padding(.top, 22).padding(.bottom, 8).padding(.leading, 6)
    }
}

/// Lays children out in rows, wrapping, from the left (the lead's chips).
private struct NewGroupFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
