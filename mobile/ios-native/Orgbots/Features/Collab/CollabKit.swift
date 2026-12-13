import SwiftUI

/// Small pieces shared by the screens about agents working together: an agent's face in
/// its own colour, the line "Chief → Writer", and the quiet pill buttons the Inbox and the
/// chat use — the same language as the in-app banner, so a card looks the same wherever
/// it is answered.

/// An agent's face in a circle of its colour, as the banner and the Live Activity draw it.
struct AgentFace: View {
    var botId: String?
    var name: String
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Circle().fill(BannerHost.tint(botId).opacity(0.9))
            if let botId, let image = SharedSpace.face(botId) {
                Image(uiImage: image).resizable().scaledToFit().padding(2)
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

/// A small action: filled in the agent's colour for the one that moves things on,
/// quiet for the rest.
struct CollabPill: View {
    var title: String
    var primary = false
    var tint: Color = Palette.accent
    var action: () async -> Void

    var body: some View {
        AsyncButton(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(primary ? Color.white : Palette.text)
                .padding(.horizontal, 13).frame(height: 32)
                .background(primary ? AnyShapeStyle(tint) : AnyShapeStyle(Palette.raised), in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// "Chief → Writer": who asked whom, the asker quiet and the one doing it plain.
struct PairLine: View {
    var from: String
    var to: String
    var body: some View {
        HStack(spacing: 5) {
            Text(from).foregroundStyle(Palette.textDim)
            Icon(.arrowForward, size: 13).foregroundStyle(Palette.textFaint)
            Text(to).foregroundStyle(Palette.text)
        }
        .font(.system(size: 15, weight: .semibold))
        .lineLimit(1)
    }
}

/// How long ago, short: "now", "4 m", "2 h", "3 d".
func shortAgo(_ date: Date) -> String {
    let s = max(0, Date.now.timeIntervalSince(date))
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60)) m" }
    if s < 86400 { return "\(Int(s / 3600)) h" }
    return "\(Int(s / 86400)) d"
}

// MARK: in a chat

/// The person's message waits for a turn the bot is doing for another agent: said
/// plainly over the composer, with the one way to jump the queue.
struct QueuedBanner: View {
    var botName: String
    var workingFor: String?
    var interrupt: () async -> Void

    var body: some View {
        HStack(spacing: 10) {
            Icon(.hourglassEmpty, size: 17).foregroundStyle(Palette.textDim)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(botName) is finishing a task for \(workingFor ?? "another agent")")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(2)
                Text("Your message is next.").font(.system(size: 13)).foregroundStyle(Palette.textDim)
            }
            Spacer(minLength: 0)
            CollabPill(title: "Answer me now") { await interrupt() }
                .accessibilityLabel("Stop it and answer me")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
    }
}

/// A card the bot asked for in another conversation — while working for another agent —
/// answered from here, with a line saying whose work it is.
struct ElsewhereCard: View {
    var card: PendingCard
    var botId: String
    var botName: String
    var decide: (_ approve: Bool) async -> Void
    var open: (() -> Void)?

    var body: some View {
        let tint = BannerHost.tint(botId)
        let approval = card.kind == "approval"
        HStack(spacing: 10) {
            AgentFace(botId: botId, name: botName, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(approval ? "Needs your OK" : "Needs you to sign in")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.text)
                Text(card.origin ?? "From another conversation")
                    .font(.system(size: 12.5)).foregroundStyle(Palette.textDim).lineLimit(1)
            }
            Spacer(minLength: 0)
            if approval {
                AsyncButton { await decide(false) } label: {
                    Icon(.close, size: 15).foregroundStyle(Palette.text)
                        .frame(width: 32, height: 32).background(Palette.raised, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Deny")
                CollabPill(title: "Approve", primary: true, tint: tint) { await decide(true) }
            } else if let open {
                CollabPill(title: "Sign in") { open() }
            }
        }
        .padding(.leading, 8).padding(.trailing, 8).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Continue or Retry under a message that ended a turn: one press instead of typing.
struct ResumeButton: View {
    @Environment(Session.self) private var session
    var botId: String
    var message: BotMessage
    var onDone: () -> Void
    @State private var done = false

    var body: some View {
        let resume = message.payload["resume"]
        if resume.isObject, message.payload["resolved"].isNull, !done {
            let kind = resume["kind"].string
            CollabPill(title: kind == "budget" || kind == "blocked" ? "Continue" : "Retry") {
                await attempt(session, "Couldn’t carry on") {
                    try await session.api.resume(botId, messageId: message.id)
                    Haptic.success()
                    done = true
                    onDone()
                }
            }
        }
    }
}
