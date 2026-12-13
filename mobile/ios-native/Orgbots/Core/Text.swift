import Foundation

/// One action, the way a person would say it. Mirrors `ui/features/bots/lib/text.tsx`.
func describeAction(_ action: JSON) -> String {
    func s(_ k: String) -> String { action[k].string }
    let label = s("element_label")
    let target = !label.isEmpty ? "“\(label)”" : (!action["element"].isNull ? "[\(action["element"].display)]" : "")
    switch s("type") {
    case "navigate": return "Open \(s("url"))"
    case "click": return "Click \(target)"
    case "type":
        let text = action["secret"].bool ? "••••••" : "“\(s("text"))”"
        return "Type \(text) into \(target)\(action["submit"].bool ? " and press Enter" : "")"
    case "press": return "Press \(s("key"))"
    case "select": return "Choose “\(s("option"))” in \(target)"
    case "scroll": return "Scroll \(s("direction").isEmpty ? "down" : s("direction"))"
    case "hover": return "Hover over \(target)"
    case "back": return "Go back"
    case "forward": return "Go forward"
    case "reload": return "Reload the page"
    case "wait": return "Wait \(action["seconds"].isNull ? "1" : action["seconds"].display)s"
    case "upload": return "Upload a file"
    case "copy":
        if !s("text").isEmpty { return "Copy “\(s("text"))”" }
        if !s("find").isEmpty { return "Copy the text around “\(s("find"))”" }
        return !action["element"].isNull ? "Copy \(target)" : "Copy the selection"
    case "paste": return "Paste into \(target)"
    case "download": return !action["element"].isNull ? "Download \(target)" : "Download \(s("url"))"
    case "point", "desktop_click":
        return "Click “\(s("aim"))” on the screen\(s("text").isEmpty ? "" : ", type “\(s("text"))”")\(s("key").isEmpty ? "" : ", press \(s("key"))")"
    case "attach": return "Attach files"
    case "remember": return s("bot").isEmpty ? "Save to memory" : "Teach \(s("bot"))"
    case "forget": return "Forget a memory"
    case "recall": return "Recall “\(s("text"))”"
    case "update_brief": return s("bot").isEmpty ? "Update own brief" : "Update \(s("bot"))’s brief"
    case "create_bot": return "Create helper “\(s("bot"))”"
    case "ask_bot": return "Ask \(s("bot").isEmpty ? "helper" : s("bot")): \(s("text"))"
    case "bot_answer": return "\(s("bot").isEmpty ? "Helper" : s("bot")) answered"
    case "observe": return "Look at the page"
    case "plan": return "Plan"
    case "request": return "Your request, as I read it"
    case "look": return "Look at the screen: “\(s("text"))”"
    case "sign_in": return "Sign in to \(s("host").isEmpty ? "the site" : s("host"))"
    case "list_files": return s("text").isEmpty ? "Look in the team files" : "Search team files for “\(s("text"))”"
    case "read_file": return "Read \(s("path"))"
    case "write_file": return "Write \(s("path"))"
    case "append_file": return "Add to \(s("path"))"
    case "edit_file": return "Edit \(s("path"))"
    case "move_file": return "Move \(s("path")) to \(s("to"))"
    case "copy_file": return "Copy \(s("path")) to \(s("to"))"
    case "delete_file": return "Delete \(s("path"))"
    case "use_connector": return "Use \(s("text").isEmpty ? "a connected app" : s("text"))"
    case "review":
        let v = s("verdict")
        return "Auto Review: \(v == "allow" ? "allowed" : v == "deny" ? "refused" : "asked you") — \(s("text"))"
    case "run_command": return "Run a command: \(s("text"))"
    case "save_skill": return "Save skill /\(s("name"))"
    case "use_skill": return "Use skill /\(s("name"))"
    case "save_routine": return "Save routine “\(s("name"))”"
    case "delete_routine": return "Delete routine “\(s("name"))”"
    case "check_back":
        let n = Int(action["in_minutes"].double.rounded())
        if n < 90 { return "Check back in \(n) minute\(n == 1 ? "" : "s")" }
        let h = Int((Double(n) / 60).rounded())
        return "Check back in \(h) hour\(h == 1 ? "" : "s")"
    case "cancel_check": return "Stop checking back"
    case "create_project": return "Create project “\(s("project"))”"
    case "update_project": return "Update project “\(s("project"))”"
    case "add_to_project": return "Move \(s("bot")) into “\(s("project"))”"
    case "delete_project": return "Delete project “\(s("project"))”"
    case "stop_bot": return s("bot") == "everyone" ? "Stop every agent" : "Stop \(s("bot"))"
    case "delete_bot": return "Delete agent \(s("bot"))"
    case "assign_role": return "Make \(s("bot")) the \(s("role").isEmpty ? "project" : s("role"))"
    case "create_task": return "Add task “\(s("title"))”"
    case "update_task": return "Update task #\(action["number"].display)\(s("status").isEmpty ? "" : " → \(s("status"))")"
    case "calculate": return "Calculate \(s("text"))"
    case "list_sheets": return "Look at the sheets"
    case "read_sheet": return "Read sheet “\(s("sheet"))”"
    case "write_sheet": return "\(action["created"].bool ? "Make" : "Write to") sheet “\(s("sheet"))”"
    case "list_events": return "Look at the calendar"
    case "create_event": return "Add event “\(s("title"))”\(s("when").isEmpty ? "" : " · \(s("when"))")"
    case "update_event": return "Change event “\(s("title"))”"
    case "cancel_event": return "Cancel \(s("occurrence").isEmpty ? "event" : "one") “\(s("title"))”"
    default: return s("type")
    }
}

