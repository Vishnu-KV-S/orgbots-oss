import SwiftUI
import WebKit

/// Real, live 3D heads for a list — the web app's own robots, moving in their moods —
/// at the cost of **one** web view and one WebGL context however many rows there are.
///
/// A list page lays a `LiveHeadsLayer` over itself; each avatar in it is a `LiveHead`,
/// which reports where it sits. The layer's page (`window.orgbots.seats`, the web app's
/// `BotStage`) draws every head in one pass at those places. A web view can't follow a
/// native scroll frame for frame, so while anything moves — a scroll, the drawer, a drag
/// along the tab bar — the layer steps aside and each row shows its picture; a moment
/// after it all settles the live heads take their places again.
@Observable
final class HeadStage {
    struct Seat: Equatable {
        var rect: CGRect
        var appearance: JSON
        var mood: String
    }

    /// The seats whose live heads are showing (their pictures step aside).
    private(set) var live: Set<String> = []
    /// Where the web view sits, in the layer: just around the heads drawn, not the whole
    /// page — the canvas renders only those pixels each frame.
    private(set) var box: CGRect = .zero
    /// The web view is on (drawing, though still see-through until `live`): only when all
    /// is still, so nothing is spent while the list moves.
    private(set) var resting = false

    @ObservationIgnored fileprivate var seats: [String: Seat] = [:]
    @ObservationIgnored fileprivate var origin: CGRect = .zero
    @ObservationIgnored fileprivate weak var web: WKWebView?
    @ObservationIgnored fileprivate var ready = false
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var seatedWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var waits = 0
    @ObservationIgnored private var foreground: NSObjectProtocol?

    init() {
        // Back from the background: look again (the page may have lost its context).
        foreground = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moving() }
        }
    }

    func place(_ id: String, rect: CGRect, appearance: JSON, mood: String) {
        let seat = Seat(rect: rect, appearance: appearance, mood: mood)
        guard seats[id] != seat else { return }
        let moved = seats[id].map { $0.rect != rect } ?? true
        seats[id] = seat
        moved ? moving() : push()
    }

    /// The list is changing wholesale (Agents to Groups): every live head off at once,
    /// none back until the rows that leave have gone and the new ones are in place.
    func hush(for duration: Duration = .milliseconds(450)) {
        quietUntil = .now + duration
        if !live.isEmpty { live = [] }
        if resting { resting = false }
        moving()
    }

    @ObservationIgnored private var quietUntil = ContinuousClock.now

    func remove(_ id: String) {
        guard seats.removeValue(forKey: id) != nil else { return }
        moving()
    }

    fileprivate func layerMoved(_ frame: CGRect) {
        guard frame != origin else { return }
        origin = frame
        moving()
    }

    /// Something moved: show the pictures now, and the live heads once it has been still —
    /// and once the page says it has drawn them where they now are.
    func moving() {
        if !live.isEmpty { withAnimation(.easeOut(duration: 0.08)) { live = [] } }
        if resting { resting = false }
        settle?.cancel()
        seatedWaiter?.resume()
        seatedWaiter = nil
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            if self.quietUntil > .now {
                try? await Task.sleep(until: self.quietUntil)
                guard !Task.isCancelled else { return }
            }
            if ClipClock.shared.paused { return self.moving() }
            guard self.ready else { return }
            // On (still see-through) first, so the page can draw the new places at all.
            self.resting = true
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            self.push()
            self.waits += 1
            let wait = self.waits
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                self.seatedWaiter = c
                // Not forever: a page that never says leaves the pictures up after a beat.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    if self.waits == wait { self.seated() }
                }
            }
            guard !Task.isCancelled, self.ready else { return }
            withAnimation(.easeOut(duration: 0.18)) { self.live = self.shown }
        }
    }

    /// The page has drawn the heads where they were last sent.
    fileprivate func seated() {
        seatedWaiter?.resume()
        seatedWaiter = nil
    }

    /// The page can't draw (its process was ended, or its WebGL context lost): back to the
    /// pictures, and a fresh page, which says when it is ready again.
    fileprivate func lost() {
        ready = false
        if !live.isEmpty { live = [] }
        resting = false
        seated()
        if let web, let url = Bot3DPage.url { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
    }

    /// The seats drawn live: only those wholly in the clear, between the header and the
    /// foot — what is under the blurred bars keeps its picture, and so its blur.
    @ObservationIgnored private var shown: Set<String> = []

    fileprivate func push() {
        guard ready, let web else { return }
        let insets = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets ?? .zero
        let clear = CGRect(x: 0, y: insets.top + 56, width: origin.width,
                           height: max(0, origin.height - insets.top - 56 - insets.bottom - 64))
        let placed: [(id: String, rect: CGRect, seat: Seat)] = seats.compactMap { id, seat in
            let r = seat.rect.offsetBy(dx: -origin.minX, dy: -origin.minY)
            return clear.contains(r) ? (id, r, seat) : nil
        }
        // The canvas only as big as the heads it draws, with room for their hops, glow
        // and shadow past their boxes.
        if let first = placed.first {
            let margin = (placed.map(\.rect.width).max() ?? 0) * 0.45
            let union = placed.dropFirst().reduce(first.rect) { $0.union($1.rect) }.insetBy(dx: -margin, dy: -margin)
            let snapped = CGRect(x: union.minX.rounded(.down), y: union.minY.rounded(.down),
                                 width: union.width.rounded(.up), height: union.height.rounded(.up))
            if snapped != box { box = snapped }
        }
        let list: [JSON] = placed.map { p in
            [
                "id": .string(p.id), "x": .number(p.rect.minX - box.minX), "y": .number(p.rect.minY - box.minY),
                "size": .number(p.rect.width), "appearance": p.seat.appearance, "seed": .string(p.id), "mood": .string(p.seat.mood),
            ]
        }
        let drawn = Set(placed.map(\.id))
        shown = drawn
        // An empty list takes the canvas down altogether: nothing renders off this page.
        Bot3DPage.call(web, "seats", .array(list))
        if !live.isEmpty { live = live.intersection(drawn) }
    }
}

