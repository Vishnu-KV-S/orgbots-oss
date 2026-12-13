import SwiftUI

/// One thing an assistant or a bot wants to know, in a shape answered with a tap — the
/// runtime's `domain.bots.Question`, field for field: `choice` (one of `options`),
/// `multi` (any of them), `confirm` (yes or no; `options` may rename the two), or `text`,
/// `number` and `date` (typed; `hint` is an example). A choice takes the person's own
/// answer too unless `other` is false.
struct AskQuestion: Identifiable, Hashable {
    /// Its place and words: the same question read again (the chat rereads its messages
    /// on every refresh) is the same question, so the card keeps its place and answers.
    var id: String
    var question: String
    var kind: String
    var options: [String]
    var other: Bool
    var hint: String?

    static func list(_ j: JSON) -> [AskQuestion] {
        j.array.enumerated().compactMap { n, q in
            let question = q["question"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return nil }
            let kind = ["choice", "multi", "confirm", "text", "number", "date"].contains(q["kind"].string) ? q["kind"].string : (q["options"].strings.count >= 2 ? "choice" : "text")
            if (kind == "choice" || kind == "multi") && q["options"].strings.count < 2 { return nil }
            return AskQuestion(id: "\(n):\(question)", question: question, kind: kind, options: q["options"].strings,
                               other: q["other"].boolOrNil ?? true, hint: q["hint"].stringOrNil)
        }
    }

    /// The answers to tap: the options, or Yes and No (or their two labels).
    var choices: [String]? {
        switch kind {
        case "choice", "multi": options
        case "confirm": options.count == 2 ? options : ["Yes", "No"]
        default: nil
        }
    }
}

/// The questions, one at a time, as the web's question dock asks them: tap an answer and
/// a single choice moves on by itself (or sends, at the last); several picks, or a typed
/// answer, go on with Next. The answers go back as the person's message, in words — the
/// answer alone for one question, else each question with its answer — exactly as the
/// web writes them, so a bot reads the same whichever app answered.
struct AskCard: View {
    /// Who asks: "Assistant", a bot's name.
    var asker: String
    var questions: [AskQuestion]
    /// Answered after the conversation moved on: each answer goes back with its question,
    /// even a lone one, so it reads on its own.
    var late = false
    var onSend: (String) async -> Bool
    /// Put the card aside and type instead.
    var onDismiss: (() -> Void)?

    private struct Answer: Equatable {
        var picked: [Int] = []
        var other = ""
        var typed = ""
        var date: Date?
    }

    @State private var at = 0
    @State private var answers: [Answer] = []
    @State private var sending = false
    @State private var forward = true
    /// The move on after a single pick: one at a time, so a second tap can't skip ahead.
    @State private var advance: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var q: AskQuestion { questions[min(at, questions.count - 1)] }
    private var a: Answer { answers.indices.contains(at) ? answers[at] : Answer() }
    private var last: Bool { at == questions.count - 1 }

