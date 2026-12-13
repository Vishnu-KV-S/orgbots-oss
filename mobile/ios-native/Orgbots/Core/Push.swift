import Foundation
import Observation
import UIKit
import UserNotifications
#if canImport(FirebaseMessaging)
import FirebaseCore
import FirebaseMessaging
#endif

/// "Your bot replied", "needs your approval": the notifications the browser app gets by
/// Web Push, on the phone through Firebase Cloud Messaging.
///
/// Two things have to be set up, both outside the app's code, so that a fork never ships
/// someone else's Firebase project: this build knows its Firebase project, and the
/// server has that project's service account (`RUNTIME_FCM_CREDENTIALS`). Without
/// either, `state` says which, and Settings explains it.
///
/// The build learns its project from four build settings, read through Info.plist:
/// `FIREBASE_PROJECT_ID`, `FIREBASE_SENDER_ID`, `FIREBASE_API_KEY` and
/// `FIREBASE_IOS_APP_ID` (see `Config/Firebase.example.xcconfig`).
enum PushState { case unsupported, serverOff, denied, off, on }

@Observable
final class Push {
    static let shared = Push()

    var state: PushState = .unsupported
    var error: String?

    @ObservationIgnored private weak var session: Session?
    /// The FCM registration token the server has for this phone, while on.
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var started = false
    /// A notification tapped before anyone was signed in (a cold launch): opened once
    /// the session starts.
    @ObservationIgnored private var pendingBot: String?
    @ObservationIgnored private var apnsToken: Data?
    @ObservationIgnored private var apnsWaiters: [CheckedContinuation<Data, Error>] = []
    #if canImport(FirebaseMessaging)
    @ObservationIgnored private let messagingDelegate = PushMessagingDelegate()
    #endif

    private static let enabledKey = "orgbots.push"

    /// The Firebase project this build was given, from its Info.plist; nil when any of
    /// the four ids is missing.
    struct FirebaseConfig {
        var project, sender, apiKey, appId: String
    }

    static let config: FirebaseConfig? = {
        func read(_ key: String) -> String {
            let v = (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespaces)
            // An unset build setting can arrive verbatim, `$(FIREBASE_…)`.
            return v.hasPrefix("$(") ? "" : v
        }
        let c = FirebaseConfig(project: read("FirebaseProjectID"), sender: read("FirebaseSenderID"),
                               apiKey: read("FirebaseAPIKey"), appId: read("FirebaseIOSAppID"))
        return [c.project, c.sender, c.apiKey, c.appId].contains(where: \.isEmpty) ? nil : c
    }()

    /// Whether this build was given a Firebase project (and has Firebase in it).
    static var built: Bool {
        #if canImport(FirebaseMessaging)
        return config != nil
        #else
        return false
        #endif
    }

    private static var platform: String { "ios" }
    private static var device: String { UIDevice.current.model }

    /// Announcements and offers: promotional broadcasts reach this phone only when the
    /// person turned this on here (App Review 4.5.4). Off unless they do — and kept per
    /// signed-in person, so someone else signing in on this phone never inherits a yes.
    static func promotionsKey(_ session: Session) -> String { "orgbots.promotions.\(session.me?.id ?? "")" }
    static func promotions(_ session: Session) -> Bool {
        session.me != nil && UserDefaults.standard.bool(forKey: promotionsKey(session))
    }

    /// How much reaches this phone, kept per signed-in person: `all`, `waiting` (replies
    /// ring only when you're waiting on that agent; the default) or `needed`.
    static func levelKey(_ session: Session) -> String { "orgbots.level.\(session.me?.id ?? "")" }
    static func level(_ session: Session) -> String {
        UserDefaults.standard.string(forKey: levelKey(session)) ?? "waiting"
    }

    func setLevel(_ level: String, session: Session) async throws {
        guard let token else { throw APIError(message: "Turn notifications on first", status: 0) }
        try await session.api.setLevel(device: token, level: level)
        UserDefaults.standard.set(level, forKey: Self.levelKey(session))
    }

