import SwiftUI

/// A picture of the bot's screen, kept by the run at a moment that mattered. Masked by
/// the server like everything a bot sees. Tap for full screen, pinch to zoom.
struct ScreenshotThumb: View {
    @Environment(Session.self) private var session
    var botId: String
    var screenshotId: String
    @State private var full = false
    @Namespace private var zoom

    var body: some View {
        let url = session.api.screenshotURL(botId: botId, screenshotId: screenshotId)
        TapButton {
            full = true
        } label: {
            Color.clear
                .aspectRatio(viewportWidth / viewportHeight, contentMode: .fit)
                .overlay { CachedImage(url: url, contentMode: .fill) }
                .background(Palette.raised)
                .clipShape(.rect(cornerRadius: Radii.md))
                .overlay(RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.line))
                .matchedTransitionSource(id: screenshotId, in: zoom)
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityLabel("Screenshot of the agent’s screen. Open full size")
        .fullScreenCover(isPresented: $full) {
            ImageViewer(images: [.init(id: screenshotId, url: url, name: "Screenshot.png")])
                .navigationTransition(.zoom(sourceID: screenshotId, in: zoom))
        }
    }
}

/// A card that needs the person (Flutter's `_Card`): raised, lit from above and with a
/// soft shadow while it needs you; flat and quiet once it is decided.
private struct ChatCard<Content: View>: View {
    var live: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radii.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 10) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background {
                shape.fill(LinearGradient(colors: [ChatColors.cardTop(strong: live), live ? Palette.raised : Palette.surface],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(live ? (scheme == .dark ? 0.4 : 0.06) : 0), radius: 9, y: 4)
            }
            .overlay(shape.strokeBorder(ChatColors.cardRim(strong: live), lineWidth: 0.5))
            .opacity(live ? 1 : 0.6)
            .animation(.easeOut(duration: 0.24), value: live)
    }
}

/// "Needs approval", on the accent.
private struct ChatBadge: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .bold)).foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Palette.accent, in: .capsule)
    }
}

/// A step the bot wants to take that needs the person: *Allow once*, *Always allow* or
/// *Deny*, with the real address, element and text.
struct ApprovalCard: View {
    @Environment(Session.self) private var session
    var botId: String
    var message: BotMessage
    var live: Bool
    var onDecided: () -> Void
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        let a = message.action
        func text(_ k: String) -> String? { a[k].string.isEmpty ? nil : a[k].string }
        let title = describeAction(a)
        let url = text("url"), pageURL = text("page_url"), label = text("element_label")
        let typed: String? = a["text"].isNull ? nil : (a["secret"].bool ? "••••••" : text("text"))
        let pageTitle = text("page_title")
        // What the title already says is not repeated; an address is shown as site + path,
        // with the whole of it a tap away on the copy button.
        var rows: [(String, String, String?)] = []
        if let url { rows.append((a["type"].string == "download" ? "File" : "Opens", shortURL(url), url)) }
        if let label, !title.contains(label) { rows.append(("Element", label, nil)) }
        if let typed, !title.contains(typed) { rows.append(("Text", typed, nil)) }
        if let pageURL { rows.append(("On page", pageTitle.map { "\($0)\n\(shortURL(pageURL))" } ?? shortURL(pageURL), pageURL)) }

        return ChatCard(live: live) {
            if live {
                ChatBadge(text: "Needs approval")
            } else {
                Text("DECIDED").font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(Palette.textFaint)
            }
            Text(title).font(.system(size: 16, weight: .semibold)).lineSpacing(3).foregroundStyle(Palette.text)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 0) {
                    Text(row.0).foregroundStyle(Palette.textFaint).frame(width: 66, alignment: .leading)
                    Text(row.1).foregroundStyle(Palette.textDim).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let copy = row.2 {
                        Button {
                            UIPasteboard.general.string = copy
                            UISelectionFeedbackGenerator().selectionChanged()
                            session.say("Address copied")
                        } label: { Icon(.copyRounded, size: 16).foregroundStyle(Palette.textFaint).padding(.leading, 8) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Copy address")
                    }
                }
                .font(.system(size: 13.5))
            }
            if !message.content.isEmpty {
                Rectangle().fill(Palette.line).frame(height: 1)
                Text(message.content).font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(Palette.textDim)
            }
            if !message.screenshotId.isEmpty { ScreenshotThumb(botId: botId, screenshotId: message.screenshotId) }
            if let error { ChatNotice(error) }
            if live {
                ChatPill(label: "Allow once", busy: busy == "once") { answer("once") }
                    .padding(.top, 2)
                // Side by side where both labels fit; stacked on a narrow phone or large
                // text, so "Always allow" is never cut short.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { alwaysButton; denyButton }.frame(minWidth: 300)
                    VStack(spacing: 8) { alwaysButton; denyButton }
                }
            }
        }
        .disabled(busy != nil)
    }

    private var alwaysButton: some View {
        ChatPill(label: "Always allow", kind: .secondary, busy: busy == "always") { answer("always") }
    }

    private var denyButton: some View {
        ChatPill(label: "Deny", kind: .danger, busy: busy == "deny") { answer("deny") }
    }

    private func answer(_ decision: String) {
        busy = decision
        error = nil
        Task {
            do {
                _ = try await session.api.decide(botId, pendingId: message.pendingId, decision: decision)
                decision == "deny" ? Haptic.heavy() : Haptic.medium()
                await LiveActivities.finish(botId: botId, purpose: "needs_you",
                                            note: decision == "deny" ? "Denied" : "Approved")
                onDecided()
            } catch {
                self.error = error.localizedDescription
            }
            busy = nil
        }
    }
}

