import SwiftUI

@main
struct OrgbotsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session = Session()

    var body: some Scene {
        WindowGroup {
            RootView()
                .background(KeyboardDismisser())
                .environment(session)
                .preferredColorScheme(session.theme.scheme)
                .tint(Palette.text)
                .task { await session.load() }
                .onOpenURL { url in handle(url) }
        }
    }

    /// `orgbots://signin?link=…` (an admin's sign-in link) or `orgbots://bot/<id>`.
    private func handle(_ url: URL) {
        guard url.scheme == "orgbots" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch url.host {
        case "bot": session.openBotRequest = url.pathComponents.dropFirst().first
        case "signin": session.signInLink = items.first { $0.name == "link" }?.value
        default: break
        }
    }
}

/// Notifications land here first; the notifications port extends it.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        true
    }
}

/// Sends the person to whichever first step they are missing: a server, then a session.
/// When the session ends (signed out, or expired mid-conversation), what was open over
/// the app closes with it, so sign-in is what the person sees.
struct RootView: View {
    @Environment(Session.self) private var session

    var body: some View {
        ZStack {
            switch session.status {
            case .loading:
                LoadingState().pageBackground()
            case .signedOut:
                SignInView(link: session.signInLink).transition(.opacity)
            case .ready, .offline:
                Shell().transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.smooth(duration: 0.3), value: session.status)
        .toasts()
    }
}
