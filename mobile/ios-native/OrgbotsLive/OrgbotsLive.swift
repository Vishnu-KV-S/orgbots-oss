import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The app's Live Activities: an agent waiting on the person, or a task they watch.
@main
struct OrgbotsLiveBundle: WidgetBundle {
    var body: some Widget { NeedsYouLiveActivity() }
}

struct NeedsYouLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NeedsYouAttributes.self) { context in
            LockScreen(context: context)
                .activityBackgroundTint(agentTint(context).deep)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(link(shownId(context)))
        } dynamicIsland: { context in
            let tint = agentTint(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Face(context: context, size: 36).padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.kind != "done" {
                        Text(context.state.since, style: .timer)
                            .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                            .multilineTextAlignment(.trailing).frame(maxWidth: 64, alignment: .trailing)
                            .padding(.trailing, 2)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(headline(context)).font(.system(size: 16, weight: .bold)).lineLimit(1)
                            MoreChip(more: context.state.more)
                        }
                        if !detail(context.state).isEmpty {
                            Text(detail(context.state)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The island is short: the buttons only (the track is on the Lock Screen).
                    Actions(context: context, tint: tint, onIsland: true)
                        .padding(.horizontal, 2).padding(.top, 8)
                }
            } compactLeading: {
                Face(context: context, size: 24)
            } compactTrailing: {
                Status(state: context.state, tint: tint)
            } minimal: {
                Face(context: context, size: 24)
                    .overlay(Circle().stroke(tint.accent, lineWidth: 2))
            }
            .widgetURL(link(shownId(context)))
            .keylineTint(tint.accent)
        }
    }
}

// MARK: Lock Screen

/// The Lock Screen card, the whole of it in the agent's colour: what it needs, where it
/// is (asked → needs you → carries on), and the buttons.
private struct LockScreen: View {
    let context: ActivityViewContext<NeedsYouAttributes>

