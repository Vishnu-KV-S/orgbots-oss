import SwiftUI
import UIKit
import WebKit

/// Pictures of bots' heads, for lists: one web view per row would be too heavy, so a
/// single hidden renderer draws each bot's head in its current mood to a picture, kept in
/// memory and on disk.
@MainActor
final class BotSnapshots: NSObject, WKScriptMessageHandler {
    static let shared = BotSnapshots()
    static let pixels = 192

    private var web: WKWebView?
    private var ready = false
    private var webgl = true
    private var memory: [String: UIImage] = [:]
    private var waiting: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
    private var queue: [(key: String, request: JSON)] = []
    private var inFlight: Set<String> = []
    private var clips: [String: CGImage] = [:]
    private var clipsWaiting: [String: [CheckedContinuation<CGImage?, Never>]] = [:]

    private let folder: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("bot-heads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func key(botId: String, appearance: JSON, mood: String) -> String {
        let look = Look.resolve(id: botId, saved: appearance)
        let parts = look.keys.sorted().map { "\($0)=\(look[$0]!.display)" } + [mood, "v3"]
        return Data(parts.joined(separator: "|").utf8).base64URL
    }

    // MARK: clips — a head's animation, recorded once by the renderer (as Flutter's
    // `BotClip`): `frames` frames at `fps`, `size` px a side, `cols` across one sheet. The
    // last `overlap` frames run on past the loop and fade into its first ones.

    enum Clip {
        static let version = 2, size = 144, fps = 30, frames = 100, overlap = 10, cols = 10
        static let loop = frames - overlap
    }

    static func clipKey(botId: String, appearance: JSON, mood: String) -> String {
        key(botId: botId, appearance: appearance, mood: mood) + "-clip\(Clip.version)"
    }

