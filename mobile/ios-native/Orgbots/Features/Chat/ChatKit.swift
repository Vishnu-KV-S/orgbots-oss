import SwiftUI
import UIKit

// The small pieces the Flutter app's conversation is drawn with — `Shimmer`,
// `ThinkingDots`, `Notice`, `PillButton`, `BotText`, `StreamingText`, the step icons —
// rebuilt here for the chat and group screens.

// MARK: icons

/// Each kind of step's icon, as Flutter's `actionIcons` (`text.dart`).
let chatActionIcons: [String: Ic] = [
    "navigate": .public, "click": .adsClick, "type": .keyboardOutlined, "press": .keyboardReturn,
    "select": .unfoldMore, "scroll": .swapVert, "hover": .nearMeOutlined, "back": .arrowBack,
    "forward": .arrowForward, "reload": .refresh, "wait": .pauseCircleOutline, "upload": .uploadOutlined,
    "copy": .contentCopy, "paste": .contentPaste, "download": .downloadOutlined, "point": .adsClick,
    "desktop_click": .adsClick, "attach": .attachFile, "remember": .bookmarkAddOutlined,
    "forget": .bookmarkRemoveOutlined, "recall": .menuBookOutlined, "update_brief": .assignmentOutlined,
    "create_bot": .personAddAlt, "ask_bot": .forumOutlined, "bot_answer": .chatBubbleOutline,
    "observe": .centerFocusWeak, "plan": .formatListBulleted, "request": .assignmentTurnedInOutlined,
    "look": .visibilityOutlined, "sign_in": .keyOutlined, "list_files": .folderOpenOutlined,
    "read_file": .descriptionOutlined, "write_file": .noteAddOutlined, "append_file": .postAdd,
    "edit_file": .editNote, "move_file": .driveFileMoveOutline, "copy_file": .fileCopyOutlined,
    "delete_file": .deleteOutline, "review": .verifiedUserOutlined, "use_connector": .apps,
    "run_command": .terminal, "save_skill": .layers, "use_skill": .layers, "save_routine": .schedule,
    "delete_routine": .schedule, "check_back": .update, "cancel_check": .alarmOff,
    "create_project": .projects, "update_project": .projects, "add_to_project": .driveFileMoveOutline,
    "delete_project": .deleteOutline, "delete_bot": .deleteOutline, "stop_bot": .stopCircleOutlined, "assign_role": .badgeOutlined,
    "create_task": .assignmentOutlined, "update_task": .assignmentTurnedInOutlined, "calculate": .calculator,
    "list_sheets": .sheets, "read_sheet": .sheets, "write_sheet": .sheets, "list_events": .calendar,
    "create_event": .calendar, "update_event": .calendar, "cancel_event": .calendar,
]

/// A step with no icon of its own: plain work, not a flourish.
let chatStepIcon = Ic.activity

/// An icon for an attachment or a file, by its media type (Flutter's `iconForMediaType`).
func chatIcon(forMediaType t: String) -> Ic {
    if t.hasPrefix("image/") { return .imageOutlined }
    if t.hasPrefix("video/") { return .movieOutlined }
    if t.hasPrefix("audio/") { return .audiotrackOutlined }
    if t == "application/pdf" { return .pictureAsPdfOutlined }
    if t.contains("spreadsheet") || t == "text/csv" { return .tableChartOutlined }
    if t.contains("presentation") { return .slideshowOutlined }
    if t.hasPrefix("text/") || t.contains("word") { return .descriptionOutlined }
    return .insertDriveFileOutlined
}

// MARK: colour

enum ChatColors {
    /// The quiet fill of the composer's round buttons and model chip: the text colour,
    /// faintly.
    static let quiet = Color(UIColor { t in
        UIColor(Palette.text).resolvedColor(with: t).withAlphaComponent(t.userInterfaceStyle == .dark ? 0.1 : 0.06)
    })

