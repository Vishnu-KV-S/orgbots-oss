import Foundation

/// A bot's robot head and mood, as `ui/features/bots/avatar/appearance.ts` and `mood.ts`
/// define them. The web view draws the head itself; this port exists for the flat face,
/// the bundled pictures and the snapshot cache key, so it gives the same answer bit for
/// bit as the web.
enum Look {
    static let shapes = ["rectangle", "square", "circle", "hexagon", "pill", "tablet", "octagon", "pentagon", "shield", "diamond"]
    static let bodyColors = ["#2b49a3", "#c8372d", "#e2762a", "#e0ad1f", "#2f8f58", "#1f8189", "#6a45b8", "#d9558f", "#3a3d44", "#e6e6ea"]
    static let trimColors = ["#93a6c8", "#c4c9d2", "#c9a45c", "#c27a52", "#2a2c31"]
    static let screenColors = ["#e8f2ff", "#7fe7ff", "#7dff9a", "#ffc46b", "#ff8fd0"]

    /// The web app's starting looks, in order.
    static let presets: [(name: String, look: Json)] = [
        ("Orbit", ["shape": "circle", "body": "#e2762a", "trim": "#c4c9d2", "screen": "#e8f2ff"]),
        ("Cubey", ["shape": "square", "body": "#d9558f", "trim": "#93a6c8", "screen": "#e8f2ff"]),
        ("Sprout", ["shape": "hexagon", "body": "#2f8f58", "trim": "#c9a45c", "screen": "#7dff9a"]),
        ("Beacon", ["shape": "rectangle", "body": "#3a3d44", "trim": "#2a2c31", "screen": "#7fe7ff"]),
        ("Telly", ["shape": "rectangle", "body": "#2b49a3", "trim": "#93a6c8", "screen": "#e8f2ff"]),
    ]

    /// FNV-1a over UTF-16 code units, as `hash()` on the web.
    static func hash(_ text: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for unit in text.utf16 { h = (h ^ UInt32(unit)) &* 16_777_619 }
        return h
    }

    /// mulberry32, as `rng()` on the web.
    static func rng(_ seed: UInt32) -> () -> Double {
        var a = seed
        return {
            a = a &+ 0x6D2B_79F5
            var t = a
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296
        }
    }

    static func random(_ seed: String) -> Json {
        let r = rng(hash(seed))
        func pick(_ list: [String]) -> String { list[Int((r() * Double(list.count)).rounded(.down))] }
        let shape = pick(shapes), body = pick(bodyColors), trim = pick(trimColors), screen = pick(screenColors)
        return ["shape": .string(shape), "body": .string(body), "trim": .string(trim), "screen": .string(screen)]
    }

    /// The 3D bodies bots had before robot heads, and the head each one became.
    private static let legacyShapes = ["orb": "circle", "cube": "square", "capsule": "rectangle", "pod": "hexagon", "tv": "rectangle"]

    private static func isHex(_ s: String) -> Bool { s.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil }

    /// Only the fields a head understands; a look saved before robot heads keeps its
    /// outline, and its glow becomes the screen — as `heads()` on the web.
    private static func heads(_ saved: JSON) -> Json {
        var out: Json = [:]
        let shape = saved["shape"].string
        if shapes.contains(shape) { out["shape"] = .string(shape) } else if let l = legacyShapes[shape] { out["shape"] = .string(l) }
        for key in ["body", "trim", "screen"] where isHex(saved[key].string) { out[key] = saved[key] }
        if out["screen"] == nil, isHex(saved["glow"].string) { out["screen"] = saved["glow"] }
        return out
    }

    /// What to draw for a bot: what it saved, filled in from its id where it saved nothing.
    static func resolve(id: String, saved: JSON) -> Json {
        let base = random(id)
        if saved.object.isEmpty { return base }
        return base.merging(heads(saved)) { $1 }
    }

    // MARK: moods

    /// What the bot is doing; each is drawn as one of the robot head's states.
    private static let actionMood = [
        "navigate": "browsing", "scroll": "browsing", "back": "browsing", "forward": "browsing", "reload": "browsing",
        "observe": "browsing", "hover": "browsing", "wait": "thinking", "click": "clicking", "select": "clicking",
        "press": "clicking", "type": "typing", "remember": "remembering", "create_bot": "creating",
        "ask_bot": "delegating", "bot_answer": "happy",
    ]
    private static let happyFor: TimeInterval = 12
    private static let asleepAfter: TimeInterval = 6 * 3600

    /// For a list row, from the summary the bot list carries.
    static func mood(of bot: Bot, now: Date = .now) -> String {
        let last = bot.lastMessage
        if bot.working { return "thinking" }
        if last?.role == "approval" || bot.needsAttention { return "waiting" }
        if last?.role == "error" { return "error" }
        if let last, last.role == "bot", now.timeIntervalSince(last.createdAt) < happyFor { return "happy" }
        if bot.hidden || now.timeIntervalSince(bot.lastActive) > asleepAfter { return "sleeping" }
        return "idle"
    }

    /// For an open conversation, from the transcript, which says exactly what it is doing.
    static func mood(of messages: [BotMessage], working: Bool, waiting: Int, now: Date = .now) -> String {
        if waiting > 0 { return "waiting" }
        let last = messages.last
        if working {
            guard let last, last.role != "user" else { return "thinking" }
            if last.role == "activity" {
                if last.ok == false { return "error" }
                return actionMood[last.actionType] ?? "thinking"
            }
            return "thinking"
        }
        guard let last else { return "idle" }
        if last.role == "error" { return "error" }
        if last.role == "system" && last.content.range(of: "stop", options: .caseInsensitive) != nil { return "stopped" }
        if last.role == "system" && last.payload["controller"].string == "human" { return "waiting" }
        if last.role == "bot" {
            if last.payload["kind"].string == "ask_user" { return "waiting" }
            if now.timeIntervalSince(last.createdAt) < happyFor { return "happy" }
        }
        if now.timeIntervalSince(last.createdAt) > asleepAfter { return "sleeping" }
        return "idle"
    }

    /// The picture shipped with the app for this look: a preset's own head where the look
    /// is one (and the blank Assistant's), otherwise one of the same shape in the nearest
    /// shell colour. A resource name in `Resources/BotHeads`.
    static func bundledHead(_ look: Json) -> String {
        func same(_ other: Json) -> Bool { ["shape", "body", "trim", "screen"].allSatisfy { (look[$0]?.string ?? "").lowercased() == (other[$0]?.string ?? "").lowercased() } }
        for (name, preset) in presets where same(preset) { return name.lowercased() }
        if same(random("assistant")) { return "assistant" }
        let shape = shapes.contains(look["shape"]?.string ?? "") ? look["shape"]!.string : "rectangle"
        let body = rgb(look["body"]?.string ?? "#2b49a3")
        func gap(_ hex: String) -> Double {
            let c = rgb(hex)
            return pow(c.0 - body.0, 2) + pow(c.1 - body.1, 2) + pow(c.2 - body.2, 2)
        }
        let nearest = bodyColors.min { gap($0) < gap($1) }!
        return "shape-\(shape)-\(nearest.dropFirst())"
    }

    static func rgb(_ hex: String) -> (Double, Double, Double) {
        let v = UInt32(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0x2B49A3
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}