    func cachedClip(_ key: String) -> CGImage? {
        if let hit = clips[key] { return hit }
        let file = folder.appendingPathComponent(key + ".png")
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data)?.cgImage {
            clips[key] = image
            return image
        }
        return nil
    }

    /// This bot's head in this mood, moving; nil where WebGL is unavailable or
    /// recording failed (callers keep the picture).
    func clip(botId: String, appearance: JSON, mood: String) async -> CGImage? {
        let key = Self.clipKey(botId: botId, appearance: appearance, mood: mood)
        if let hit = cachedClip(key) { return hit }
        guard webgl else { return nil }
        return await withCheckedContinuation { continuation in
            let first = clipsWaiting[key] == nil
            clipsWaiting[key, default: []].append(continuation)
            guard first else { return }
            queue.append((key, [
                "id": .string(key), "appearance": .object(Look.resolve(id: botId, saved: appearance)),
                "seed": .string(botId), "mood": .string(mood), "size": JSON(Clip.size),
                "frames": JSON(Clip.frames), "fps": JSON(Clip.fps), "cols": JSON(Clip.cols),
            ]))
            Task {
                try? await Task.sleep(for: .seconds(90))
                self.finishClip(key, nil)
            }
            pump()
        }
    }

    private func finishClip(_ key: String, _ image: CGImage?) {
        inFlight.remove(key)
        queue.removeAll { $0.key == key }
        for c in clipsWaiting.removeValue(forKey: key) ?? [] { c.resume(returning: image) }
        pump()
    }

    func cached(_ key: String) -> UIImage? {
        if let hit = memory[key] { return hit }
        let file = folder.appendingPathComponent(key + ".png")
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            memory[key] = image
            return image
        }
        return nil
    }

    /// The picture for this bot in this mood, drawing it if need be; nil where WebGL is
    /// unavailable or the draw failed (callers keep the bundled head).
    func image(botId: String, appearance: JSON, mood: String) async -> UIImage? {
        let key = Self.key(botId: botId, appearance: appearance, mood: mood)
        if let hit = cached(key) { return hit }
        guard webgl else { return nil }
        return await withCheckedContinuation { continuation in
            let first = waiting[key] == nil
            waiting[key, default: []].append(continuation)
            if first {
                queue.append((key, [
                    "id": .string(key), "appearance": .object(Look.resolve(id: botId, saved: appearance)),
                    "seed": .string(botId), "mood": .string(mood), "framing": "head", "size": JSON(Self.pixels),
                ]))
                // Not forever: a page that never answers leaves the bundled head.
                Task {
                    try? await Task.sleep(for: .seconds(12))
                    self.finish(key, nil)
                }
                pump()
            }
        }
    }

    private func finish(_ key: String, _ image: UIImage?) {
        inFlight.remove(key)
        queue.removeAll { $0.key == key }
        for c in waiting.removeValue(forKey: key) ?? [] { c.resume(returning: image) }
        pump()
    }

    private func pump() {
        guard ensureHost(), ready else { return }
        // A few at a time: the page draws them one after another.
        while inFlight.count < 3, !queue.isEmpty {
            let next = queue.removeFirst()
            inFlight.insert(next.key)
            Bot3DPage.call(web!, next.request["frames"].isNull ? "snapshot" : "clip", next.request)
        }
    }

    /// The renderer sits in the window, nearly invisible: WebGL needs a view on screen to
    /// draw at full speed.
    private func ensureHost() -> Bool {
        if web != nil { return true }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            Task { try? await Task.sleep(for: .milliseconds(300)); self.pump() }
            return false
        }
        let view = Bot3DPage.makeWebView(handler: self)
        // One point in the bottom corner, under the home bar: it has to be on screen to
        // draw, and iOS can show a web view as a solid box whatever its opacity — at the
        // top left it hid the back button. The page draws at its own size whatever this is.
        view.frame = CGRect(x: window.bounds.width - 1, y: window.bounds.height - 1, width: 1, height: 1)
        view.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        view.alpha = 0.01
        window.insertSubview(view, at: 0)
        web = view
        return true
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = Bot3DPage.decode(message.body) else { return }
        switch m["type"].string {
        case "ready":
            ready = true
            webgl = m["webgl"].bool
            if !webgl {
                for key in Array(waiting.keys) { finish(key, nil) }
                for key in Array(clipsWaiting.keys) { finishClip(key, nil) }
            }
            pump()
        case "snapshot":
            let key = m["id"].string
            let b64 = m["data"].string.split(separator: ",").last.map(String.init) ?? ""
            guard let data = Data(base64Encoded: b64), let image = UIImage(data: data) else { return finish(key, nil) }
            memory[key] = image
            try? data.write(to: folder.appendingPathComponent(key + ".png"))
            finish(key, image)
        case "clip":
            let key = m["id"].string
            let b64 = m["data"].string.split(separator: ",").last.map(String.init) ?? ""
            guard let data = Data(base64Encoded: b64), let image = UIImage(data: data)?.cgImage else { return finishClip(key, nil) }
            clips[key] = image
            try? data.write(to: folder.appendingPathComponent(key + ".png"))
            finishClip(key, image)
        case "error":
            let key = m["id"].string
            if clipsWaiting[key] != nil { finishClip(key, nil) } else { finish(key, nil) }
        default:
            break
        }
    }
}

/// A bot's head in a list: its own picture in its mood once drawn, the bundled head until
/// then. A working bot gets a soft pulse in its screen's colour.
struct BotAvatar: View {
    var botId: String
    var appearance: JSON
    var mood = "idle"
    var size: CGFloat = 44
    var working = false

    @State private var image: UIImage?
    @State private var clip: CGImage?
    @State private var pulse = false