    var body: some View {
        let tint = agentTint(context)
        let state = context.state
        // Apple's Live Activities are at most about 160 points tall: one line of what the
        // agent said, a slim track and short buttons fit; more is cut off.
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(headline(context)).font(.system(size: 16, weight: .bold)).lineLimit(1)
                        MoreChip(more: state.more)
                    }
                    if !detail(state).isEmpty {
                        Text(detail(state)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Face(context: context, size: 36, onColour: true)
            }
            if state.kind != "done" {
                Track(kind: state.kind, tint: tint.color, on: .white)
            }
            Footer(context: context, tint: tint)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(LinearGradient(colors: [tint.color, tint.deep], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

/// Under the track: the buttons, or for a task at work its time and a Stop.
private struct Footer: View {
    let context: ActivityViewContext<NeedsYouAttributes>
    let tint: Tint

    var body: some View {
        let state = context.state
        switch state.kind {
        case "working":
            HStack {
                (Text("Started ") + Text(state.since, style: .time)).font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button(intent: StopAgentIntent(botId: shownId(context))) {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        Text("Stop").font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 30)
                    .background(Color.black.opacity(0.2), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        case "done":
            EmptyView()
        default:
            Actions(context: context, tint: tint, onIsland: false)
        }
    }
}

// MARK: pieces

/// "+2": how many more agents wait after this one (the card shows them in turn).
private struct MoreChip: View {
    let more: Int

    var body: some View {
        if more > 0 {
            Text("+\(more)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Color.white.opacity(0.22), in: .capsule)
                .fixedSize()
        }
    }
}

/// Where the agent is: asked → needs you (or working) → carries on; the middle one big.
private struct Track: View {
    let kind: String
    /// The agent's colour, for the icon in the big middle dot.
    let tint: Color
    /// The colour the track is drawn in: white on the card, the agent's on the island.
    let on: Color

    var body: some View {
        HStack(spacing: 0) {
            node("checkmark", size: 20, fill: on.opacity(0.3), icon: .white)
            Capsule().fill(on.opacity(0.6)).frame(height: 3)
            node(middleSymbol, size: 26, fill: on, icon: on == .white ? tint : .white)
            Capsule().fill(on.opacity(0.22)).frame(height: 3)
            node("play.fill", size: 20, fill: on.opacity(0.18), icon: .white.opacity(0.85))
        }
    }

    private var middleSymbol: String {
        switch kind {
        case "approval": "hand.raised.fill"
        case "sign_in": "key.fill"
        case "question": "questionmark"
        default: "gearshape.fill"
        }
    }

    private func node(_ symbol: String, size: CGFloat, fill: Color, icon: Color) -> some View {
        Image(systemName: symbol).font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(icon)
            .frame(width: size, height: size).background(fill, in: .circle)
    }
}

/// Deny and Approve, or one button that opens the app where answering needs it.
private struct Actions: View {
    let context: ActivityViewContext<NeedsYouAttributes>
    let tint: Tint
    let onIsland: Bool

    var body: some View {
        let id = shownId(context)
        let state = context.state
        let height: CGFloat = onIsland ? 36 : 38
        // On the card: a dark Deny and a white Approve in the agent's colour; on the
        // black island: a grey Deny and an Approve filled with the agent's colour.
        let solid = onIsland ? tint.accent : Color.white
        let solidText = onIsland ? (tint.mono ? Color.black : Color.white) : tint.text
        HStack(spacing: 10) {
            switch state.kind {
            case "approval" where state.pendingId != nil:
                Button(intent: DenyNeedsYouIntent(botId: id, pendingId: state.pendingId!)) {
                    Text("Deny").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 104, height: height)
                        .background(onIsland ? Color.white.opacity(0.16) : Color.black.opacity(0.18), in: .capsule)
                }
                Button(intent: ApproveNeedsYouIntent(botId: id, pendingId: state.pendingId!)) {
                    Text("Approve").font(.system(size: 15, weight: .bold)).foregroundStyle(solidText)
                        .frame(maxWidth: .infinity).frame(height: height)
                        .background(solid, in: .capsule)
                }
            case "working", "done":
                EmptyView()
            default:
                Link(destination: link(id)) {
                    Text(state.kind == "sign_in" ? "Sign in" : "Answer").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(solidText)
                        .frame(maxWidth: .infinity).frame(height: height)
                        .background(solid, in: .capsule)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// In the compact Dynamic Island: a pill in the agent's colour saying what it needs, or
/// how long it has worked.
private struct Status: View {
    let state: NeedsYouAttributes.ContentState
    let tint: Tint

    var body: some View {
        switch state.kind {
        case "working":
            Text(state.since, style: .timer).monospacedDigit()
                .font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(tint.accent)
                .multilineTextAlignment(.trailing).frame(maxWidth: 44)
        case "done":
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(tint.accent)
        default:
            Text(state.kind == "approval" ? "Needs OK" : state.kind == "sign_in" ? "Sign in" : "Question")
                .font(.system(size: 12, weight: .bold)).foregroundStyle(tint.mono ? .black : .white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(tint.accent, in: .capsule)
        }
    }
}

/// The agent's face as the app last drew it (`SharedSpace`), else its initial.
private struct Face: View {
    let context: ActivityViewContext<NeedsYouAttributes>
    let size: CGFloat
    /// On the agent's colour: a light disc behind it.
    var onColour = false

    var body: some View {
        let id = shownId(context)
        let tint = agentTint(context)
        ZStack {
            Circle().fill(onColour ? Color.white.opacity(0.25) : tint.color)
            if let image = SharedSpace.face(id) {
                Image(uiImage: image).resizable().scaledToFit().padding(size * 0.06)
            } else {
                Text(String(name(context).prefix(1)).uppercased())
                    .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

/// The agent the card shows now (it moves from agent to agent), else its first.
private func shownId(_ context: ActivityViewContext<NeedsYouAttributes>) -> String {
    context.state.botId ?? context.attributes.botId
}

private func name(_ context: ActivityViewContext<NeedsYouAttributes>) -> String {
    let shown = context.state.botName ?? context.attributes.botName
    return shown.isEmpty ? "Your agent" : shown
}

/// "Maya needs your OK", "Maya is working", "Maya · Approved".
private func headline(_ context: ActivityViewContext<NeedsYouAttributes>) -> String {
    let who = name(context)
    switch context.state.kind {
    case "approval": return "\(who) needs your OK"
    case "sign_in": return "\(who) needs you to sign in"
    case "question": return "\(who) has a question"
    case "working": return "\(who) is working"
    default: return "\(who) · \(context.state.title.isEmpty ? "Done" : context.state.title)"
    }
}

/// The line under the headline: what the agent said.
private func detail(_ state: NeedsYouAttributes.ContentState) -> String {
    state.kind == "done" ? "" : state.body
}

/// The agent's colour, from its robot's body: `color` for the card, `deep` a darker
/// shade for its gradient, `text` for words on white. A white robot gets a black card
/// (`mono`), a light one is darkened so white words stay readable on it.
private struct Tint {
    let color: Color
    let deep: Color
    let text: Color
    var mono = false
    /// The accent on the black Dynamic Island: white for a white robot.
    var accent: Color { mono ? .white : color }
}

private func agentTint(_ context: ActivityViewContext<NeedsYouAttributes>) -> Tint {
    var (r, g, b) = rgb(SharedSpace.tint(shownId(context))) ?? (0.29, 0.42, 0.95)
    let light = 0.2126 * r + 0.7152 * g + 0.0722 * b
    if light > 0.72 {
        // White and near-white robots: a black card.
        return Tint(color: Color(white: 0.16), deep: Color(white: 0.02), text: .black, mono: true)
    }
    if light > 0.55 {
        let k = 0.55 / light
        (r, g, b) = (r * k, g * k, b * k)
    }
    let color = Color(red: r, green: g, blue: b)
    let deep = Color(red: r * 0.72, green: g * 0.72, blue: b * 0.72)
    let text = Color(red: r * 0.85, green: g * 0.85, blue: b * 0.85)
    return Tint(color: color, deep: deep, text: text)
}

private func rgb(_ hex: String?) -> (Double, Double, Double)? {
    guard let hex else { return nil }
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
}



private func link(_ botId: String) -> URL {
    URL(string: "orgbots://bot/\(botId)")!
}
