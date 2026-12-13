import Foundation

/// An agent being described but not made yet: the chat with the assistant and what it has
/// drafted so far. Kept on the phone, so closing the sheet (or the app) loses nothing.
struct AgentDraft: Codable, Identifiable, Hashable {
    struct Line: Codable, Hashable {
        var user: Bool
        var text: String
    }

    var id: String
    /// Whose it is (the signed-in person's id), so another account on this phone never
    /// sees it. Missing on a draft saved before it was recorded.
    var owner: String?
    /// Where it will be made: a main agent, or one in a project.
    var level: String
    var projectId: String?
    var updated: Date
    var name, label, description, mission: String
    /// The drafted brief and head, as JSON text.
    var brief: String?
    var look: String?
    var chat: [Line]
    var ready: Bool

    /// What to call it in a list: its drafted name, else the first thing said.
    var title: String {
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return chat.first { $0.user }?.text ?? "Untitled agent"
    }
}

/// The drafts, newest first, in one small file in the app's own storage.
@MainActor
enum AgentDrafts {
    /// How many are kept: the oldest go past this.
    static let keep = 12

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("agent-drafts.json")
    }

    static func all() -> [AgentDraft] {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([AgentDraft].self, from: data) else { return [] }
        return list.sorted { $0.updated > $1.updated }
    }

    /// This person's drafts for making an agent at this level (and in this project).
    static func `for`(level: String, projectId: String?, owner: String) -> [AgentDraft] {
        all().filter { $0.level == level && $0.projectId == projectId && ($0.owner ?? owner) == owner }
    }

    static func save(_ draft: AgentDraft) {
        var list = all().filter { $0.id != draft.id }
        list.insert(draft, at: 0)
        write(Array(list.prefix(keep)))
    }

    static func remove(_ id: String) {
        write(all().filter { $0.id != id })
    }

    private static func write(_ list: [AgentDraft]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
    }
}