    var body: some View {
        let look = Look.resolve(id: botId, saved: appearance)
        let key = BotSnapshots.key(botId: botId, appearance: appearance, mood: mood)
        ZStack {
            if working {
                Circle()
                    .fill(Color(hex: look["screen"]?.string ?? "#7fe7ff").opacity(0.35))
                    .scaleEffect(pulse ? 1.05 : 0.8)
                    .opacity(pulse ? 0.15 : 0.7)
                    .animation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
            }
            if let sheet = clip ?? BotSnapshots.shared.cachedClip(BotSnapshots.clipKey(botId: botId, appearance: appearance, mood: mood)) {
                ClipPlayer(sheet: sheet, offset: Double(abs(botId.hashValue) % 997) / 997 * Double(BotSnapshots.Clip.loop))
                    .transition(.opacity)
            } else if let image = image ?? BotSnapshots.shared.cached(key) {
                Image(uiImage: image).resizable().interpolation(.medium).scaledToFit()
                    .transition(.opacity)
            } else {
                BundledHead(look: look, size: size)
            }
        }
        .frame(width: size, height: size)
        .task(id: key) {
            clip = nil
            if let drawn = await BotSnapshots.shared.image(botId: botId, appearance: appearance, mood: mood) {
                withAnimation(.easeOut(duration: 0.2)) { image = drawn }
                // The face notifications and Live Activities show for this agent.
                SharedSpace.saveFace(drawn, botId: botId)
            }
            // Then the head moving, as on the web, once its clip is recorded.
            if let moving = await BotSnapshots.shared.clip(botId: botId, appearance: appearance, mood: mood) {
                withAnimation(.easeOut(duration: 0.25)) { clip = moving }
            }
        }
        .accessibilityHidden(true)
    }
}

extension BotAvatar {
    init(bot: Bot, size: CGFloat = 44) {
        self.init(botId: bot.id, appearance: bot.appearance, mood: Look.mood(of: bot), size: size, working: bot.working)
    }
}

/// One frame of a clip at a time, from its sheet, at the clip's frame rate. At the loop's
/// seam the run-on frames fade into the first ones, so it plays round with no jump. Each
/// bot starts at its own point in the loop, so a list never moves in step.
struct ClipPlayer: View {
    var sheet: CGImage
    var offset: Double
    private static let start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / Double(BotSnapshots.Clip.fps), paused: ClipClock.shared.paused)) { ctx in
            Canvas { g, size in
                typealias C = BotSnapshots.Clip
                let t = ctx.date.timeIntervalSince(Self.start)
                let f = (t * Double(C.fps) + offset).truncatingRemainder(dividingBy: Double(C.loop)).rounded(.down)
                let i = Int(f)
                draw(&g, size, frame: i, opacity: 1)
                if i < C.overlap { draw(&g, size, frame: C.loop + i, opacity: 1 - f / Double(C.overlap)) }
            }
        }
    }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize, frame i: Int, opacity: Double) {
        typealias C = BotSnapshots.Clip
        // The sheet's frames are whatever pixels the page drew them at: `cols` across.
        let framePx = CGFloat(sheet.width) / CGFloat(C.cols)
        let col = CGFloat(i % C.cols), row = CGFloat(i / C.cols)
        let sheetSize = CGSize(width: CGFloat(C.cols) * size.width, height: CGFloat(sheet.height) / framePx * size.height)
        var layer = g
        layer.opacity = opacity
        layer.clip(to: Path(CGRect(origin: .zero, size: size)))
        layer.draw(Image(decorative: sheet, scale: 1), in: CGRect(x: -col * size.width, y: -row * size.height,
                                                                width: sheetSize.width, height: sheetSize.height))
    }
}

private struct ClipsPausedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Hold every head's clip on its frame (while the page slides aside for the drawer).
    var clipsPaused: Bool {
        get { self[ClipsPausedKey.self] }
        set { self[ClipsPausedKey.self] = newValue }
    }
}

/// Holds every head's clip on its frame while something big moves — the page sliding aside
/// for the drawer, a drag along the tab bar — read only by the clips themselves, so
/// pausing them redraws them and nothing else.
@Observable
final class ClipClock {
    static let shared = ClipClock()
    var drawer = false
    var scrubbing = false
    var paused: Bool { drawer || scrubbing }
}