    // Its buttons sit beside its fields: a tap on Next or an option keeps the keyboard.
    var body: some View { card.keepsKeyboard() }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            head
            VStack(alignment: .leading, spacing: 12) {
                Text(q.question).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                if q.kind == "multi" {
                    Text("Pick any that apply").font(.system(size: 12.5)).foregroundStyle(Palette.textFaint)
                }
                if let choices = q.choices {
                    VStack(spacing: 6) {
                        ForEach(Array(choices.enumerated()), id: \.offset) { i, label in
                            choiceRow(i, label)
                        }
                        if q.kind != "confirm" && q.other { otherField }
                    }
                } else {
                    typedField
                }
            }
            .id(at)
            .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            foot
        }
        .padding(16)
        .background(Palette.bg, in: .rect(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Palette.lineStrong.opacity(0.7), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: at)
        .onAppear { if answers.count != questions.count { answers = questions.map { _ in Answer() } } }
        // New questions (not the same ones read again) start over.
        .onChange(of: questions) { old, new in
            guard old != new else { return }
            advance?.cancel()
            at = 0
            answers = new.map { _ in Answer() }
        }
    }

    // MARK: pieces

    private var head: some View {
        HStack(spacing: 8) {
            Text("?").font(.system(size: 13, weight: .heavy)).foregroundStyle(Palette.onAccent)
                .frame(width: 22, height: 22).background(Palette.accent, in: .circle)
            Text("\(asker) asks").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.textDim)
            Spacer(minLength: 6)
            if questions.count > 1 {
                HStack(spacing: 4) {
                    ForEach(questions.indices, id: \.self) { i in
                        Capsule().fill(i == at ? Palette.text : (i < at ? Palette.textFaint : Palette.line))
                            .frame(width: i == at ? 16 : 6, height: 6)
                    }
                }
                .animation(.smooth, value: at)
                .accessibilityElement()
                .accessibilityLabel("Question \(at + 1) of \(questions.count)")
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Icon(.close, size: 15).foregroundStyle(Palette.textFaint).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Type instead")
            }
        }
    }

    private func choiceRow(_ i: Int, _ label: String) -> some View {
        let on = a.picked.contains(i)
        let multi = q.kind == "multi"
        return Button {
            Haptic.tap()
            if multi {
                update { $0.picked = on ? $0.picked.filter { $0 != i } : $0.picked + [i] }
            } else {
                // A single pick answers the question: on to the next, or sent.
                update { $0.picked = [i]; $0.other = "" }
                advance?.cancel()
                let from = at
                advance = Task {
                    try? await Task.sleep(for: .milliseconds(160))
                    // Only from the question it was picked on.
                    guard !Task.isCancelled, at == from else { return }
                    next()
                }
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if multi {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(on ? Palette.accent : Palette.lineStrong, lineWidth: 1.5)
                        if on { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.accent) }
                    } else {
                        Circle().strokeBorder(on ? Palette.accent : Palette.lineStrong, lineWidth: 1.5)
                        if on { Circle().fill(Palette.accent) }
                    }
                    if on { Icon(.check, size: 13).foregroundStyle(Palette.onAccent) }
                }
                .frame(width: 22, height: 22)
                Text(label).font(.system(size: 15.5)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(on ? Palette.text.opacity(0.06) : Palette.surface.opacity(0.6), in: .rect(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(on ? Palette.text.opacity(0.35) : Palette.line, lineWidth: on ? 1.1 : 0.75))
            .contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.98))
        .disabled(sending)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var otherField: some View {
        HStack(spacing: 12) {
            Icon(.editOutlined, size: 16).foregroundStyle(Palette.textFaint).frame(width: 22)
            TextField("", text: Binding(get: { a.other }, set: { new in
                update { $0.other = new; if q.kind != "multi", !new.isEmpty { $0.picked = [] } }
            }), prompt: Text("Something else").foregroundStyle(Palette.textFaint), axis: .vertical)
                .font(.system(size: 15.5)).lineLimit(1...4)
                .focused($focused)
                .submitLabel(last ? .send : .next)
                .onSubmit(next)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Palette.surface.opacity(0.6), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(focused ? Palette.text.opacity(0.35) : Palette.line, lineWidth: focused ? 1.1 : 0.75))
    }

    @ViewBuilder private var typedField: some View {
        if q.kind == "date" {
            DatePicker("", selection: Binding(get: { a.date ?? .now }, set: { d in update { $0.date = d } }), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(Palette.text)
        } else {
            TextField("", text: Binding(get: { a.typed }, set: { new in update { $0.typed = new } }),
                      prompt: Text(q.hint ?? (q.kind == "number" ? "0" : "Your answer")).foregroundStyle(Palette.textFaint),
                      axis: q.kind == "text" ? .vertical : .horizontal)
                .font(.system(size: 16)).lineLimit(1...6)
                .keyboardType(q.kind == "number" ? .decimalPad : .default)
                .focused($focused)
                .submitLabel(last ? .send : .next)
                .onSubmit(next)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .background(Palette.surface.opacity(0.6), in: .rect(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(focused ? Palette.text.opacity(0.35) : Palette.line, lineWidth: focused ? 1.1 : 0.75))
        }
    }

    private var foot: some View {
        HStack(spacing: 10) {
            if at > 0 {
                Button {
                    Haptic.tap()
                    advance?.cancel()
                    forward = false
                    at -= 1
                } label: {
                    Icon(.arrowBack, size: 18).foregroundStyle(Palette.text).frame(width: 46, height: 46)
                        .background(Palette.text.opacity(0.06), in: .circle)
                }
                .buttonStyle(PressScale(scale: 0.9))
                .accessibilityLabel("Back")
            }
            // Next is for what a tap doesn't finish: several picks, or a typed answer.
            if q.kind == "multi" || q.choices == nil || !a.other.trimmingCharacters(in: .whitespaces).isEmpty || at > 0 || questions.count > 1 {
                Button(action: next) {
                    ZStack {
                        Text(last ? "Send" : "Next").opacity(sending ? 0 : 1)
                        if sending { ProgressView().tint(Palette.onAccent) }
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .foregroundStyle(Palette.onAccent)
                    .background(Palette.accent, in: .capsule)
                }
                .buttonStyle(PressScale())
                .disabled(!answered(at) || sending)
                .opacity(answered(at) ? 1 : 0.4)
            }
        }
    }

    // MARK: answers

    private func update(_ change: (inout Answer) -> Void) {
        if answers.count != questions.count { answers = questions.map { _ in Answer() } }
        change(&answers[at])
    }

    private func answered(_ i: Int) -> Bool {
        guard answers.indices.contains(i) else { return false }
        let a = answers[i], q = questions[i]
        if q.choices != nil { return !a.picked.isEmpty || !a.other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if q.kind == "date" { return true }
        return !a.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func next() {
        guard answered(at), !sending else { return }
        if last {
            focused = false
            sending = true
            let text = written()
            Task {
                if !(await onSend(text)) { sending = false }
            }
        } else {
            forward = true
            at += 1
        }
    }

    private func answer(_ i: Int) -> String {
        let a = answers[i], q = questions[i]
        if let choices = q.choices {
            var words = a.picked.compactMap { choices.indices.contains($0) ? choices[$0] : nil }
            let own = a.other.trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { words.append(own) }
            return words.joined(separator: ", ")
        }
        if q.kind == "date" {
            // A Gregorian ISO date whatever the phone's calendar (not 2569 or 0008).
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: a.date ?? .now)
        }
        return a.typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The answer alone for one question, else each question with its answer.
    private func written() -> String {
        if questions.count == 1 && !late { return answer(0) }
        return questions.indices.map { "\(questions[$0].question) — \(answer($0))" }.joined(separator: "\n")
    }
}

/// Under questions in the history: tap to answer them, whenever.
struct AskChip: View {
    var count: Int
    /// Some are answered already: "Answer 1 more".
    var more = false
    var action: () -> Void
    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 7) {
                Text("?").font(.system(size: 11, weight: .heavy)).foregroundStyle(Palette.onAccent)
                    .frame(width: 18, height: 18).background(Palette.accent, in: .circle)
                Text(more ? "Answer \(count) more" : count == 1 ? "Answer the question" : "Answer \(count) questions")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text)
                Icon(.chevronRight, size: 13).foregroundStyle(Palette.textFaint)
            }
            .padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 7)
            .background(Palette.surface.opacity(0.7), in: .capsule)
            .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 0.75))
        }
        .buttonStyle(PressScale())
    }
}