/// SF Symbols for each kind of step.
let actionSymbols: [String: String] = [
    "navigate": "globe", "click": "cursorarrow.click", "type": "keyboard", "press": "return",
    "select": "chevron.up.chevron.down", "scroll": "arrow.up.arrow.down", "hover": "cursorarrow",
    "back": "arrow.left", "forward": "arrow.right", "reload": "arrow.clockwise", "wait": "pause.circle",
    "upload": "square.and.arrow.up", "copy": "doc.on.doc", "paste": "doc.on.clipboard", "download": "arrow.down.circle",
    "point": "cursorarrow.click", "desktop_click": "cursorarrow.click", "attach": "paperclip",
    "remember": "bookmark", "forget": "bookmark.slash", "recall": "book", "update_brief": "list.clipboard",
    "create_bot": "person.badge.plus", "ask_bot": "bubble.left.and.bubble.right", "bot_answer": "bubble.left",
    "observe": "viewfinder", "plan": "list.bullet", "request": "checklist", "look": "eye", "sign_in": "key",
    "list_files": "folder", "read_file": "doc.text", "write_file": "doc.badge.plus", "append_file": "text.badge.plus",
    "edit_file": "square.and.pencil", "move_file": "folder.badge.gearshape", "copy_file": "doc.on.doc",
    "delete_file": "trash", "review": "checkmark.shield", "use_connector": "square.grid.2x2", "run_command": "terminal",
    "save_skill": "square.stack.3d.up", "use_skill": "square.stack.3d.up", "save_routine": "clock", "delete_routine": "clock",
    "check_back": "clock.arrow.circlepath", "cancel_check": "alarm.waves.left.and.right", "create_project": "folder.badge.plus",
    "update_project": "folder", "add_to_project": "folder.badge.gearshape", "delete_project": "trash", "delete_bot": "trash", "stop_bot": "stop.circle",
    "assign_role": "person.text.rectangle", "create_task": "list.clipboard", "update_task": "checklist.checked",
    "calculate": "function", "list_sheets": "tablecells", "read_sheet": "tablecells", "write_sheet": "tablecells",
    "list_events": "calendar", "create_event": "calendar.badge.plus", "update_event": "calendar", "cancel_event": "calendar.badge.minus",
]

/// A step with no icon of its own: plain work, not a flourish.
let stepSymbol = "waveform.path.ecg"

func timeAgo(_ when: Date, now: Date = .now) -> String {
    let seconds = Int(now.timeIntervalSince(when))
    if seconds < 45 { return "now" }
    if seconds < 3600 { return "\(Int((Double(seconds) / 60).rounded()))m" }
    if seconds < 86400 { return "\(Int((Double(seconds) / 3600).rounded()))h" }
    return "\(Int((Double(seconds) / 86400).rounded()))d"
}

/// A one-line preview of a message for a list.
func preview(_ content: String) -> String {
    content.replacingOccurrences(of: "\\*\\*|`", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

/// Starters on an empty conversation, in the spirit of the web app's `/` prompts.
let starters: [(title: String, prompt: String)] = [
    ("Research a topic", "Research the following and report the 5 most useful sources, with links: "),
    ("Compare options", "Compare these options and recommend one, with the trade-offs: "),
    ("Summarize a page", "Open this page and summarize the key points in a short list: "),
    ("Progress report", "Where are you up to? Give me a short progress report."),
]

/// Starters for the main bot, which answers from every project and bot.
let mainStarters: [(title: String, prompt: String)] = [
    ("What needs me?", "Which of my agents are waiting on me, and for what?"),
    ("Catch me up", "Catch me up: what has every project done since yesterday?"),
    ("Find a file", "Find the file where "),
    ("Plan my day", "Look across my projects and plan what I should do today."),
]

/// `https://www.example.com/a/b?x=1#y` → `example.com/a/b…`: an address the way a person
/// reads it, without the query string that makes sign-in links run to a screenful.
func shortURL(_ url: String, max: Int = 60) -> String {
    guard let u = URLComponents(string: url), let rawHost = u.host, !rawHost.isEmpty else {
        return url.count > max ? String(url.prefix(max - 1)) + "…" : url
    }
    let host = rawHost.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    var path = u.path == "/" ? "" : u.path
    if path.hasSuffix("/") { path.removeLast() }
    let more = (u.query != nil || u.fragment != nil) ? "…" : ""
    let whole = host + path
    if whole.count + more.count <= max { return whole + more }
    let last = u.path.split(separator: "/").last.map(String.init) ?? ""
    return "\(host)/…/\(last.count > 30 ? String(last.prefix(29)) + "…" : last)\(more)"
}

/// `1.2 MB`
func byteCount(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
