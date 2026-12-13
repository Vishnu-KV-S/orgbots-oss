import Foundation

/// Words and schedule arithmetic the routine screens share, as `routines.dart` has them.
enum RoutineText {
    static let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static let sources = ["github": "GitHub", "slack": "Slack", "webhook": "Webhook"]

    /// Where each sender's address goes, as the web says it.
    static let pasteInto = [
        "github": "the repository’s Webhooks settings",
        "slack": "your Slack app’s Event Subscriptions",
        "webhook": "the sending service",
    ]

    static let runStatus = ["queued": "Queued", "started": "Ran", "refused": "Refused", "skipped": "Skipped", "missed": "Missed"]

    /// The phone's time zone as the server names zones (`Asia/Colombo`); nil where the
    /// phone won't say (then routines go in UTC).
    static var phoneZone: String? {
        let id = TimeZone.current.identifier
        return id.isEmpty ? nil : id
    }

    /// A moment in the phone's own time: "Today 08:00", "Tomorrow 08:00", "Mon 8 Dec 08:00".
    static func at(_ when: Date) -> String {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: when)
        let clock = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        let diff = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: when)).day ?? 0
        if diff == 0 { return "Today \(clock)" }
        if diff == 1 { return "Tomorrow \(clock)" }
        if diff == -1 { return "Yesterday \(clock)" }
        let weekday = days[((c.weekday ?? 1) - 1) % 7].prefix(3)
        return "\(weekday) \(c.day ?? 1) \(months[(c.month ?? 1) - 1]) \(clock)"
    }

    /// When it runs. A schedule says its zone unless that is the phone's own.
    static func trigger(_ r: Routine) -> String {
        if r.kind == "event" { return "On \(sources[r.source ?? ""] ?? "an event") events" }
        let when = r.schedule.isEmpty ? (r.cron ?? "") : r.schedule
        return when + (!r.timezone.isEmpty && r.timezone != phoneZone ? " \(r.timezone)" : "")
    }

    /// `a mod b`, never negative, as Dart's `%`.
    private static func mod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

    /// The cron for a time picked `offsetMinutes` ahead of the zone the routine is saved
    /// in. That is zero when it is saved in the phone's own zone (or, when editing, its
    /// own). Where the phone can't name its zone it is saved in UTC, shifted by the
    /// phone's offset — moving the day too when the shift crosses midnight.
    static func scheduleCron(_ every: RoutineEvery, hour: Int, minute: Int, weekday: Int, offsetMinutes: Int = 0) -> String {
        if every == .hour { return "\(mod(minute - offsetMinutes, 60)) * * * *" }
        let utc = hour * 60 + minute - offsetMinutes
        let shift = Int((Double(utc) / 1440).rounded(.down))
        let minutes = mod(utc, 1440)
        let at = "\(minutes % 60) \(minutes / 60)"
        switch every {
        case .weekdays: return "\(at) * * \(shift == -1 ? "0-4" : shift == 1 ? "2-6" : "1-5")"
        case .week: return "\(at) * * \(mod(weekday + shift, 7))"
        default: return "\(at) * * *"
        }
    }

    /// A cron the editor's choices can make, read back; nil for any other (kept as is).
    static func parseCron(_ cron: String?) -> (every: RoutineEvery, hour: Int, minute: Int, weekday: Int)? {
        let parts = (cron ?? "").split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[2] == "*", parts[3] == "*" else { return nil }
        let (m, h, d) = (parts[0], parts[1], parts[4])
        func digits(_ s: String) -> Bool { (1...2).contains(s.count) && s.allSatisfy(\.isRoutineDigit) }
        guard digits(m), let minute = Int(m), minute <= 59 else { return nil }
        guard h == "*" || digits(h) else { return nil }
        guard d == "*" || d == "1-5" || (d.count == 1 && ("0"..."6").contains(d)) else { return nil }
        if h == "*" { return d == "*" ? (.hour, 0, minute, 1) : nil }
        guard let hour = Int(h), hour <= 23 else { return nil }
        switch d {
        case "*": return (.day, hour, minute, 1)
        case "1-5": return (.weekdays, hour, minute, 1)
        default: return (.week, hour, minute, Int(d) ?? 1)
        }
    }
}

/// How often a routine runs; each makes one shape of cron.
enum RoutineEvery: String, CaseIterable, Identifiable {
    case day, weekdays, week, hour
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: "Every day"
        case .weekdays: "Weekdays"
        case .week: "Every week"
        case .hour: "Every hour"
        }
    }
}

private extension Character {
    var isRoutineDigit: Bool { ("0"..."9").contains(self) }
}
