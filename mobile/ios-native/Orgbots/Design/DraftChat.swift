import SwiftUI

/// A short chat with the assistant that drafts something — a project, an agent — and the
/// draft as it stands under it. The page owns the conversation and the draft; this draws
/// them, as a chat with an agent reads: yours in bubbles, its replies full width under its
/// head, "Drafting…" while it thinks, and a frosted composer at the foot.
struct DraftChat<Draft: View>: View {
    var title: String
    var intro: String
    var ideas: [String]
    var placeholder: String
    var chat: [(user: Bool, text: String)]
    var thinking: Bool
    var error: String?
    var showDraft: Bool
    /// What the assistant is asking now, to answer by tapping.
    var questions: [AskQuestion] = []
    /// Asks with what was typed and the model picked (nil for the default); false when
    /// it failed, so the text comes back to retry.
    var onAsk: (_ text: String, _ modelId: String?, _ effort: String?) async -> Bool
    @ViewBuilder var draft: () -> Draft

    @Environment(Session.self) private var session
    @State private var said = ""
    @FocusState private var focused: Bool
    /// Open while typing (or holding text): the field over a row with the model.
    @State private var opened = false
    @State private var models: [AiModel] = []
    @State private var modelId: String?
    @State private var effort: String?
    @State private var picking = false
    /// Each reply's questions, by its place in the chat, to answer later.
    @State private var asked: [Int: [AskQuestion]] = [:]
    @State private var lateAsk: LateAsk?

    private var canAsk: Bool { !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !thinking }

    var body: some View {
        content
            .onChange(of: questions, initial: true) { _, new in
                if !new.isEmpty, let last = chat.indices.last, !chat[last].user { asked[last] = new }
            }
            .solidSheet(item: $lateAsk) { ask in
                AskSheet(asker: "Assistant", ask: ask) { await onAsk($0, modelId, effort) }
            }
    }