    /// A card's face from top to bottom, as Flutter's `glassCard`: a touch lighter at the top.
    static func cardTop(strong: Bool) -> Color {
        Color(UIColor { t in
            let face = UIColor(strong ? Palette.raised : Palette.surface).resolvedColor(with: t)
            return face.chatBlend(.white, t.userInterfaceStyle == .dark ? 0.035 : 0.55)
        })
    }

    static func cardRim(strong: Bool) -> Color {
        strong ? Palette.lineStrong : Color(UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.09) : UIColor.black.withAlphaComponent(0.07)
        })
    }

    /// A sheet's ground, as iOS's grouped forms (Flutter's `sheetColor`).
    static let sheet = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1C1C1E) : UIColor(hex: 0xF2F2F7) })
    /// A card's face on a sheet (Flutter's `sheetCardColor`).
    static let sheetCard = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2C2C2E) : UIColor(hex: 0xFFFFFF) })
}

extension UIColor {
    fileprivate func chatBlend(_ other: UIColor, _ t: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
    }
}

// MARK: motion

/// A bright band sweeping across the text while something works (Flutter's `Shimmer`):
/// faint to bright to faint, right to left, every two seconds. The content takes its
/// colour from here, so it must not set its own.
struct ChatShimmer: ViewModifier {
    var active: Bool
    var color: Color = Palette.textFaint
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        if active && !reduce {
            TimelineView(.animation) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                // In Flutter's alignment units (-1…1): the band travels from 1.6 to -1.6.
                let x = 1.6 - t * 3.2
                content.foregroundStyle(LinearGradient(
                    colors: [color, Palette.text, color],
                    startPoint: UnitPoint(x: (x - 0.6 + 1) / 2, y: 0.5),
                    endPoint: UnitPoint(x: (x + 0.6 + 1) / 2, y: 0.5)
                ))
            }
        } else {
            content.foregroundStyle(color)
        }
    }
}

extension View {
    func chatShimmer(_ active: Bool = true, color: Color = Palette.textFaint) -> some View {
        modifier(ChatShimmer(active: active, color: color))
    }
}

/// Three dots rolling round small circles, each a little behind the one before
/// (Flutter's `ThinkingDots`).
struct ChatThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        TimelineView(.animation(paused: reduce)) { ctx in
            let phase = reduce ? 0.25 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { i in
                    let raw = (phase - Double(i) * 0.14).truncatingRemainder(dividingBy: 1)
                    let angle = (raw < 0 ? raw + 1 : raw) * 2 * .pi
                    let top = (1 - sin(angle)) / 2
                    Circle().fill(Palette.textFaint)
                        .overlay(Circle().fill(Palette.text).opacity(0.35 + 0.45 * top))
                        .frame(width: 6.5, height: 6.5)
                        .offset(x: 2.6 * cos(angle), y: 2.6 * sin(angle))
                }
            }
            .frame(height: 14)
        }
        .accessibilityHidden(true)
    }
}

/// "Thinking", with the dots, while the bot is on it and has not started its reply.
struct ChatThinkingRow: View {
    var label = "Thinking"
    var body: some View {
        HStack(spacing: 10) {
            ChatThinkingDots()
            Text(label).font(.system(size: 16)).lineLimit(2).chatShimmer()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

// MARK: pieces

/// A short message in a rounded box (Flutter's `Notice`): red for an error.
struct ChatNotice: View {
    var text: String
    var error = true
    init(_ text: String, error: Bool = true) {
        self.text = text
        self.error = error
    }
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium)).lineSpacing(3)
            .foregroundStyle(error ? Palette.danger : Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
    }
}

/// Flutter's `PillButton`, full width: 52 high, 16pt semibold, a spinner while busy.
struct ChatPill: View {
    enum Kind { case primary, secondary, ghost, danger }
    var label: String
    var icon: Ic?
    var kind: Kind = .primary
    var busy = false
    var action: () -> Void

