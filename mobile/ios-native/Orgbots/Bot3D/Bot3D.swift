import SwiftUI
import WebKit

/// The web app's 3D robot heads. Rather than redraw them, the app ships the web's own
/// renderer (`Resources/bot3d/index.html`, built by `mobile/bot3d`) and shows it in a
/// transparent WKWebView, driven through `window.orgbots`:
///
///   show({ appearance, seed, mood, framing, poke, act })   the live head
///   snapshot({ id, appearance, seed, mood, framing, size }) render once, reply with a PNG
///
/// The page answers on the `Bot3D` channel: `{type: "ready", webgl}`, `{type: "snapshot",
/// id, data}`, `{type: "error", id}`.
enum Bot3DPage {
    static let url = Bundle.main.url(forResource: "index", withExtension: "html")

    static func configuration(handler: WKScriptMessageHandler) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        let content = WKUserContentController()
        // The page posts to `window.Bot3D.postMessage(string)`, as webview_flutter injects it.
        content.addUserScript(WKUserScript(
            source: "window.Bot3D = { postMessage: function (m) { window.webkit.messageHandlers.Bot3D.postMessage(m); } };",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(WeakHandler(handler), name: "Bot3D")
        config.userContentController = content
        config.suppressesIncrementalRendering = true
        config.allowsInlineMediaPlayback = true
        return config
    }

    static func makeWebView(handler: WKScriptMessageHandler) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: configuration(handler: handler))
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        if let url {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    static func call(_ web: WKWebView, _ method: String, _ arg: JSON) {
        let json = String(data: arg.encoded(), encoding: .utf8) ?? "{}"
        web.evaluateJavaScript("window.orgbots && window.orgbots.\(method)(\(json))", completionHandler: nil)
    }

    static func decode(_ body: Any) -> JSON? {
        guard let text = body as? String else { return nil }
        return try? JSON.parse(Data(text.utf8))
    }
}

/// A message handler that does not keep its target alive (WKUserContentController
/// retains handlers strongly).
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}

/// A live, animated 3D robot head — the web app's own, doing what its `mood` says. Costs
/// a web view, so it is for the one or two bots on screen that matter (a conversation's
/// welcome, a bot's details); lists use `BotAvatar`.
///
/// With `interactive`, a tap pokes it: it flinches and looks at you, as on the web.
/// `act` plays a feeling ("joy", "sad", …) over whatever it is doing; a new `actCount`
/// plays the same one again. The bundled picture shows until the page is ready, and
/// stays where WebGL is unavailable.
struct Bot3D: View {
    var botId: String
    var appearance: JSON
    var mood: String
    var size: CGFloat
    /// `head` drops the antenna stem and shadow so the head fills the view.
    var framing = "full"
    var interactive = false
    var act: String?
    var actCount = 0
    /// Turns the head as the phone turns (the call), straight to the page each frame.
    var turn: HeadTurn?

    @State private var ready = false
    @State private var webgl = true
    @State private var pokes = 0

    var body: some View {
        let look = Look.resolve(id: botId, saved: appearance)
        ZStack {
            BundledHead(look: look, size: size * (framing == "head" ? 0.8 : 0.62))
                .opacity(ready && webgl ? 0 : 1)
                .animation(.easeOut(duration: 0.25), value: ready)
            if webgl {
                Bot3DWebView(show: showArg(look), turn: turn, onReady: { gl in
                    ready = true
                    webgl = gl
                })
            }
        }
        .frame(width: size, height: size)
        .contentShape(.rect)
        .onTapGesture {
            guard interactive else { return }
            Haptic.tap()
            pokes += 1
        }
        .accessibilityElement()
        .accessibilityLabel("Agent’s face")
        .accessibilityAddTraits(interactive ? .isButton : [])
    }

    private func showArg(_ look: Json) -> JSON {
        [
            "appearance": .object(look), "seed": .string(botId), "mood": .string(mood), "framing": .string(framing),
            "poke": JSON(pokes), "act": act.map { ["expr": .string($0), "n": JSON(actCount)] } ?? .null,
        ]
    }
}

private struct Bot3DWebView: UIViewRepresentable {
    var show: JSON
    var turn: HeadTurn?
    var onReady: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = context.coordinator
        c.onReady = onReady
        c.show = show
        let web = Bot3DPage.makeWebView(handler: c)
        c.web = web
        turn?.web = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.onReady = onReady
        turn?.web = web
        if c.show != show {
            c.show = show
            if c.ready { Bot3DPage.call(web, "show", show) }
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var web: WKWebView?
        var show: JSON = .null
        var ready = false
        var onReady: ((Bool) -> Void)?

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = Bot3DPage.decode(message.body), m["type"].string == "ready" else { return }
            ready = true
            if let web { Bot3DPage.call(web, "show", show) }
            let gl = m["webgl"].bool
            // Give the first frame a moment to draw before the picture underneath fades.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.onReady?(gl) }
        }
    }
}