/// Questions from earlier in the chat, answered in a sheet.
struct LateAsk: Identifiable {
    var id: String
    var questions: [AskQuestion]
}

struct AskSheet: View {
    var asker: String
    var ask: LateAsk
    var onSend: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            AskCard(asker: asker, questions: ask.questions, late: true) { text in
                let sent = await onSend(text)
                if sent { dismiss() }
                return sent
            } onDismiss: { dismiss() }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.medium, .large])
        .presentationCornerRadius(32)
    }
}

extension AskQuestion {
    /// What the person has answered to each of these, read from what they sent after them
    /// (oldest first): a line "question — answer", as the card writes them, wherever it is;
    /// failing that, a lone question's answer is the reply that came straight after it.
    static func answers(_ questions: [AskQuestion], replies: [String]) -> [String?] {
        var found: [String?] = questions.map { _ in nil }
        for reply in replies {
            for line in reply.split(separator: "\n") {
                let line = line.trimmingCharacters(in: .whitespaces)
                for (i, q) in questions.enumerated() where line.hasPrefix(q.question + " — ") {
                    found[i] = String(line.dropFirst(q.question.count + 3)).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        if questions.count == 1, found[0] == nil, let first = replies.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            found[0] = first
        }
        return found
    }
}

/// Questions in the history with what was answered: each answered one with its answer
/// under a check, and a chip for any still open.
struct AskHistory: View {
    var questions: [AskQuestion]
    var answers: [String?]
    var onAnswer: (() -> Void)?

    private var open: Int { answers.filter { $0 == nil }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if open < questions.count {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { i, q in
                        if let a = answers[i] {
                            HStack(alignment: .top, spacing: 10) {
                                Icon(.check, size: 13).foregroundStyle(Palette.onAccent)
                                    .frame(width: 20, height: 20).background(Palette.accent, in: .circle)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(q.question).font(.system(size: 13)).foregroundStyle(Palette.textFaint)
                                    Text(a).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.text)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .padding(14)
                .background(Palette.surface.opacity(0.6), in: .rect(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.75))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Answered")
            }
            if open > 0, let onAnswer {
                AskChip(count: open, more: open < questions.count, action: onAnswer)
            }
        }
    }
}
