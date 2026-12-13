import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security
import SwiftUI
import WebKit

/// Which server this phone uses, and who is signed in to it.
///
/// The app talks to one server, `Session.serverURL`. `status` picks the first screen: a
/// server with members and no session → sign in; otherwise the app. The session token
/// lives in the keychain.
enum Status: Equatable { case loading, signedOut, ready, offline }

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
    var title: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
}

@Observable
final class Session {
    /// The Orgbots server this app is for.
    /// A development build may point elsewhere (`ORGBOTS_SERVER` at build time, for a
    /// server on the developer's own network); every other build uses the real one.
    static let serverURL: String = {
        let built = (Bundle.main.object(forInfoDictionaryKey: "OrgbotsServer") as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        return built.isEmpty ? "https://app.tenextor.com" : built
    }()

    let api = API()
    var status: Status = .loading
    var mode = "none"
    /// The sign-ins this server offers besides links and email: `google`, `github`.
    var providers: [String] = []
    var me: Me?
    var error: String?

    /// The main agent the Chat tab talks to, remembered across restarts; nil for the
    /// person's first.
    private(set) var mainAgent: String?

    /// Light, dark, or as the phone is: chosen in Settings.
    var theme: ThemeChoice = .system {
        didSet { Keychain.set(theme.rawValue, for: Keys.theme) }
    }

    /// Set by a tapped notification (or a deep link): the bot whose conversation to open.
    var openBotRequest: String?

    /// An admin's sign-in link (`orgbots://signin?link=…`, or pasted), for the sign-in page.
    var signInLink: String?

    /// A short line at the foot of the screen.
    var toast: Toast?
    /// A notification that came while the app is open (`BannerHost`).
    var banner: Banner?

    private enum Keys {
        static let server = "orgbots.server", session = "orgbots.session", theme = "orgbots.theme", main = "orgbots.main"
    }

    var server: String { api.server }

    /// A signed-in API from what this phone saved, for work done with no screen: a
    /// notification's Reply or Approve, which iOS runs in the background. Nil when
    /// signed out.
    static func savedAPI() -> API? {
        guard let cookie = Keychain.get(Keys.session) else { return nil }
        let api = API()
        api.server = serverURL
        api.session = cookie
        return api
    }

    init() {
        api.onUnauthorized = { [weak self] in
            guard let self, self.status != .signedOut else { return }
            self.me = nil
            self.set(.signedOut)
            Task { await Push.shared.disable(session: self, remember: false) }
        }
    }

    func say(_ text: String, action: Toast.Action? = nil) { toast = Toast(text: text, action: action) }

    func setMainAgent(_ id: String?) {
        mainAgent = id
        if let id { Keychain.set(id, for: Keys.main) } else { Keychain.delete(Keys.main) }
    }

    private func set(_ next: Status) {
        let became = next == .ready && status != .ready
        withAnimation(.smooth) { status = next }
        if became { Task { await Push.shared.start(session: self) } }
    }

    func load() async {
        theme = ThemeChoice(rawValue: Keychain.get(Keys.theme) ?? "") ?? .system
        mainAgent = Keychain.get(Keys.main)
        // A server typed into an earlier build is forgotten: there is one server now.
        if let saved = Keychain.get(Keys.server), saved != Self.serverURL {
            Keychain.delete(Keys.server)
            Keychain.delete(Keys.session)
            setMainAgent(nil)
        }
        api.server = Self.serverURL
        api.session = Keychain.get(Keys.session)
        await refresh()
    }

    /// Ask the server again who we are: after signing in, or to retry when offline.
    @discardableResult
    func refresh() async -> Status {
        var next: Status
        do {
            let who = try await api.authMe()
            mode = who.mode
            me = who.member
            providers = who.providers
            error = nil
            next = who.mode == "members" && who.member == nil ? .signedOut : .ready
        } catch {
            self.error = error.localizedDescription
            next = .offline
        }
        set(next)
        return next
    }

    /// The sign-in page let us in: take its session cookie from the web view's store and
    /// check it with the server. The store hands cookies over asynchronously, so this
    /// tries a few times before giving up.
    func adoptWebSession() async -> Bool {
        let host = URL(string: server)?.host ?? ""
        for _ in 0..<6 {
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            if let token = cookies.first(where: { $0.name == sessionCookie && host.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) })?.value,
               !token.isEmpty
            {
                api.session = token
                Keychain.set(token, for: Keys.session)
            }
            if await refresh() != .signedOut { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// Sign in with Google or GitHub, in the system's sign-in browser (Google refuses
    /// embedded web views). The app starts the sign-in with the S256 challenge of a
    /// secret it keeps, and the server sends back an `orgbots://signin?handoff=` link whose
    /// code only that secret redeems. False when the person closed the browser.
    ///
    /// A member who signs in in two steps is asked for their authenticator's code by
    /// `askCode` (given why the last one was refused, or nil) until it is right or they
    /// give up (nil).
    func signIn(with provider: String, askCode: (String?) async -> String?) async throws -> Bool {
        var random = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        let verifier = Data(random).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let start = URL(string: "\(server)/rt/v1/auth/oauth/\(provider)/start?\(API.q(["app_challenge": challenge]))")!
        guard let back = try? await WebAuth.run(start, scheme: "orgbots"),
              let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "handoff" })?.value
        else { return false }
        let handed = try await api.redeemHandoff(code: code, verifier: verifier)
        var token = handed.session
        if token == nil, let waiting = handed.challenge {
            var refused: String?
            for _ in 0..<5 where token == nil {
                guard let typed = await askCode(refused)?.trimmingCharacters(in: .whitespaces), !typed.isEmpty else { return false }
                do {
                    token = try await api.finishSecondStep(challenge: waiting, code: typed)
                } catch let e as APIError {
                    if e.status == 410 { throw e }
                    refused = e.message
                }
            }
        }
        guard let token else { return false }
        api.session = token
        Keychain.set(token, for: Keys.session)
        await shareSessionWithWebViews()
        return await refresh() != .signedOut
    }

    // MARK: native sign-in

    /// What a sign-in link is: an invitation to join, or a sign-in for someone who has.
    struct LinkInfo {
        var kind, email, role, organization: String
        var joining: Bool
    }

    /// The token in a sign-in link as pasted: a whole `…/signin?link=` address, an
    /// `orgbots://signin?link=` one, or the bare token.
    static func linkToken(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let c = URLComponents(string: t), c.scheme != nil {
            return c.queryItems?.first { $0.name == "link" }?.value ?? c.path.split(separator: "/").last.map(String.init)
        }
        return t.contains(" ") ? nil : t
    }

    func linkInfo(_ token: String) async throws -> LinkInfo {
        let j = try await api.get("/auth/links/\(API.enc(token))")
        return LinkInfo(kind: j["kind"].string, email: j["email"].string, role: j["role"].string,
                        organization: j["organization"].string, joining: j["joining"].bool)
    }

    /// Spend a sign-in link. Nil when signed in; otherwise the challenge waiting for the
    /// authenticator app's code (`finishSecondStep`).
    func acceptLink(_ token: String, name: String) async throws -> String? {
        let (j, cookies) = try await api.sendForCookies("POST", "/auth/links/\(API.enc(token))", body: ["name": .string(name)])
        if j["second_step"].bool {
            guard let challenge = cookies["aor_second_step"] else { throw APIError(message: "The server asked for a code but gave no sign-in to finish", status: 0) }
            return challenge
        }
        guard let token = cookies[sessionCookie] else { throw APIError(message: "The server let you in but sent no session", status: 0) }
        try await adopt(token)
        return nil
    }

    /// The authenticator app's code (or a recovery code) for a sign-in waiting on it.
    func finishSecondStep(challenge: String, code: String) async throws {
        try await adopt(try await api.finishSecondStep(challenge: challenge, code: code))
    }

    /// Single sign-on: where to send the browser for this work email, and the cookie the
    /// server bound the sign-in to (the sign-in page must carry it).
    func startSSO(email: String) async throws -> (url: URL, cookie: HTTPCookie?) {
        let (j, cookies) = try await api.sendForCookies("POST", "/auth/sso/start", body: ["email": .string(email), "return_to": "/"])
        guard let url = URL(string: j["redirect_url"].string) else { throw APIError(message: "The server gave no sign-in page", status: 0) }
        let host = URL(string: server)?.host ?? ""
        let cookie = cookies["aor_signin"].flatMap {
            HTTPCookie(properties: [.name: "aor_signin", .value: $0, .domain: host, .path: "/", .secure: server.hasPrefix("https") ? "TRUE" : "FALSE"])
        }
        return (url, cookie)
    }

    private func adopt(_ token: String) async throws {
        api.session = token
        Keychain.set(token, for: Keys.session)
        await shareSessionWithWebViews()
        if await refresh() == .signedOut { throw APIError(message: "That sign-in didn’t take. Try again.", status: 0) }
    }

    /// Put the session into the web views' cookie store, for pages that need it.
    func shareSessionWithWebViews() async {
        guard let token = api.session, let host = URL(string: server)?.host else { return }
        if let cookie = HTTPCookie(properties: [.name: sessionCookie, .value: token, .domain: host, .path: "/"]) {
            await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
        }
    }

    func signOut() async {
        await Push.shared.disable(session: self, remember: false)
        try? await api.signOut()
        await forgetSession()
        set(mode == "members" ? .signedOut : .ready)
    }

    private func forgetSession() async {
        me = nil
        api.session = nil
        Keychain.delete(Keys.session)
        setMainAgent(nil)
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records)
    }
}

struct Toast: Identifiable, Equatable {
    struct Action: Equatable {
        var label: String
        var run: () -> Void
        static func == (a: Action, b: Action) -> Bool { a.label == b.label }
    }

    let id = UUID()
    var text: String
    var action: Action?
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// The OS keychain, for the server, the session and the phone's own choices.
enum Keychain {
    private static let service = "dev.orgbots.app"

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for key: String) {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }
}

/// The system's sign-in browser (`ASWebAuthenticationSession`), awaited.
@MainActor
enum WebAuth {
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    private static let anchor = Anchor()
    private static var current: ASWebAuthenticationSession?

    /// Opens `url` and returns the `scheme://` link the page ends on; throws when the
    /// person closes it.
    static func run(_ url: URL, scheme: String, ephemeral: Bool = false) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { back, error in
                current = nil
                if let back { continuation.resume(returning: back) } else { continuation.resume(throwing: error ?? CancellationError()) }
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = ephemeral
            current = session
            session.start()
        }
    }
}