    var body: some View {
        let fg: Color = switch kind {
        case .primary: Palette.onAccent
        case .danger: Palette.danger
        default: Palette.text
        }
        let face = Button {
            Haptic.tap()
            action()
        } label: {
            ZStack {
                HStack(spacing: 8) {
                    if let icon { Icon(icon, size: 19) }
                    Text(label).font(.system(size: 16, weight: .semibold)).tracking(-0.2)
                        .lineLimit(2).multilineTextAlignment(.center)
                }
                .opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(fg) }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .danger: Capsule().fill(Palette.raised)
                case .ghost: Capsule().strokeBorder(Palette.lineStrong)
                case .secondary: Color.clear
                }
            }
            .contentShape(.capsule)
            .animation(.easeOut(duration: 0.15), value: busy)
        }
        .buttonStyle(PressScale())
        .disabled(busy)
        .accessibilityLabel(label)
        if kind == .secondary {
            face.glassEffect(.regular.tint(Palette.raised.opacity(0.85)).interactive(), in: .capsule)
        } else {
            face
        }
    }
}

/// A small faint icon button that ticks for a moment once it has copied.
struct ChatCopyButton: View {
    var text: String
    var size: CGFloat = 16
    var frame = CGSize(width: 32, height: 28)
    var label = "Copy"
    @State private var done = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            UISelectionFeedbackGenerator().selectionChanged()
            done = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                done = false
            }
        } label: {
            Icon(done ? .checkRounded : .copyRounded, size: size)
                .foregroundStyle(Palette.textFaint)
                .contentTransition(.opacity)
                .frame(width: frame.width, height: frame.height)
                .contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.85))
        .animation(.easeOut(duration: 0.15), value: done)
        .accessibilityLabel(label)
    }
}

// MARK: taps

/// A button that answers a tap only. A plain `Button` fires when the finger lifts even
/// after a sideways swipe across it (the back swipe, the drawer), so a picture or a
/// step line in the chat would open on a swipe; a tap gesture fails once the finger
/// moves, so here a swipe, a scroll or a hold opens nothing.
struct TapButton<Label: View>: View {
    var action: () -> Void
    var label: Label

    init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        label
            .contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

// MARK: text

/// A bot's reply as text (Flutter's `BotText`). Replies carry what bots read off web
/// pages, so they are untrusted: the few things a reply uses — links, `code`,
/// **bold**, bullet and numbered lines, headings — become styled text and everything
/// else stays text. A fenced block reads as code.
struct ChatText: View {
    var text: String
    var size: CGFloat = 17

    init(_ text: String, size: CGFloat = 17) {
        self.text = text
        self.size = size
    }

    var body: some View {
        let blocks = ChatTextBlock.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                view(block).padding(.top, i == 0 ? 0 : Self.gap(blocks[i - 1], block))
            }
        }
        .textSelection(.enabled)
        .tint(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The space over a block, as Claude's replies read: list items close together, a
    /// heading well apart from what came before it, paragraphs a line's gap apart.
    private static func gap(_ before: ChatTextBlock, _ block: ChatTextBlock) -> CGFloat {
        switch (before, block) {
        case (_, .heading): 22
        case (.heading, _): 10
        case (.bullet, .bullet): 7
        default: 14
        }
    }

    @ViewBuilder private func view(_ block: ChatTextBlock) -> some View {
        switch block {
        case .paragraph(let s):
            styled(Text(Self.inline(s, size: size)))
        case .heading(let s):
            styled(Text(Self.inline(s, size: size)).font(.system(size: size + 1, weight: .semibold)))
        case .bullet(let depth, let marker, let s):
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                styled(Text(depth > 0 && marker == "•" ? "◦" : marker))
                    .frame(width: marker == "•" ? 22 : 26, alignment: .leading)
                    .padding(.leading, marker == "•" ? 6 : 2)
                styled(Text(Self.inline(s, size: size)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(depth, 4)) * 22)
        case .code(let s):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(s).font(.system(size: size - 3, design: .monospaced)).lineSpacing(4).foregroundStyle(Palette.text).padding(14)
            }
            .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
        }
    }

