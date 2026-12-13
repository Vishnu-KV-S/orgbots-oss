import Intents
import UIKit
import UserNotifications

/// Puts the agent on its notifications as a person is on a message: its face and name,
/// grouped as a conversation with it (iOS's communication notifications). What it is
/// about stays as a subtitle ("Needs your approval"). Anything unexpected, and the note
/// shows as it came — this never holds one back.
final class NotificationService: UNNotificationServiceExtension {
    private var deliver: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        deliver = contentHandler
        original = request.content
        let info = request.content.userInfo
        guard let botId = info["bot_id"] as? String, !botId.isEmpty,
              let name = info["bot_name"] as? String, !name.isEmpty,
              let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else { return contentHandler(request.content) }

        content.subtitle = Self.subtitle(info["kind"] as? String ?? "")
        let face = SharedSpace.faceURL(botId).flatMap { try? Data(contentsOf: $0) }.map { INImage(imageData: $0) }
        let agent = INPerson(
            personHandle: INPersonHandle(value: botId, type: .unknown), nameComponents: nil,
            displayName: name, image: face, contactIdentifier: nil, customIdentifier: botId)
        let message = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: content.body,
            speakableGroupName: nil, conversationIdentifier: botId, serviceName: nil,
            sender: agent, attachments: nil)
        if let face { message.setImage(face, forParameterNamed: \.sender) }
        let interaction = INInteraction(intent: message, response: nil)
        interaction.direction = .incoming
        interaction.donate { _ in
            let shown = (try? content.updating(from: message)) ?? content
            contentHandler(shown)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let deliver, let original { deliver(original) }
    }

    /// What the note is about, under the agent's name.
    private static func subtitle(_ kind: String) -> String {
        switch kind {
        case "approval": "Needs your approval"
        case "sign_in": "Needs you to sign in"
        case "question": "Has a question"
        case "event": "Calendar"
        case "task": "Task update"
        default: ""
        }
    }
}