/// The bot reached a sign-in, sign-up or code page and needs the person. What is typed
/// here goes in one request to the server's vault and from there into the bot's browser
/// — the bot is told the form was filled, never with what. The fields work with the
/// phone's password manager and one-time-code autofill, and are cleared once sent.
struct CredentialCard: View {
    @Environment(Session.self) private var session
    var botId: String
    var botName: String
    var message: BotMessage
    var live: Bool
    var onDone: () -> Void

    @State private var values: [String: String] = [:]
    @State private var save = true
    @State private var busy: String?
    @State private var error: String?
    @FocusState private var focus: String?

    private static let title = ["sign_in": "Sign in to", "sign_up": "Create an account on", "verify": "Verification code for"]
    private static let submit = ["sign_in": "Sign in", "sign_up": "Create account", "verify": "Verify"]
    private static let secret: Set<String> = ["password", "new_password", "confirm_password"]

    var body: some View {
        let m = message
        let fields = m.fields
        let keepable = fields.contains { Self.secret.contains($0.kind) }
        ChatCard(live: live) {
            HStack(spacing: 8) {
                Icon(.lock, size: 17)
                Text("\(Self.title[m.purpose] ?? "Sign in to") \(m.host)").font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(Palette.text)
            if !m.content.isEmpty {
                Text("\(botName): \(m.content)").font(.system(size: 13.5)).lineSpacing(4).foregroundStyle(Palette.textDim)
            }
            if !m.screenshotId.isEmpty { ScreenshotThumb(botId: botId, screenshotId: m.screenshotId) }
            if live && m.retry { ChatNotice("The last attempt didn’t get past this form. The details may be wrong.") }
            if !live {
                Text("Answered").font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
            } else {
                ForEach(m.savedLogins, id: \.id) { saved in
                    Button {
                        Haptic.tap()
                        finish("saved-\(saved.id)") { try await session.api.chooseSavedLogin(botId, requestId: m.credentialRequestId, entryId: saved.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Icon(.keyOutlined, size: 20).foregroundStyle(Palette.text)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use saved login").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                                Text(saved.label).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if busy == "saved-\(saved.id)" {
                                ProgressView().controlSize(.small)
                            } else {
                                Icon(.chevronRight).foregroundStyle(Palette.textFaint)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressScale(scale: 0.98))
                }
                if !m.savedLogins.isEmpty {
                    Text("or enter details").font(.system(size: 13)).foregroundStyle(Palette.textFaint).frame(maxWidth: .infinity)
                }
                ForEach(Array(fields.enumerated()), id: \.element.key) { i, f in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(f.label).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
                        field(f, last: i == fields.count - 1, next: i + 1 < fields.count ? fields[i + 1].key : nil)
                            .font(.system(size: 16)).foregroundStyle(Palette.text)
                            .padding(.horizontal, 16).padding(.vertical, 15)
                            .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
                            .overlay {
                                if focus == f.key { RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.lineStrong, lineWidth: 1.5) }
                            }
                    }
                }
                if keepable {
                    Toggle(isOn: $save) {
                        Text("Save this login so \(botName) can sign in again without asking")
                            .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Palette.textDim)
                    }
                }
                if let error { ChatNotice(error) }
                ChatPill(label: Self.submit[m.purpose] ?? "Sign in", busy: busy == "submit") { submit() }
                ChatPill(label: "Not now", kind: .ghost, busy: busy == "cancel") {
                    finish("cancel") { try await session.api.cancelCredentials(botId, requestId: m.credentialRequestId) }
                }
                Text("Sent to your Orgbots server’s encrypted vault. \(botName) never sees what you type.")
                    .font(.system(size: 11.5)).lineSpacing(3).foregroundStyle(Palette.textFaint)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
        .disabled(busy != nil)
    }

    @ViewBuilder private func field(_ f: CredentialField, last: Bool, next: String?) -> some View {
        let binding = Binding(get: { values[f.key] ?? "" }, set: { values[f.key] = $0 })
        SwiftUI.Group {
            if Self.secret.contains(f.kind) {
                SecureField(f.label, text: binding)
                    .textContentType(f.kind == "password" ? .password : .newPassword)
            } else {
                TextField(f.label, text: binding)
                    .textContentType(contentType(f.kind))
                    .keyboardType(keyboard(f.kind))
                    .textInputAutocapitalization(f.kind == "name" ? .words : .never)
                    .autocorrectionDisabled()
            }
        }
        .focused($focus, equals: f.key)
        .submitLabel(last ? .done : .next)
        .onSubmit { if let next { focus = next } else { submit() } }
    }

    private func contentType(_ kind: String) -> UITextContentType? {
        switch kind {
        case "email": .username
        case "username": .username
        case "phone": .telephoneNumber
        case "otp": .oneTimeCode
        case "name": .name
        default: nil
        }
    }

    private func keyboard(_ kind: String) -> UIKeyboardType {
        switch kind {
        case "email": .emailAddress
        case "phone": .phonePad
        case "otp": .numberPad
        default: .default
        }
    }

    private func submit() {
        let m = message
        let keepable = m.fields.contains { Self.secret.contains($0.kind) }
        let sent = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.key, values[$0.key] ?? "") })
        finish("submit") { try await session.api.submitCredentials(botId, requestId: m.credentialRequestId, values: sent, save: keepable && save) }
    }

    private func finish(_ which: String, _ call: @escaping () async throws -> Void) {
        busy = which
        error = nil
        focus = nil
        Task {
            do {
                try await call()
                values = [:]
                Haptic.success()
                onDone()
            } catch {
                self.error = error.localizedDescription
            }
            busy = nil
        }
    }
}
