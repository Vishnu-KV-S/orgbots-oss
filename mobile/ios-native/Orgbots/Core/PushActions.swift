import UserNotifications
import UIKit

/// What a notification lets the person do without opening the app, by its category
/// (the server names it: `gateway.fcm.APNS_STYLE`):
///
/// - an agent's reply or question: **Reply** in place;
/// - an approval: **Approve** (Face ID or the passcode first, so a phone left unlocked
///   can't spend money) or **Deny**;
/// - anything else: **Open**.
///
/// iOS runs an action in the background, with no screen: it signs in from what the phone
/// saved (`Session.savedAPI`) and says how it went in a quiet notification of its own.
enum PushActions {
    static let reply = "ORGBOTS_REPLY", approval = "ORGBOTS_APPROVAL", open = "ORGBOTS_OPEN"
    static let replyAction = "REPLY", approveAction = "APPROVE", denyAction = "DENY", openAction = "OPEN"

    static func register() {
        let openIt = UNNotificationAction(identifier: openAction, title: "Open", options: [.foreground],
                                          icon: UNNotificationActionIcon(systemImageName: "arrow.up.forward.app"))
        let answer = UNTextInputNotificationAction(
            identifier: replyAction, title: "Reply", options: [],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let approve = UNNotificationAction(identifier: approveAction, title: "Approve", options: [.authenticationRequired],
                                           icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        let deny = UNNotificationAction(identifier: denyAction, title: "Deny", options: [.destructive],
                                        icon: UNNotificationActionIcon(systemImageName: "xmark.circle"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: reply, actions: [answer, openIt], intentIdentifiers: [],
                                   options: [.allowAnnouncement]),
            UNNotificationCategory(identifier: approval, actions: [approve, deny, openIt], intentIdentifiers: [],
                                   options: [.allowAnnouncement]),
            UNNotificationCategory(identifier: open, actions: [openIt], intentIdentifiers: [], options: []),
        ])
    }

    /// A button pressed on a notification. Returns when the server has it (iOS gives the
    /// app about half a minute).
    static func handle(_ action: String, text: String?, data: [String: String]) async {
        guard let api = Session.savedAPI() else {
            return await confirm("Open Orgbots to sign in again", body: "You were signed out, so that wasn’t sent.")
        }
        let link = data["url"].flatMap { URLComponents(string: $0)?.queryItems } ?? []
        let bot = data["bot_id"] ?? link.first { $0.name == "bot" }?.value ?? ""
        guard !bot.isEmpty else { return }
        do {
            switch action {
            case replyAction:
                let said = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !said.isEmpty else { return }
                let sent = try await api.sendMessage(bot, text: said, attachments: [])
                if !sent.admitted { await confirm("Not sent", body: sent.refusalReason ?? "The agent can’t take that right now.") }
            case approveAction, denyAction:
                guard let pending = link.first(where: { $0.name == "pending" })?.value else { return }
                _ = try await api.decide(bot, pendingId: pending, decision: action == approveAction ? "once" : "deny")
                await LiveActivities.finish(botId: bot, purpose: "needs_you",
                                            note: action == approveAction ? "Approved" : "Denied")
                await confirm(action == approveAction ? "Approved" : "Denied",
                              body: action == approveAction ? "It’s carrying on." : "It won’t do that.", quiet: true)
            default:
                break
            }
        } catch {
            await confirm("That didn’t go through", body: error.localizedDescription)
        }
    }

    /// A short notification of the outcome; `quiet` ones make no sound.
    private static func confirm(_ title: String, body: String, quiet: Bool = false) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.interruptionLevel = quiet ? .passive : .active
        if !quiet { content.sound = .default }
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "orgbots-action-\(UUID().uuidString)", content: content, trigger: nil))
    }
}
