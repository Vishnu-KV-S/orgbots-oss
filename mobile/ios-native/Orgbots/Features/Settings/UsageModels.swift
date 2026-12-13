import Foundation

/// Tokens and spend for some slice of the usage ledger (`/v1/usage`): the input read
/// fresh, the output written, prompt tokens served from or written to the provider's
/// cache, and what it cost.
struct UsageTotals: Hashable {
    var calls = 0
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var cacheWriteTokens = 0
    var totalTokens = 0
    var costCents = 0
    /// Share of prompt tokens served from the provider's cache, 0...1.
    var cacheHitRate = 0.0

    init() {}
    init(_ j: JSON) {
        calls = j["calls"].int
        inputTokens = j["input_tokens"].int
        outputTokens = j["output_tokens"].int
        cacheReadTokens = j["cache_read_tokens"].int
        cacheWriteTokens = j["cache_write_tokens"].int
        totalTokens = j["total_tokens"].int
        costCents = j["cost_cents"].int
        cacheHitRate = j["cache_hit_rate"].double
    }
}

struct UsageDay: Hashable, Identifiable {
    var day: String
    var totals: UsageTotals
    var id: String { day }
    var date: Date {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f.date(from: day) ?? .now
    }
    init(_ j: JSON) { day = j["day"].string; totals = UsageTotals(j) }
}

struct UsageRow: Hashable, Identifiable {
    /// A bot's id, a model's `provider/model`, an activity's call site, or an actor's name.
    var id: String
    var title: String
    var subtitle: String
    var totals: UsageTotals
}

struct UsageSummary {
    var days: Int
    /// "organization" for an admin, "mine" for anyone else.
    var scope: String
    var totals: UsageTotals
    var bots: [UsageRow]
    var other: [UsageRow]
    var daily: [UsageDay]
    var models: [UsageRow]

    init(_ j: JSON) {
        days = j["days"].int
        scope = j["scope"].string
        totals = UsageTotals(j["totals"])
        bots = j["bots"].array.map { b in
            UsageRow(id: b["bot_id"].string, title: b["name"].string, subtitle: b["label"].string, totals: UsageTotals(b))
        }
        other = j["other"].array.map { o in
            UsageRow(id: o["actor"].string, title: o["actor"].string, subtitle: "", totals: UsageTotals(o))
        }
        daily = j["daily"].array.map(UsageDay.init)
        models = j["models"].array.map(usageModelRow)
    }
}

struct BotUsage {
    var name: String
    var totals: UsageTotals
    var daily: [UsageDay]
    var models: [UsageRow]
    var activities: [UsageRow]

    init(_ j: JSON) {
        name = j["name"].string
        totals = UsageTotals(j["totals"])
        daily = j["daily"].array.map(UsageDay.init)
        models = j["models"].array.map(usageModelRow)
        activities = j["activities"].array.map { a in
            let site = a["call_site"].string
            return UsageRow(id: "\(site)|\(a["work_class"].string)", title: usageActivityLabel(site), subtitle: "", totals: UsageTotals(a))
        }
    }
}

private func usageModelRow(_ m: JSON) -> UsageRow {
    UsageRow(id: "\(m["provider"].string)/\(m["model"].string)", title: m["model"].string, subtitle: m["provider"].string, totals: UsageTotals(m))
}

/// What a call site spent its tokens on, in words (the web app's `activityLabel`).
func usageActivityLabel(_ site: String) -> String {
    let known: [String: String] = [
        "bot_agent.step": "Working (each step)",
        "bot_agent.review": "Reviewing its own actions",
        "bot_agent.look": "Looking at images",
        "bot_agent.look_file": "Looking at files",
        "bot_agent.glance": "Reading the screen",
        "bot_agent.point": "Pointing on screen",
        "bot_agent.web_search": "Web search",
        "bot_agent.memory_review": "Tidying memory",
        "bot_agent.habits": "Learning habits",
        "summarize.session": "Summarizing chats",
        "memory.extract": "Remembering",
        "memory.promotion.review": "Reviewing memories",
        "memory.mem0.fusion": "Merging memories",
        "api.projects.draft": "Drafting a project",
        "api.drafts.agent": "Drafting an agent",
        "embedding": "Embeddings",
    ]
    if let label = known[site] { return label }
    return site.hasPrefix("memory.") ? "Memory" : site
}

/// 1234 → "1.2K", 3_400_000 → "3.4M".
func usageTokens(_ n: Int) -> String {
    func trim(_ x: Double) -> String {
        x >= 100 ? String(format: "%.0f", x) : String(format: "%.1f", x).replacingOccurrences(of: ".0", with: "")
    }
    switch n {
    case ..<1_000: return "\(n)"
    case ..<1_000_000: return "\(trim(Double(n) / 1_000))K"
    case ..<1_000_000_000: return "\(trim(Double(n) / 1_000_000))M"
    default: return "\(trim(Double(n) / 1_000_000_000))B"
    }
}

func usageCost(_ cents: Int) -> String { String(format: "$%.2f", Double(cents) / 100) }
