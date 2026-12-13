import SwiftUI

/// Consecutive steps folded into one quiet line that says what was done and how long it
/// took — "Read 3 files, ran 2 commands · 1m 6s ›" — not a boxed panel (Flutter's
/// `WorkBlock`). While the bot is on it the line shows its latest step, shimmering, and
/// the time running. Tapped, the steps open in a sheet; each step opens to what it did.
struct WorkBlockView: View {
    var item: WorkItem
    var live: Bool
    var botId: String
    @State private var open = false

    var body: some View {
        let steps = item.steps
        let failures = steps.filter { $0.ok == false }.count
        let latest = describeAction(steps.last!.action)
        let summary = live ? (latest.isEmpty ? "Working" : latest) : summary(failures: failures)
        TapButton {
            Haptic.tap()
            open = true
        } label: {
            // A quiet grey line with a chevron, as Claude's tool lines read: no icon,
            // no box. While it works the line shimmers and the time runs.
            HStack(spacing: 0) {
                Text(summary).font(.system(size: 15.5)).lineLimit(1).chatShimmer(live)
                    .id(live ? steps.last!.id : "done")
                    .transition(.opacity)
                if live, let started = item.startedAt {
                    Elapsed(since: started, size: 14).padding(.leading, 8)
                }
                Icon(.chevronRightRounded, size: 15).foregroundStyle(Palette.textFaint).padding(.leading, 6)
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
            .animation(.easeOut(duration: 0.15), value: steps.last!.id)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(live ? "Working: \(summary)" : summary)
        .accessibilityAddTraits(.isButton)
        .solidSheet(isPresented: $open) {
            WorkStepsSheet(item: item, botId: botId, live: live)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func summary(failures: Int) -> String {
        var parts = [WorkSummary.describe(item.steps)]
        if let took = WorkSummary.took(item) { parts.append(WorkSummary.span(took)) }
        if failures > 0 { parts.append("\(failures) failed") }
        return parts.joined(separator: " · ")
    }
}

enum WorkSummary {
    static func kind(_ type: String) -> String? {
        switch type {
        case "run_command": "command"
        case "read_file", "list_files": "read"
        case "write_file", "append_file", "edit_file", "move_file", "copy_file", "delete_file": "change"
        case "navigate", "click", "type", "press", "select", "scroll", "hover", "back", "forward", "reload", "observe",
             "look", "point", "desktop_click", "download", "upload", "copy", "paste", "wait", "sign_in", "attach": "browse"
        case "remember", "forget", "recall", "update_brief": "memory"
        case "use_skill", "save_skill": "skill"
        case "use_connector": "app"
        case "save_routine", "delete_routine", "check_back", "cancel_check": "routine"
        case "list_events", "create_event", "update_event", "cancel_event": "calendar"
        case "list_sheets", "read_sheet", "write_sheet": "sheet"
        case "calculate": "calc"
        case "assign_role", "create_task", "update_task": "board"
        // The bot's own thinking, not work done.
        case "plan", "request", "review": nil
        default: "other"
        }
    }

    /// The steps as a person would say them: "Read 3 files, ran 2 commands". The kinds of
    /// work that happened, in the order they first came, up to three.
    static func describe(_ steps: [BotMessage]) -> String {
        func plural(_ n: Int, _ one: String) -> String { n == 1 ? one : one + "s" }
        var order: [String] = []
        var counts: [String: Int] = [:]
        for s in steps {
            guard let k = kind(s.actionType) else { continue }
            if counts[k] == nil { order.append(k) }
            counts[k, default: 0] += 1
        }
        let pages = steps.filter { $0.actionType == "navigate" }.count
        let phrases = order.map { k -> String in
            let n = counts[k]!
            switch k {
            case "command": return "ran \(n) \(plural(n, "command"))"
            case "read": return "read \(n) \(plural(n, "file"))"
            case "change": return "changed \(n) \(plural(n, "file"))"
            case "browse": return pages > 0 ? "browsed \(pages) \(plural(pages, "page"))" : "used the browser"
            case "memory": return "updated memory"
            case "skill": return "used \(n) \(plural(n, "skill"))"
            case "app": return "used \(n) connected \(plural(n, "app"))"
            case "routine": return "set up a routine"
            case "calendar": return "updated the calendar"
            case "sheet": return "worked in a sheet"
            case "calc": return "calculated"
            case "board": return "updated the task board"
            default: return "\(n) \(plural(n, "step"))"
            }
        }
        if phrases.isEmpty { return steps.contains { $0.actionType == "plan" } ? "Planned" : "Worked" }
        let shown = phrases.prefix(3).joined(separator: ", ")
        return shown.prefix(1).uppercased() + shown.dropFirst() + (phrases.count > 3 ? " and more" : "")
    }

    /// The sheet's title: the same words as the line, with small counts in words, as
    /// Claude's "Used 2 tools, ran a command".
    static func sheetTitle(_ steps: [BotMessage]) -> String {
        describe(steps)
            .replacingOccurrences(of: "ran 1 command", with: "ran a command")
            .replacingOccurrences(of: "Ran 1 command", with: "Ran a command")
            .replacingOccurrences(of: "read 1 file", with: "read a file")
            .replacingOccurrences(of: "Read 1 file", with: "Read a file")
            .replacingOccurrences(of: "changed 1 file", with: "changed a file")
            .replacingOccurrences(of: "Changed 1 file", with: "Changed a file")
    }

    /// How long the block's work took, from what came before it to what came after.
    /// Unknown when it began long before its first step — a turn a routine started.
    static func took(_ item: WorkItem) -> TimeInterval? {
        let start = item.startedAt ?? item.steps.first!.createdAt
        let end = item.endedAt ?? item.steps.last!.createdAt
        let d = end.timeIntervalSince(start)
        return d < 0 || d > 6 * 3600 ? nil : d
    }

    /// How long a step took: from the step before it, as each is logged when it ends.
    static func stepTook(_ item: WorkItem, _ i: Int) -> TimeInterval? {
        guard let from = i == 0 ? item.startedAt : item.steps[i - 1].createdAt else { return nil }
        let d = item.steps[i].createdAt.timeIntervalSince(from)
        return d < 0 || d > 1800 ? nil : d
    }

    static func span(_ d: TimeInterval) -> String {
        let s = Int(d)
        if s < 1 { return "under 1s" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

/// A running clock since `since`: "1m 6s", ticking each second.
struct Elapsed: View {
    var since: Date
    var size: CGFloat = 12
    var color: Color = Palette.textFaint
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(WorkSummary.span(max(0, ctx.date.timeIntervalSince(since))))
                .font(.system(size: size).monospacedDigit()).foregroundStyle(color)
        }
    }
}

/// The block's steps in a sheet, kept current while the bot works: the list, and one
/// step opened in its place with a way back.
struct WorkStepsSheet: View {
    var item: WorkItem
    var botId: String
    var live: Bool
    /// The step opened, by id; the list when nil.
    @State private var opened: String?

    var body: some View {
        let index = opened.flatMap { id in item.steps.firstIndex { $0.id == id } }
        ZStack(alignment: .top) {
            if let index {
                WorkStepDetail(step: item.steps[index], botId: botId, took: WorkSummary.stepTook(item, index)) {
                    withAnimation(.smooth(duration: 0.25)) { opened = nil }
                }
                .id(item.steps[index].id)
                .transition(.asymmetric(insertion: .offset(x: 24).combined(with: .opacity), removal: .opacity))
            } else {
                WorkStepList(item: item, live: live && item.endedAt == nil) { step in
                    withAnimation(.smooth(duration: 0.25)) { opened = step.id }
                }
                .transition(.asymmetric(insertion: .offset(x: -24).combined(with: .opacity), removal: .opacity))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The sheet's header, as Claude's: a round close button on the left (back, when a step
/// is open), the title centred, a quiet line under it if there is one.
private struct WorkSheetHeader<Subtitle: View>: View {
    var title: String
    var onBack: (() -> Void)?
    @ViewBuilder var subtitle: () -> Subtitle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            VStack(spacing: 3) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                    .lineLimit(1).truncationMode(.tail)
                subtitle()
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 64)
            HStack {
                Button {
                    Haptic.tap()
                    if let onBack { onBack() } else { dismiss() }
                } label: {
                    Icon(onBack == nil ? .close : .chevronLeft, size: 19)
                        .foregroundStyle(Palette.text)
                        .frame(width: 42, height: 42)
                        .background(Palette.bg, in: .circle)
                        .overlay(Circle().strokeBorder(Palette.line))
                        .contentShape(.circle)
                }
                .buttonStyle(PressScale(scale: 0.9))
                .accessibilityLabel(onBack == nil ? "Close" : "Back")
                Spacer()
            }
        }
        .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 18)
    }
}

/// Every step of a block on a timeline.
private struct WorkStepList: View {
    var item: WorkItem
    var live: Bool
    var onOpen: (BotMessage) -> Void

    var body: some View {
        let steps = item.steps
        let failures = steps.filter { $0.ok == false }.count
        VStack(spacing: 0) {
            WorkSheetHeader(title: live ? "Working…" : WorkSummary.sheetTitle(steps)) {
                if live, let started = item.startedAt {
                    Elapsed(since: started, size: 13.5)
                } else if failures > 0 {
                    Text("\(failures) failed").font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                        WorkStepRow(step: step, took: WorkSummary.stepTook(item, i), first: i == 0,
                                    last: i == steps.count - 1 && !live) {
                            Haptic.tap()
                            onOpen(step)
                        }
                    }
                    if live { WorkNextStep() }
                }
                .padding(.horizontal, 24).padding(.bottom, 16)
            }
        }
    }
}

/// A step in the sheet, as Claude's: its icon, what it did, a chevron; a short line
/// joins each icon to the next.
private struct WorkStepRow: View {
    var step: BotMessage
    var took: TimeInterval?
    var first: Bool
    var last: Bool
    var onTap: () -> Void

    var body: some View {
        let failed = step.ok == false
        let what = describeAction(step.action)
        Button(action: onTap) {
            HStack(spacing: 0) {
                Icon(failed ? .close : (chatActionIcons[step.actionType] ?? chatStepIcon), size: 20)
                    .foregroundStyle(failed ? Palette.danger : Palette.textDim)
                    .frame(width: 24)
                Text(what.isEmpty ? step.content : what)
                    .font(.system(size: 17)).foregroundStyle(Palette.text).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                Icon(.chevronRightRounded, size: 18).foregroundStyle(Palette.textFaint).padding(.leading, 8)
            }
            .frame(height: 30)
            .padding(.vertical, 14)
            .overlay(alignment: .topLeading) {
                if !first { Rectangle().fill(Palette.lineStrong).frame(width: 1.5, height: 10).offset(x: 11.25, y: -8) }
            }
            .overlay(alignment: .bottomLeading) {
                if !last { Rectangle().fill(Palette.lineStrong).frame(width: 1.5, height: 10).offset(x: 11.25, y: 8) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel((what.isEmpty ? step.content : what) + (failed ? ", failed" : ""))
    }
}

/// The step being worked on now, at the foot of a live list.
private struct WorkNextStep: View {
    var body: some View {
        HStack(spacing: 0) {
            ProgressView().controlSize(.small).frame(width: 24)
            Text("Working on the next step").font(.system(size: 17)).lineLimit(1).chatShimmer()
                .padding(.leading, 16)
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .padding(.vertical, 14)
        .overlay(alignment: .topLeading) {
            Rectangle().fill(Palette.lineStrong).frame(width: 1.5, height: 10).offset(x: 11.25, y: -8)
        }
    }
}

/// One step, opened: what it did, why, what came of it.
struct WorkStepDetail: View {
    var step: BotMessage
    var botId: String
    var took: TimeInterval? = nil
    var onBack: (() -> Void)? = nil

    var body: some View {
        let a = step.action
        let output = step.payload["output"].string
        let failed = step.ok == false
        let what = describeAction(a)
        let exit = step.payload["exit_code"]
        VStack(spacing: 0) {
            WorkSheetHeader(title: what.isEmpty ? "Step" : what, onBack: onBack) {
                HStack(spacing: 6) {
                    Icon(failed ? .errorOutline : .checkCircleOutline, size: 14)
                        .foregroundStyle(failed ? Palette.text : Palette.textFaint)
                    Text(([
                        failed ? "Failed" : "Done",
                        step.createdAt.formatted(date: .omitted, time: .shortened),
                        took.map { "took \(WorkSummary.span($0))" },
                        exit.isNull ? nil : "exit \(exit.display)",
                    ] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(blocks(a, output: output, failed: failed).enumerated()), id: \.offset) { _, b in
                        if !b.text.isEmpty { DetailBox(label: b.label, text: b.text, mono: b.mono) }
                    }
                    if !step.screenshotId.isEmpty {
                        ScreenshotThumb(botId: botId, screenshotId: step.screenshotId)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 20)
            }
        }
    }

    private func blocks(_ a: JSON, output: String, failed: Bool) -> [(label: String, text: String, mono: Bool)] {
        func s(_ k: String) -> String { a[k].string }
        var out: [(String, String, Bool)] = []
        if !step.content.isEmpty { out.append((step.actionType == "plan" ? "Plan" : "Why", step.content, false)) }
        switch step.actionType {
        case "run_command":
            out.append(("Command", s("text").isEmpty ? s("command") : s("text"), true))
            if !output.isEmpty { out.append(("Output", output, true)) }
        case "navigate" where !s("url").isEmpty, "download" where !s("url").isEmpty: out.append(("Address", s("url"), true))
        case "type" where !a["secret"].bool && !s("text").isEmpty: out.append(("Typed", s("text"), false))
        case "read_file", "write_file", "append_file", "edit_file", "delete_file": out.append(("File", s("path"), true))
        case "move_file", "copy_file": out.append(("From", s("path"), true)); out.append(("To", s("to"), true))
        case "use_connector": if !output.isEmpty { out.append(("Result", output, false)) }
        default: break
        }
        if failed && !step.error.isEmpty { out.append(("Error", step.error, false)) }
        return out.map { (label: $0.0, text: $0.1, mono: $0.2) }
    }
}

/// A labelled box of text with a copy button, as a step's command and its output.
struct DetailBox: View {
    var label: String
    var text: String
    var mono = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textDim)
                Spacer()
                ChatCopyButton(text: text)
            }
            ScrollView {
                Text(text)
                    .font(mono ? .custom("Menlo", size: 12.5) : .system(size: 14))
                    .lineSpacing(mono ? 5 : 6)
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
            .overlay(RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.line))
        }
        .padding(.bottom, 16)
    }
}
