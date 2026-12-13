import ActivityKit
import Foundation
import UIKit

/// What the Live Activity's buttons do, in the app's process (iOS runs a Live Activity's
/// intent here, in the background): decide the card or stop the agent with the saved
/// sign-in, then show the activity done at once rather than waiting for the server's end.
enum NeedsYouActions {
    static func decide(botId: String, pendingId: String, approve: Bool) async throws {
        do {
            guard let api = Session.savedAPI() else { throw APIError(message: "Open Orgbots to sign in again", status: 401) }
            _ = try await api.decide(botId, pendingId: pendingId, decision: approve ? "once" : "deny")
        } catch let error as APIError where error.status == 409 {
            // Answered already — on the web, say. Nothing is wrong: the card is just late.
            await LiveActivities.finish(botId: botId, purpose: "needs_you", note: "Already answered")
            return
        } catch {
            // Said on the activity itself: a button that silently does nothing reads as broken.
            await LiveActivities.trouble(botId: botId, purpose: "needs_you",
                                         note: "Couldn’t \(approve ? "approve" : "deny") here. Open Orgbots to answer.")
            throw error
        }
        await LiveActivities.finish(botId: botId, purpose: "needs_you", note: approve ? "Approved" : "Denied")
    }

    static func stop(botId: String) async throws {
        guard let api = Session.savedAPI() else { throw APIError(message: "Open Orgbots to sign in again", status: 401) }
        try await api.stopBot(botId)
        await LiveActivities.finish(botId: botId, purpose: "working", note: "Stopped")
    }
}

/// The app's side of Live Activities: tells the server this phone's push-to-start token
/// (so an urgent note can start one with the app closed) and each running activity's
/// token (so the server can update and end it), and starts the `working` one for a
/// long task the person is watching, when they asked for that in Settings.
@MainActor
enum LiveActivities {
    /// Settings: show a long task on the Lock Screen while the app is away. Off unless
    /// the person turns it on.
    static let workingKey = "orgbots.liveWorking"
    static var showsWork: Bool {
        get { UserDefaults.standard.bool(forKey: workingKey) }
        set { UserDefaults.standard.set(newValue, forKey: workingKey) }
    }

    private static var watching: [Task<Void, Never>] = []
    private static var seen: Set<String> = []

    /// Once notifications are on (`Push`), with the phone's Firebase token.
    static func start(api: API, device token: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, watching.isEmpty else { return }
        watching.append(Task {
            for await data in Activity<NeedsYouAttributes>.pushToStartTokenUpdates {
                try? await api.liveTokens(device: token, startToken: hex(data))
            }
        })
        watching.append(Task {
            for await activity in Activity<NeedsYouAttributes>.activityUpdates { watch(activity, api: api, device: token) }
        })
        for activity in Activity<NeedsYouAttributes>.activities { watch(activity, api: api, device: token) }
    }

    static func stop() {
        watching.forEach { $0.cancel() }
        watching = []
        seen = []
    }

    private static func watch(_ activity: Activity<NeedsYouAttributes>, api: API, device token: String) {
        guard !seen.contains(activity.id) else { return }
        seen.insert(activity.id)
        let attributes = activity.attributes
        if attributes.purpose == "needs_you" {
            // One card per agent: "Needs you" takes the place of its "Working".
            Task { await end(botId: attributes.botId, purpose: "working") }
            // And one Needs you card on the phone. The server keeps the token of the
            // newest only, so an older one left standing could never be ended — it
            // would sit there after its approval was given on the web.
            Task { await keepOnlyNeedsYou(activity.id) }
        }
        watching.append(Task {
            for await data in activity.pushTokenUpdates {
                try? await api.liveTokens(device: token, botId: attributes.botId, purpose: attributes.purpose,
                                          activityToken: hex(data))
            }
        })
    }

    /// A message just went to an agent and the app is going away while it works: show
    /// the task on the Lock Screen until its turn ends (the server ends it).
    static func showWork(botId: String, botName: String) {
        guard showsWork, ActivityAuthorizationInfo().areActivitiesEnabled,
              !Activity<NeedsYouAttributes>.activities.contains(where: { $0.attributes.botId == botId })
        else { return }
        let state = NeedsYouAttributes.ContentState(kind: "working", title: "\(botName) is working", body: "",
                                                    pendingId: nil, since: .now, more: 0)
        _ = try? Activity.request(
            attributes: NeedsYouAttributes(botId: botId, botName: botName, purpose: "working"),
            content: ActivityContent(state: state, staleDate: .now.addingTimeInterval(3 * 3600)),
            pushType: .token)
    }