    func setPromotions(_ on: Bool, session: Session) async throws {
        guard let token else { throw APIError(message: "Turn notifications on first", status: 0) }
        try await session.api.setPromotions(device: token, on: on)
        UserDefaults.standard.set(on, forKey: Self.promotionsKey(session))
    }

    /// Once signed in: find out what is possible, and register again if the person
    /// turned notifications on before.
    func start(session: Session) async {
        self.session = session
        // The agents' faces, for the Live Activities and notifications to show.
        Task {
            async let all = try? await session.api.listBots(level: "all")
            async let main = try? await session.api.listBots(level: "main")
            LiveActivities.keepFaces((await all ?? []) + (await main ?? []))
        }
        if let bot = pendingBot {
            pendingBot = nil
            session.openBotRequest = bot
        }
        guard Self.built else { return set(.unsupported) }
        #if canImport(FirebaseMessaging)
        if !started, let config = Self.config {
            if FirebaseApp.app() == nil {
                let options = FirebaseOptions(googleAppID: config.appId, gcmSenderID: config.sender)
                options.apiKey = config.apiKey
                options.projectID = config.project
                FirebaseApp.configure(options: options)
            }
            messagingDelegate.onToken = { [weak self] fresh in self?.tokenRefreshed(fresh) }
            Messaging.messaging().delegate = messagingDelegate
            started = true
        }
        do {
            if try await !session.api.nativePushAvailable() { return set(.serverOff) }
            if Keychain.get(Self.enabledKey) == "on" {
                await enable(session: session)
            } else {
                set(.off)
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            set(.off)
        }
        #endif
    }

    func enable(session: Session) async {
        self.session = session
        error = nil
        #if canImport(FirebaseMessaging)
        guard Self.built, started else { return set(.unsupported) }
        do {
            let center = UNUserNotificationCenter.current()
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            if !granted { return set(.denied) }
            UIApplication.shared.registerForRemoteNotifications()
            let apns = try await waitForAPNs()
            Messaging.messaging().apnsToken = apns
            let fresh = try await Messaging.messaging().token()
            if fresh.isEmpty { throw APIError(message: "The phone gave no notification token", status: 0) }
            try await session.api.registerDevice(token: fresh, platform: Self.platform, device: Self.device)
            token = fresh
            Keychain.set("on", for: Self.enabledKey)
            set(.on)
            // Urgent notes can now come as Live Activities on this phone.
            LiveActivities.start(api: session.api, device: fresh)
            // The person's choice on offers goes with this registration (a new token
            // starts opted out on the server).
            if Self.promotions(session) { try? await session.api.setPromotions(device: fresh, on: true) }
            try? await session.api.setLevel(device: fresh, level: Self.level(session))
        } catch {
            self.error = error.localizedDescription
            set(.off)
        }
        #else
        set(.unsupported)
        #endif
    }

    /// Off for this phone: the server forgets the token. Also on sign-out, so a phone
    /// handed to someone else stops hearing about the old account's bots. `remember`
    /// keeps it off the next time someone signs in.
    func disable(session: Session, remember: Bool) async {
        let old = token
        token = nil
        LiveActivities.stop()
        if let old {
            // Firebase drops it anyway once the token is deleted below.
            try? await session.api.unregisterDevice(token: old)
        }
        #if canImport(FirebaseMessaging)
        if Self.built && started { try? await Messaging.messaging().deleteToken() }
        #endif
        if remember { Keychain.delete(Self.enabledKey) }
        if state == .on { set(.off) }
    }

    /// Asks the server to send this person a notification now.
    func test(session: Session) async throws { try await session.api.testPush() }

    /// The notification's `url` is the web app's, `/?bot=<id>`.
    static func botOf(_ data: [AnyHashable: Any]) -> String? {
        guard let url = data["url"] as? String,
              let id = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "bot" })?.value,
              !id.isEmpty
        else { return nil }
        return id
    }

    private func set(_ next: PushState) { state = next }

    // MARK: from the app delegate

    func receivedAPNs(_ deviceToken: Data) {
        apnsToken = deviceToken
        #if canImport(FirebaseMessaging)
        if started { Messaging.messaging().apnsToken = deviceToken }
        #endif
        let waiting = apnsWaiters
        apnsWaiters = []
        waiting.forEach { $0.resume(returning: deviceToken) }
    }

    func failedAPNs(_ failure: Error) {
        let waiting = apnsWaiters
        apnsWaiters = []
        waiting.forEach { $0.resume(throwing: failure) }
    }

    /// A tapped notification: open its bot, now or once someone is signed in.
    func opened(_ data: [AnyHashable: Any]) {
        guard let bot = Self.botOf(data) else { return }
        if let session, session.status == .ready { session.openBotRequest = bot } else { pendingBot = bot }
    }

    /// A notification that arrives while the app is open: a line at the foot of the
    /// screen, with Open when it is about a bot.
    func arrived(title: String, body: String, data: [AnyHashable: Any]) {
        guard let session else { return }
        let bot = (data["bot_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.botOf(data)
        let pending = (data["url"] as? String).flatMap { URLComponents(string: $0)?.queryItems }?
            .first(where: { $0.name == "pending" })?.value
        let name = (data["bot_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title
        session.banner = Banner(botId: bot, name: name, kind: data["kind"] as? String ?? "",
                                body: body.isEmpty && name != title ? title : body, pendingId: pending)
    }

    /// APNs answers registration through the app delegate; wait for it, a while.
    private func waitForAPNs() async throws -> Data {
        if let apnsToken { return apnsToken }
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.failedAPNs(APIError(message: "The phone couldn’t register for notifications (no answer from Apple)", status: 0))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { apnsWaiters.append($0) }
    }

    /// Firebase replaced the token: the new one in, then the old one out, so the phone
    /// is never listed twice.
    private func tokenRefreshed(_ fresh: String) {
        guard state == .on, let session, let old = token, old != fresh else { return }
        token = fresh
        Task {
            try? await session.api.registerDevice(token: fresh, platform: Self.platform, device: Self.device)
            try? await session.api.unregisterDevice(token: old)
        }
    }
}

#if canImport(FirebaseMessaging)
/// Firebase's token callbacks, handed to `Push`.
final class PushMessagingDelegate: NSObject, MessagingDelegate {
    var onToken: ((String) -> Void)?

    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken else { return }
        Task { @MainActor in self.onToken?(fcmToken) }
    }
}
#endif

/// Notifications land in the app delegate: APNs registration, and the notification
/// centre's delegate, set before launch finishes so a tap that launched the app is heard.
extension AppDelegate: UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        PushActions.register()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Push.shared.receivedAPNs(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Push.shared.failedAPNs(error)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void)
    {
        let content = notification.request.content
        let title = content.title, body = content.body
        let data = PushPayload(content.userInfo)
        Task { @MainActor in
            Push.shared.arrived(title: title, body: body, data: data.value)
        }
        // The app shows it itself; it still goes into Notification Centre.
        completionHandler([.list, .badge])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void)
    {
        let data = PushPayload(response.notification.request.content.userInfo)
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        // Reply, Approve, Deny: done in the background, the app never opened.
        if action != UNNotificationDefaultActionIdentifier && action != PushActions.openAction
            && action != UNNotificationDismissActionIdentifier
        {
            Task {
                await PushActions.handle(action, text: text, data: data.strings)
                completionHandler()
            }
            return
        }
        Task { @MainActor in
            if action != UNNotificationDismissActionIdentifier { Push.shared.opened(data.value) }
            completionHandler()
        }
    }
}

/// A notification's data, carried to the main actor: only its string values, which is
/// all FCM data ever is.
private struct PushPayload: Sendable {
    let strings: [String: String]
    nonisolated init(_ info: [AnyHashable: Any]) {
        var out: [String: String] = [:]
        for (k, v) in info { if let k = k as? String, let v = v as? String { out[k] = v } }
        strings = out
    }
    var value: [AnyHashable: Any] { strings }
}
