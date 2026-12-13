import SwiftUI

/// A notification that arrives while the app is open, as a banner at the top: the
/// agent's face and name, what it needs, its words, and for an approval Deny and
/// Approve right there. Tap opens the agent; swipe it up to put it away.
struct Banner: Identifiable, Equatable {
    let id = UUID()
    var botId: String?
    var name: String
    var kind: String
    var body: String
    /// The approval's card, so it can be answered from the banner.
    var pendingId: String?
}

struct BannerHost: ViewModifier {
    @Environment(Session.self) private var session
    @Environment(ShellState.self) private var shell
    @State private var drag: CGFloat = 0
    @State private var busy = false
    /// The height of a page's header bar, below the status bar.
    private static let header: CGFloat = 54

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let banner = session.banner, !inItsChat(banner) {
                card(banner)
                    .offset(y: min(drag, 0) + max(drag, 0) * 0.15)
                    .gesture(DragGesture(minimumDistance: 8)
                        .onChanged { drag = $0.translation.height }
                        .onEnded { value in
                            withAnimation(.spring(duration: 0.3)) {
                                if value.translation.height < -30 { session.banner = nil }
                                drag = 0
                            }
                        })
                    .padding(.horizontal, 16)
                    // Under the page's header (its bar of buttons), not over it.
                    .padding(.top, Self.header)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(banner.id)
                    .task(id: banner.id) {
                        Haptic.tap()
                        // Something to answer stays longer.
                        try? await Task.sleep(for: .seconds(banner.pendingId == nil ? 5 : 12))
                        while busy || drag != 0 { try? await Task.sleep(for: .seconds(1)) }
                        withAnimation(.smooth) { if session.banner?.id == banner.id { session.banner = nil } }
                    }
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.22), value: session.banner)
    }

    /// A reply from the agent whose chat is on screen needs no banner: it's right there.
    private func inItsChat(_ banner: Banner) -> Bool {
        banner.kind == "reply" && banner.botId != nil && ChatOnScreen.shared.botId == banner.botId
    }

    /// One compact row: face, name and what it needs over one line of its words, and for
    /// an approval a round Deny and a small Approve at the end.
    private func card(_ banner: Banner) -> some View {
        let tint = Self.tint(banner.botId)
        let approval = banner.kind == "approval" && banner.botId != nil && banner.pendingId != nil
        return HStack(spacing: 10) {
            face(banner, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(banner.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if let need = Self.need(banner.kind) {
                        Text(need).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(tint, in: .capsule)
                            .fixedSize()
                    }
                }
                if !banner.body.isEmpty {
                    Text(banner.body).font(.system(size: 13)).foregroundStyle(Palette.textDim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if approval, let bot = banner.botId, let pending = banner.pendingId {
                HStack(spacing: 6) {
                    Button { decide(bot, pending, approve: false) } label: {
                        Icon(.close, size: 15).foregroundStyle(Palette.text)
                            .frame(width: 30, height: 30).background(Palette.raised, in: .circle)
                    }
                    Button { decide(bot, pending, approve: true) } label: {
                        Text("Approve").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 30).background(tint, in: .capsule)
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .padding(.leading, 8).padding(.trailing, approval ? 8 : 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .contentShape(.capsule)
        .onTapGesture {
            if let bot = banner.botId { session.openBotRequest = bot }
            withAnimation(.smooth) { session.banner = nil }
        }
    }

    private func face(_ banner: Banner, tint: Color) -> some View {
        ZStack {
            Circle().fill(tint.opacity(0.9))
            if let id = banner.botId, let image = SharedSpace.face(id) {
                Image(uiImage: image).resizable().scaledToFit().padding(2)
            } else {
                Text(String(banner.name.prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(.circle)
    }

    private func decide(_ bot: String, _ pending: String, approve: Bool) {
        busy = true
        Task {
            do {
                _ = try await session.api.decide(bot, pendingId: pending, decision: approve ? "once" : "deny")
                approve ? Haptic.success() : Haptic.heavy()
                await LiveActivities.finish(botId: bot, purpose: "needs_you", note: approve ? "Approved" : "Denied")
                withAnimation(.smooth) { session.banner = nil }
            } catch {
                session.banner = nil
                session.say("Couldn’t \(approve ? "approve" : "deny") that: \(error.localizedDescription)")
            }
            busy = false
        }
    }

    private static func need(_ kind: String) -> String? {
        switch kind {
        case "approval": "Needs OK"
        case "sign_in": "Sign in"
        case "question": "Question"
        default: nil
        }
    }

    /// The agent's colour (its robot's body), darkened enough for white words; a calm
    /// grey for a white robot.
    /// The agent's own colour, darkened enough to carry white text; shared with the
    /// Inbox and the cards from another conversation.
    static func tint(_ botId: String?) -> Color {
        let hex = botId.flatMap(SharedSpace.tint) ?? "#4a6bf2"
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return .accentColor }
        var (r, g, b) = (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
        let light = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if light > 0.72 { return Color(white: 0.2) }
        if light > 0.55 { let k = 0.55 / light; (r, g, b) = (r * k, g * k, b * k) }
        return Color(red: r, green: g, blue: b)
    }
}

extension View {
    func banners() -> some View { modifier(BannerHost()) }
}