    /// The agent an activity shows now: a Needs you card moves from agent to agent.
    private static func shows(_ activity: Activity<NeedsYouAttributes>) -> String {
        activity.content.state.botId ?? activity.attributes.botId
    }

    private static func matching(_ botId: String, _ purpose: String?) -> [Activity<NeedsYouAttributes>] {
        Activity<NeedsYouAttributes>.activities.filter {
            shows($0) == botId && (purpose == nil || $0.attributes.purpose == purpose)
        }
    }

    /// Show this agent's activity done (after a button, or back in the app with nothing
    /// left to wait for), gone from the Lock Screen shortly. A Needs you card with more
    /// agents waiting stays, saying so, for the server to move it to the next.
    static func finish(botId: String, purpose: String? = nil, note: String) async {
        for activity in matching(botId, purpose) {
            let more = activity.content.state.more
            var done = NeedsYouAttributes.ContentState(kind: "done", title: note, body: "", pendingId: nil,
                                                       since: .now, more: 0)
            done.botId = activity.content.state.botId
            done.botName = activity.content.state.botName
            if activity.attributes.purpose == "needs_you", more > 0 {
                done.title = "\(note) · next up"
                await activity.update(ActivityContent(state: done, staleDate: .now.addingTimeInterval(60)))
            } else {
                await activity.end(ActivityContent(state: done, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(4)))
            }
        }
    }

    /// Take this agent's activity away at once.
    static func end(botId: String, purpose: String) async {
        for activity in matching(botId, purpose) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// A button that couldn't do its job says so on the activity, which stays.
    static func trouble(botId: String, purpose: String, note: String) async {
        for activity in matching(botId, purpose) {
            var state = activity.content.state
            state.body = note
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Every Needs you card but this one goes.
    private static func keepOnlyNeedsYou(_ keep: String) async {
        for activity in Activity<NeedsYouAttributes>.activities
        where activity.attributes.purpose == "needs_you" && activity.id != keep {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Back in the app, the Lock Screen agrees with the server: one Needs you card at
    /// most (the newest), and none showing an agent that no longer waits on the person
    /// (answered on the web, say) — the server can only end the card whose token it has.
    static func settle(waiting: Set<String>) async {
        let cards = Activity<NeedsYouAttributes>.activities
            .filter { $0.attributes.purpose == "needs_you" }
            .sorted { $0.content.state.since > $1.content.state.since }
        for (i, activity) in cards.enumerated() {
            // Not one that just came: the list may be older than it.
            let fresh = activity.content.state.since > .now.addingTimeInterval(-60)
            if i > 0 || (!fresh && !waiting.contains(shows(activity))) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Each agent's face where the Live Activity and notifications can read it, small.
    static func keepFaces(_ bots: [Bot]) {
        for bot in bots {
            let look = Look.resolve(id: bot.id, saved: bot.appearance)
            if let body = look["body"]?.string { SharedSpace.saveTint(body, botId: bot.id) }
        }
        for bot in bots where !SharedSpace.hasFace(bot.id) {
            let key = BotSnapshots.key(botId: bot.id, appearance: bot.appearance, mood: "idle")
            if let drawn = BotSnapshots.shared.cached(key) {
                SharedSpace.saveFace(drawn, botId: bot.id)
                continue
            }
            // Now, the robot's built-in picture (the 3D drawing can't run while the app
            // is in the background); its own 3D face replaces it once drawn.
            let look = Look.resolve(id: bot.id, saved: bot.appearance)
            if let plain = UIImage(named: Look.bundledHead(look)) {
                SharedSpace.saveFace(plain, botId: bot.id)
            }
            Task {
                guard let drawn = await BotSnapshots.shared.image(botId: bot.id, appearance: bot.appearance, mood: "idle")
                else { return }
                SharedSpace.saveFace(drawn, botId: bot.id, replace: true)
            }
        }
    }

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