    private func styled(_ t: Text) -> some View {
        t.font(.system(size: size)).lineSpacing(size * 0.22)
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static let inlinePattern = try! NSRegularExpression(
        pattern: #"(https?://[^\s<>()]+[^\s<>().,;:!?'"]|`[^`\n]+`|\*\*[^*\n]+\*\*)"#
    )

    /// Links, `code` and **bold** in a line; the rest as it is.
    static func inline(_ line: String, size: CGFloat = 17) -> AttributedString {
        var out = AttributedString()
        let ns = line as NSString
        var last = 0
        for m in inlinePattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last { out += AttributedString(ns.substring(with: NSRange(location: last, length: m.range.location - last))) }
            let token = ns.substring(with: m.range)
            if token.hasPrefix("`") {
                // Thin spaces either side stand in for the chip's padding.
                var a = AttributedString("\u{2009}" + String(token.dropFirst().dropLast()) + "\u{2009}")
                a.font = .system(size: (size * 0.86).rounded(), design: .monospaced)
                a.backgroundColor = Palette.raised
                out += a
            } else if token.hasPrefix("**") {
                var a = AttributedString(String(token.dropFirst(2).dropLast(2)))
                a.inlinePresentationIntent = .stronglyEmphasized
                out += a
            } else {
                var a = AttributedString(token)
                a.link = URL(string: token)
                a.underlineStyle = .single
                out += a
            }
            last = m.range.location + m.range.length
        }
        if last < ns.length { out += AttributedString(ns.substring(from: last)) }
        return out
    }
}

enum ChatTextBlock: Hashable {
    case paragraph(String), heading(String), bullet(Int, String, String), code(String)

    static func parse(_ text: String) -> [ChatTextBlock] {
        var out: [ChatTextBlock] = []
        var para: [String] = []
        var code: [String]?
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        for line in text.components(separatedBy: "\n") {
            if code != nil {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    out.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { flush(); code = []; continue }
            if let m = line.wholeMatch(of: /(\s*)([-*•]|\d+\.)\s+(.*)/) {
                flush()
                let marker = m.2.contains(where: \.isNumber) ? String(m.2) : "•"
                let depth = m.1.replacingOccurrences(of: "\t", with: "  ").count / 2
                out.append(.bullet(depth, marker, String(m.3)))
            } else if let m = line.wholeMatch(of: /#{1,4}\s+(.*)/) {
                flush()
                out.append(.heading(String(m.1)))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else {
                para.append(line)
            }
        }
        if let code { out.append(.code(code.joined(separator: "\n"))) }
        flush()
        return out
    }
}

/// A reply as the bot writes it (Flutter's `StreamingText`): the text flows on at an
/// even pace — faster when it falls behind what has arrived — rather than jumping in
/// bursts as the server sends it. With reduce motion on it is the text, as is.
struct ChatStreamingText: View {
    var text: String
    @State private var shown: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// The most that ever flows in at once: a bigger burst is shown at once but its end.
    private static let flowing = 48

    var body: some View {
        let count = text.count
        let n = reduce ? count : min(shown ?? max(0, count - Self.flowing), count)
        ChatText(String(text.prefix(n)))
            .task(id: text) {
                guard !reduce else { return }
                var at = Double(shown ?? max(0, count - Self.flowing))
                while !Task.isCancelled, Int(at) < count {
                    let floor = Double(max(0, count - Self.flowing))
                    if at < floor { at = floor }
                    // At least 55 characters a second; a quarter-second behind when it lags.
                    let rate = max(55, (Double(count) - at) * 4)
                    at = min(Double(count), at + rate / 60)
                    shown = Int(at)
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            .accessibilityAddTraits(.updatesFrequently)
    }
}
