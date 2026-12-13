import ActivityKit
import AppIntents
import Foundation

/// The app's Live Activity: an agent that waits on the person (`needs_you`: an approval,
/// a sign-in, a question) or a task they are watching (`working`), on the Lock Screen and
/// in the Dynamic Island. The server starts, updates and ends a `needs_you` one by push
/// (`runtime.runtime.notifier`, which names this type and these fields); the app starts
/// a `working` one itself. Field names are the server's JSON.
nonisolated struct NeedsYouAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// approval | sign_in | question | working | done
        var kind: String
        var title: String
        var body: String
        /// The approval's card, so Approve and Deny work in place.
        var pendingId: String?
        /// Since when it waits (or works): the clock counts from here.
        var since: Date
        /// How many other agents wait on the person besides this one.
        var more: Int
        /// The agent shown now: the phone has one Needs you card, which moves from agent
        /// to agent (the attributes name only the first). Nil: the attributes' agent.
        var botId: String?
        var botName: String?
    }

    var botId: String
    var botName: String
    /// needs_you | working
    var purpose: String = "needs_you"
}

// MARK: buttons

/// Approve the card from the Live Activity. Face ID (or the passcode) first, so a phone
/// left unlocked on a desk can't spend money.
nonisolated struct ApproveNeedsYouIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Approve"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Agent") var botId: String
    @Parameter(title: "Card") var pendingId: String

    init() {}
    init(botId: String, pendingId: String) {
        self.botId = botId
        self.pendingId = pendingId
    }

    func perform() async throws -> some IntentResult {
        #if ORGBOTS_APP
        try await NeedsYouActions.decide(botId: botId, pendingId: pendingId, approve: true)
        #endif
        return .result()
    }
}

/// Deny the card from the Live Activity: refusing needs no Face ID.
nonisolated struct DenyNeedsYouIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Deny"
    @Parameter(title: "Agent") var botId: String
    @Parameter(title: "Card") var pendingId: String

    init() {}
    init(botId: String, pendingId: String) {
        self.botId = botId
        self.pendingId = pendingId
    }

    func perform() async throws -> some IntentResult {
        #if ORGBOTS_APP
        try await NeedsYouActions.decide(botId: botId, pendingId: pendingId, approve: false)
        #endif
        return .result()
    }
}

/// Stop the task a `working` activity shows.
nonisolated struct StopAgentIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop"
    @Parameter(title: "Agent") var botId: String

    init() {}
    init(botId: String) { self.botId = botId }

    func perform() async throws -> some IntentResult {
        #if ORGBOTS_APP
        try await NeedsYouActions.stop(botId: botId)
        #endif
        return .result()
    }
}