    private var content: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if chat.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            BotAvatar(botId: "assistant", appearance: [:], mood: "happy", size: 56)
                            Text(title).font(.system(size: 26, weight: .semibold)).tracking(-0.5).foregroundStyle(Palette.text)
                            Text(intro).font(.system(size: 15.5)).foregroundStyle(Palette.textDim).lineSpacing(3)
                        }
                        .padding(.top, 10)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Try one").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textFaint)
                            ForEach(ideas, id: \.self) { idea in
                                Button {
                                    Haptic.tap()
                                    said = idea
                                    focused = true
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Icon(.chatBubbleOutline, size: 15).foregroundStyle(Palette.textFaint)
                                        Text(idea).font(.system(size: 15)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 13)
                                    .background(Palette.bg, in: .rect(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                    }
                    ForEach(Array(chat.enumerated()), id: \.offset) { n, line in
                        if line.user {
                            Text(line.text).font(.system(size: 16.5)).lineSpacing(3).foregroundStyle(Palette.text)
                                .padding(.horizontal, 17).padding(.vertical, 12)
                                .background(Palette.bubble, in: .rect(cornerRadius: 22, style: .continuous))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 48)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    BotAvatar(botId: "assistant", appearance: [:], mood: "idle", size: 24)
                                    Text("Assistant").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textDim)
                                }
                                RichText(text: line.text, size: 16.5)
                                if let q = asked[n], !(n == chat.count - 1 && !questions.isEmpty) {
                                    let given = AskQuestion.answers(q, replies: chat[(n + 1)...].filter(\.user).map(\.text))
                                    AskHistory(questions: q, answers: given, onAnswer: thinking ? nil : {
                                        lateAsk = LateAsk(id: "\(n)", questions: q.indices.filter { given[$0] == nil }.map { q[$0] })
                                    })
                                }
                            }
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    if thinking {
                        HStack(spacing: 8) {
                            BotAvatar(botId: "assistant", appearance: [:], mood: "thinking", size: 24, working: true)
                            ChatThinkingRow(label: "Drafting")
                        }
                        .transition(.opacity)
                    }
                    if !questions.isEmpty && !thinking {
                        AskCard(asker: "Assistant", questions: questions) { answer in
                            await onAsk(answer, modelId, effort)
                        }
                        .id(questions.map(\.id))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    if showDraft { draft().transition(.opacity.combined(with: .scale(scale: 0.97))) }
                    if let error { Notice(text: error) }
                    Color.clear.frame(height: 4).id("end")
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
                .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
                // A tap anywhere that is not the field puts the keyboard away.
                .background(Color.clear.contentShape(.rect).onTapGesture { focused = false })
                .animation(.smooth(duration: 0.3), value: chat.count)
                .animation(.smooth(duration: 0.3), value: thinking)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.count) { withAnimation(.smooth) { reader.scrollTo("end", anchor: .bottom) } }
            .onChange(of: thinking) { withAnimation(.smooth) { reader.scrollTo("end", anchor: .bottom) } }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer.keepsKeyboard() }
        }
    }

    private var open: Bool { opened || !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The agent chat's composer: at rest one row, the field and the send button; open,
    /// the field over a row with the model it drafts with and send.
    private var composer: some View {
        let open = open
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                TextField("", text: $said, prompt: Text(chat.isEmpty ? placeholder : "Answer, or add more").foregroundStyle(Palette.textFaint), axis: .vertical)
                    .font(.system(size: 17)).lineSpacing(3).lineLimit(1...6)
                    .foregroundStyle(Palette.text)
                    .focused($focused)
                    .onChange(of: said) { old, new in
                        // Return sends; a long answer still wraps.
                        guard new.count == old.count + 1, new.hasSuffix("\n") else { return }
                        said = old
                        send()
                    }
                    .padding(.top, open ? 12 : 14).padding(.bottom, open ? 8 : 14)
                    .padding(.horizontal, open ? 14 : 16)
                    .frame(minHeight: 48)
                if !open { sendButton }
            }
            if open {
                HStack(spacing: 4) {
                    if !models.isEmpty { modelChip }
                    Spacer(minLength: 0)
                    sendButton
                }
                // Inside the same margin as the text above: the chip's edge under the
                // field's first letter, the send button clear of the rounded corner.
                .padding(.leading, 9)
                .padding(.trailing, 2)
                .padding(.bottom, 2)
                .transition(.opacity)
            }
        }
        .padding(5)
        .glassEffect(.regular.tint(Palette.bg.opacity(0.55)).interactive(), in: .rect(cornerRadius: open ? 28 : 32, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: open ? 28 : 32, style: .continuous)
                .strokeBorder(Palette.lineStrong.opacity(0.7), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: 32))
        // A tap anywhere on the composer is a tap on its field.
        .onTapGesture { if !focused { focused = true } }
        .onChange(of: focused) { _, now in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { opened = now }
        }
        .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
        .animation(.smooth(duration: 0.25), value: open)
        .task { if models.isEmpty, let m = try? await ModelCatalog.load(session.api) { models = m } }
        .solidSheet(isPresented: $picking) {
            ModelPickerView(models: models, modelId: modelId, effort: effort) { id, e in
                picking = false
                modelId = id
                effort = e
            }
        }
    }

    private var sendButton: some View {
        Button(action: send) {
            Circle().fill(canAsk ? Palette.accent : Palette.text.opacity(0.06)).frame(width: 44, height: 44)
                .overlay {
                    Icon(.arrowUpward, size: 20).foregroundStyle(canAsk ? Palette.onAccent : Palette.textFaint)
                }
                .frame(width: 52, height: 52)
                .contentShape(.circle)
        }
        .buttonStyle(PressScale(scale: 0.88))
        .disabled(!canAsk)
        .accessibilityLabel("Send")
    }

    /// The model it drafts with — "Auto" for the server's own choice — and its effort,
    /// quieter, as the chat's model chip.
    private var modelChip: some View {
        let picked = ModelCatalog.describe(models, modelId: modelId, effort: effort)
        let name = modelId == nil ? "Auto" : picked.name
        let e = modelId == nil ? nil : picked.effort
        return Button {
            Haptic.tap()
            picking = true
        } label: {
            (Text(name).foregroundStyle(Palette.text)
                + Text(e.map { $0.isEmpty ? "" : "  \($0)" } ?? "").foregroundStyle(Palette.textFaint))
                .font(.system(size: 14.5)).tracking(-0.1).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(Palette.text.opacity(0.06), in: .capsule)
                .frame(height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.94))
        .accessibilityLabel("Model: \(name)")
    }

    private func send() {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !thinking else { return }
        said = ""
        Haptic.tap()
        Task {
            if !(await onAsk(text, modelId, effort)) { said = text }
        }
    }
}