/// The one web view that draws a list's live heads, laid over the list.
struct LiveHeadsLayer: View {
    let stage: HeadStage
    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                // Hidden (and so not rendering at all) while anything moves.
                LiveHeadsWebView(stage: stage, hidden: !stage.resting)
                    .frame(width: max(1, stage.box.width), height: max(1, stage.box.height))
                    .offset(x: stage.box.minX, y: stage.box.minY)
                    .opacity(stage.live.isEmpty ? 0 : 1)
            }
            .allowsHitTesting(false)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.layerMoved($0) }
            .onChange(of: ClipClock.shared.paused) { stage.moving() }
            .accessibilityHidden(true)
    }
}

private struct LiveHeadsWebView: UIViewRepresentable {
    let stage: HeadStage
    var hidden: Bool

    func makeCoordinator() -> Coordinator { Coordinator(stage: stage) }

    func makeUIView(context: Context) -> WKWebView {
        let web = Bot3DPage.makeWebView(handler: context.coordinator)
        web.navigationDelegate = context.coordinator
        web.isHidden = true
        stage.web = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // A hidden web view's page stops drawing frames: none are spent while the list moves.
        if web.isHidden != hidden { web.isHidden = hidden }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let stage: HeadStage
        init(stage: HeadStage) { self.stage = stage }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = Bot3DPage.decode(message.body) else { return }
            switch m["type"].string {
            case "ready":
                stage.ready = m["webgl"].bool
                stage.moving()
            case "seated":
                stage.seated()
            case "lost":
                stage.lost()
            default:
                break
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { stage.lost() }
    }
}

private struct HeadStageKey: EnvironmentKey { static let defaultValue: HeadStage? = nil }

extension EnvironmentValues {
    /// The live-heads layer of the list this view is in, if it has one.
    var headStage: HeadStage? {
        get { self[HeadStageKey.self] }
        set { self[HeadStageKey.self] = newValue }
    }
}

/// A bot's head in a list: live 3D through the list's layer when it has one and all is
/// still; its picture (or recorded clip) otherwise, and while anything moves.
struct LiveHead: View {
    var botId: String
    var appearance: JSON
    var mood: String
    var size: CGFloat
    var working = false
    /// Where in the list this head is, when one bot can show twice (a group's faces).
    var seat: String? = nil
    @Environment(\.headStage) private var stage
    @State private var rect: CGRect = .zero
    /// On the page: a row on its way out still moves (its leaving transition), and must
    /// not take its seat back once gone.
    @State private var present = false

    private var key: String { seat ?? botId }
    private var shown: Bool { stage?.live.contains(key) == true }

    var body: some View {
        BotAvatar(botId: botId, appearance: appearance, mood: mood, size: size, working: working)
            .opacity(shown ? 0 : 1)
            .background {
                if working, shown {
                    // The working pulse stays, under the live head.
                    Circle().fill(Color(hex: Look.resolve(id: botId, saved: appearance)["screen"]?.string ?? "#7fe7ff").opacity(0.18))
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { now in
                rect = now
                seatIt()
            }
            .onChange(of: mood) { seatIt() }
            .onChange(of: appearance) { seatIt() }
            .onAppear { present = true; seatIt() }
            .onDisappear {
                present = false
                stage?.remove(key)
            }
    }

    private func seatIt() {
        guard present, rect.width > 0 else { return }
        stage?.place(key, rect: rect, appearance: .object(Look.resolve(id: botId, saved: appearance)), mood: mood)
    }
}