/// A head drawn by the renderer ahead of time and shipped with the app: what shows before
/// a bot's own picture is ready, so a list never starts on flat drawings.
struct BundledHead: View {
    var look: Json
    var size: CGFloat

    var body: some View {
        if let image = UIImage(named: Look.bundledHead(look)) {
            Image(uiImage: image).resizable().interpolation(.medium).scaledToFit().frame(width: size, height: size)
        } else {
            FlatFace(look: look, size: size * 0.86)
        }
    }
}

/// A flat robot head in the bot's colours, where no picture is available: the outline,
/// knob ears, a dark screen and two block eyes in the screen's colour.
struct FlatFace: View {
    var look: Json
    var size: CGFloat

    var body: some View {
        let shape = look["shape"]?.string ?? "rectangle"
        let body = Color(hex: look["body"]?.string ?? "")
        let trim = Color(hex: look["trim"]?.string ?? "", fallback: Color(hex: "#93a6c8"))
        let led = Color(hex: look["screen"]?.string ?? "", fallback: Color(hex: "#e8f2ff"))
        let (w, h): (CGFloat, CGFloat) = switch shape {
        case "rectangle": (size * 0.84, size * 0.64)
        case "pill": (size * 0.86, size * 0.5)
        case "tablet": (size * 0.58, size * 0.78)
        default: (size * 0.72, size * 0.72)
        }
        let ear = RoundedRectangle(cornerRadius: size * 0.04).fill(trim).frame(width: size * 0.08, height: size * 0.16)
        let eye = RoundedRectangle(cornerRadius: size * 0.015).fill(led).frame(width: size * 0.07, height: size * 0.1)
            .shadow(color: led.opacity(0.7), radius: size * 0.025)
        HStack(spacing: 0) {
            ear
            ZStack {
                HeadShape(shape: shape, radius: size * 0.16).fill(body)
                HeadShape(shape: shape, radius: size * 0.08).fill(Color(red: 0.067, green: 0.07, blue: 0.08))
                    .frame(width: w * 0.72, height: h * 0.68)
                HStack(spacing: size * 0.08) { eye; eye }
            }
            .frame(width: w, height: h)
            ear
        }
        .frame(width: size, height: size)
    }
}

private struct HeadShape: Shape {
    var shape: String
    var radius: CGFloat

    func path(in r: CGRect) -> Path {
        switch shape {
        case "circle": return Circle().path(in: r)
        case "pill": return Capsule().path(in: r)
        case "hexagon": return polygon(6, rotation: .pi / 6, in: r)
        case "octagon": return polygon(8, rotation: .pi / 8, in: r)
        case "pentagon": return polygon(5, rotation: -.pi / 2, in: r)
        case "shield": return polygon(5, rotation: .pi / 2, in: r)
        case "diamond": return polygon(4, rotation: -.pi / 2, in: r)
        default: return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r)
        }
    }

    private func polygon(_ sides: Int, rotation: CGFloat, in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), rad = min(r.width, r.height) / 2
        for i in 0..<sides {
            let a = rotation + CGFloat(i) * 2 * .pi / CGFloat(sides)
            let pt = CGPoint(x: c.x + rad * cos(a), y: c.y + rad * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// The way into a live head's page for its turn, many times a second, without going
/// through SwiftUI: the page eases the head there on a spring of its own.
final class HeadTurn {
    weak var web: WKWebView?

    /// The phone's turn, in radians about the screen's x (nod), y (turn) and z (tilt),
    /// and its spin now, in radians a second about the same axes.
    func send(x: Double, y: Double, z: Double, rx: Double = 0, ry: Double = 0, rz: Double = 0) {
        web?.evaluateJavaScript(String(format: "window.orgbots && window.orgbots.tilt({x:%.4f,y:%.4f,z:%.4f,rx:%.3f,ry:%.3f,rz:%.3f})",
                                       x, y, z, rx, ry, rz), completionHandler: nil)
    }

    /// The phone was shaken, 0…1 by how hard: the head gets a headache.
    func shake(_ strength: Double) {
        web?.evaluateJavaScript(String(format: "window.orgbots && window.orgbots.shake({strength:%.3f})", strength), completionHandler: nil)
    }
}
