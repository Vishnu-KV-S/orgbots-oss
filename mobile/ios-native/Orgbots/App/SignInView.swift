import SwiftUI
import WebKit

/// Signing in, natively. Three ways in, as the web's sign-in page offers them:
/// - **a sign-in link** from an admin (pasted, or opened as `orgbots://signin?link=`):
///   read, then spent — joining asks for the name teammates will see;
/// - **Google or GitHub**, where the server has them: the system's sign-in sheet, handed
///   back to the app (`Session.signIn(with:)`);
/// - **a work email**, for single sign-on: only the organization's own identity
///   provider's page is shown, in a sheet, and the app takes the session from it.
/// A member who signs in in two steps then gives their authenticator's code here.
struct SignInView: View {
    @Environment(Session.self) private var session
    var link: String?

    enum Step: Equatable { case start, link(String), code(String) }

    @State private var step: Step = .start
    @State private var email = ""
    @State private var busy: String?
    @State private var error: String?
    /// The email's domain has no single sign-on: the way in is a link from an admin.
    @State private var noSSO: String?
    @State private var linkSheet = false
    @State private var sso: SSOPage?
    /// An OAuth sign-in waiting for the code: answered by the code step.
    @State private var oauthCode: CheckedContinuation<String?, Never>?
    @FocusState private var emailFocused: Bool

    struct SSOPage: Identifiable { let id = UUID(); var url: URL }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    Bot3D(botId: "assistant", appearance: [:], mood: busy != nil ? "thinking" : (error != nil ? "error" : "happy"), size: 150, interactive: true)
                        .padding(.top, 24)
                    switch step {
                    case .start: start
                    case .link(let token): SignInLinkStep(token: token, onBack: back, onCode: { step = .code($0) })
                    case .code(let challenge): SignInCodeStep(challenge: challenge, oauth: oauthCode != nil, refused: error, onBack: back, onCode: answerOAuthCode)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .animation(.smooth(duration: 0.3), value: step)
                .animation(.smooth, value: error)
            }
            .scrollDismissesKeyboard(.interactively)
            .pageBackground()
        }
        .onAppear { if let link, let token = Session.linkToken(link) { step = .link(token) } }
        .onChange(of: session.signInLink) { _, new in
            if let new, let token = Session.linkToken(new) { step = .link(token) }
        }
        .solidSheet(isPresented: $linkSheet) {
            SignInPasteLink { token in
                linkSheet = false
                step = .link(token)
            }
            .presentationDetents([.medium])
        }
        .solidSheet(item: $sso) { page in
            SSOSheet(url: page.url, server: session.server) { result in
                sso = nil
                switch result {
                case .signedIn:
                    Task {
                        busy = "email"
                        if !(await session.adoptWebSession()) { error = "Signed in, but the app couldn’t keep the session. Try again." }
                        busy = nil
                    }
                case .failed(let reason): error = reason
                case .cancelled: break
                }
            }
        }
    }

    // MARK: the first step

    private var start: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Text("Your AI team, at work").font(.display(38)).multilineTextAlignment(.center)
                Text("Sign in to your workspace with your work account.")
                    .font(.callout).foregroundStyle(Palette.textDim).multilineTextAlignment(.center)
            }
            if !session.providers.isEmpty {
                VStack(spacing: 10) {
                    ForEach(session.providers, id: \.self) { p in
                        Button {
                            Task { await provider(p) }
                        } label: {
                            HStack(spacing: 10) {
                                if busy == p { ProgressView() } else { Image(systemName: p == "github" ? "chevron.left.forwardslash.chevron.right" : "g.circle.fill") }
                                Text("Continue with \(p == "github" ? "GitHub" : "Google")")
                            }
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glass).controlSize(.large)
                    }
                }
                HStack { line; Text("or").font(.footnote).foregroundStyle(Palette.textFaint); line }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Work email").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textDim)
                TextField("name@company.com", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.continue)
                    .focused($emailFocused)
                    .onSubmit { Task { await continueWithEmail() } }
                    .onChange(of: email) { withAnimation(.smooth) { noSSO = nil; error = nil } }
                    .padding(.horizontal, 18).padding(.vertical, 15)
                    .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
                if let error {
                    Label { Text(error) } icon: { Icon(.warningCircle, size: 16) }.font(.footnote).foregroundStyle(Palette.danger)
                        .transition(.opacity)
                }
            }
            if let noSSO {
                SignInNoSSOCard(domain: noSSO, google: session.providers.contains("google")) { linkSheet = true }
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                emailButton
                linkFooter
            }
        }
    }

    private var emailButton: some View {
            Button {
                Task { await continueWithEmail() }
            } label: {
                ZStack {
                    Text("Continue with email").opacity(busy == "email" ? 0 : 1)
                    if busy == "email" { ProgressView() }
                }
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .disabled(!email.contains("@") || busy != nil)
    }

    private var linkFooter: some View {
            VStack(spacing: 10) {
                Text("No single sign-on? An admin can send you a sign-in link from the Team page.")
                    .font(.footnote).foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                Button { linkSheet = true } label: { Label { Text("I have a sign-in link") } icon: { Icon(.link) } }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.glass)
            }
            .padding(.top, 6)
    }

    private var line: some View { Rectangle().fill(Palette.line).frame(height: 1) }

    /// The server's reasons start lower-case, mid-sentence: shown on their own, a capital.
    static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func back() {
        error = nil
        if oauthCode != nil { answerOAuthCode(nil) }
        step = .start
    }

    private func continueWithEmail() async {
        let address = email.trimmingCharacters(in: .whitespaces)
        guard address.contains("@"), busy == nil else { return }
        emailFocused = false
        busy = "email"
        error = nil
        noSSO = nil
        do {
            let (url, cookie) = try await session.startSSO(email: address)
            if let cookie { await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie) }
            sso = SSOPage(url: url)
        } catch let e as APIError where e.status == 422 && e.message.localizedCaseInsensitiveContains("single sign-on") {
            // Not a dead end: say what to do instead of the server's sentence.
            withAnimation(.smooth) { noSSO = address.split(separator: "@").last.map(String.init) ?? address }
            Haptic.tap()
        } catch {
            self.error = Self.sentence(error.localizedDescription)
            Haptic.heavy()
        }
        busy = nil
    }

    private func provider(_ name: String) async {
        busy = name
        error = nil
        do {
            _ = try await session.signIn(with: name) { refused in
                await withCheckedContinuation { c in
                    oauthCode = c
                    error = refused
                    step = .code("")
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
        busy = nil
    }

    private func answerOAuthCode(_ code: String?) {
        oauthCode?.resume(returning: code)
        oauthCode = nil
        if code == nil { step = .start }
    }
}

/// A sign-in link, read: who it is for and which workspace, then spent.
private struct SignInLinkStep: View {
    @Environment(Session.self) private var session
    var token: String
    var onBack: () -> Void
    var onCode: (String) -> Void
    @State private var info: Session.LinkInfo?
    @State private var failed: String?
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?

    private static let roles = ["owner": "an owner", "admin": "an admin", "member": "a member", "viewer": "a viewer"]

    var body: some View {
        VStack(spacing: 20) {
            if let failed {
                Text("This link doesn’t work").font(.display(34)).multilineTextAlignment(.center)
                Text(failed).font(.callout).foregroundStyle(Palette.textDim).multilineTextAlignment(.center)
                Text("Ask whoever sent it for a new one, or sign in another way.")
                    .font(.footnote).foregroundStyle(Palette.textFaint).multilineTextAlignment(.center)
                Button("Sign in another way", action: onBack).buttonStyle(.glass).controlSize(.large)
            } else if let info {
                let org = info.organization.isEmpty ? "your workspace" : info.organization
                VStack(spacing: 8) {
                    Text(info.joining ? "Join \(org)" : "Sign in to \(org)").font(.display(36)).multilineTextAlignment(.center)
                    Text(info.joining ? "You’re invited as \(Self.roles[info.role] ?? info.role)." : "Welcome back.")
                        .font(.callout).foregroundStyle(Palette.textDim)
                }
                HStack(spacing: 12) {
                    InitialAvatar(name: info.email, size: 38)
                    Text(info.email).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                }
                .padding(14)
                .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
                if info.joining {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your name").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textDim)
                        TextField("How teammates will see you", text: $name)
                            .textContentType(.name)
                            .submitLabel(.join)
                            .onSubmit { Task { await accept() } }
                            .padding(.horizontal, 18).padding(.vertical, 15)
                            .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
                        Text("Shown on what you say to shared agents.").font(.caption).foregroundStyle(Palette.textFaint)
                    }
                }
                if let error { Label { Text(error) } icon: { Icon(.warningCircle, size: 16) }.font(.footnote).foregroundStyle(Palette.danger) }
                Button {
                    Task { await accept() }
                } label: {
                    ZStack {
                        Text(info.joining ? "Join" : "Sign in").opacity(busy ? 0 : 1)
                        if busy { ProgressView() }
                    }
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(busy)
                Button("Cancel", action: onBack).foregroundStyle(Palette.textDim)
            } else {
                Text("Checking your link…").font(.display(34))
                ProgressView()
            }
        }
        .task(id: token) {
            do { info = try await session.linkInfo(token) } catch { failed = error.localizedDescription }
        }
    }

    private func accept() async {
        busy = true
        error = nil
        do {
            if let challenge = try await session.acceptLink(token, name: name.trimmingCharacters(in: .whitespaces)) {
                onCode(challenge)
            } else {
                Haptic.success()
            }
        } catch let e as APIError where e.status == 410 {
            failed = e.message
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}

/// The second step: the authenticator app's 6-digit code, or one of the recovery codes.
private struct SignInCodeStep: View {
    @Environment(Session.self) private var session
    var challenge: String
    /// A Google/GitHub sign-in waits on this code (answered through `onCode`).
    var oauth: Bool
    /// Why the last code was refused, for a Google/GitHub sign-in.
    var refused: String?
    var onBack: () -> Void
    var onCode: (String?) -> Void
    @State private var code = ""
    @State private var recovery = false
    @State private var busy = false
    @State private var error: String?
    @State private var expired = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 20) {
            if expired {
                Text("That sign-in timed out").font(.display(34)).multilineTextAlignment(.center)
                Text("Start again from your first step.").font(.callout).foregroundStyle(Palette.textDim)
                Button("Start signing in again", action: onBack).buttonStyle(.glassProminent).controlSize(.large)
            } else {
                VStack(spacing: 8) {
                    Text(recovery ? "Use a recovery code" : "Two‑step sign-in").font(.display(36)).multilineTextAlignment(.center)
                    Text(recovery ? "Enter one of the recovery codes you saved. Each one works once." : "Enter the 6-digit code from your authenticator app.")
                        .font(.callout).foregroundStyle(Palette.textDim).multilineTextAlignment(.center)
                }
                TextField(recovery ? "xxxx-xxxx-xxxx" : "000000", text: $code)
                    .textContentType(.oneTimeCode)
                    .keyboardType(recovery ? .asciiCapable : .numberPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onChange(of: code) { _, new in
                        if !recovery && new.filter(\.isNumber).count == 6 { Task { await submit() } }
                    }
                    .padding(.vertical, 16)
                    .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
                if let shown = error ?? (oauth ? refused : nil) {
                    Label { Text(shown) } icon: { Icon(.warningCircle, size: 16) }.font(.footnote).foregroundStyle(Palette.danger)
                }
                Button {
                    Task { await submit() }
                } label: {
                    ZStack {
                        Text("Sign in").opacity(busy ? 0 : 1)
                        if busy { ProgressView() }
                    }
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                Button(recovery ? "Use the authenticator app instead" : "Lost your phone? Use a recovery code") {
                    recovery.toggle()
                    code = ""
                }
                .font(.footnote).foregroundStyle(Palette.textDim)
                Button("Cancel", action: onBack).font(.footnote).foregroundStyle(Palette.textFaint)
            }
        }
        .onAppear { focused = true }
    }

    private func submit() async {
        let typed = code.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, !busy else { return }
        if oauth {
            code = ""
            return onCode(typed)
        }
        busy = true
        error = nil
        do {
            try await session.finishSecondStep(challenge: challenge, code: typed)
            Haptic.success()
        } catch let e as APIError where e.status == 410 {
            expired = true
        } catch {
            self.error = error.localizedDescription
            code = ""
            Haptic.heavy()
        }
        busy = false
    }
}

/// Paste a sign-in link an admin sent.
private struct SignInPasteLink: View {
    @Environment(\.dismiss) private var dismiss
    var onToken: (String) -> Void
    @State private var text = ""
    @State private var bad = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Paste the link an admin sent you, from the Team page.").font(.callout).foregroundStyle(Palette.textDim)
                HStack {
                    TextField("https://…/signin?link=…", text: $text)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    PasteButton(payloadType: String.self) { strings in text = strings.first ?? "" }
                        .labelStyle(.iconOnly).buttonBorderShape(.capsule)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
                if bad { Text("That doesn’t look like a sign-in link.").font(.footnote).foregroundStyle(Palette.danger) }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Sign-in link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open", systemImage: "checkmark") {
                        if let token = Session.linkToken(text) { onToken(token) } else { bad = true }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// The organization's identity provider, for single sign-on: its page is its own, so it
/// is shown here as it is. When it sends the browser back into the app, sign-in is done;
/// back on the sign-in page with `?error=`, it failed and says why.
private struct SSOSheet: View {
    enum Result { case signedIn, failed(String), cancelled }
    var url: URL
    var server: String
    var onDone: (Result) -> Void
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ZStack {
                SSOWebView(url: url, server: server, onLoaded: { loading = false }, onDone: onDone)
                if loading { ProgressView().controlSize(.large) }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(url.host ?? "Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { onDone(.cancelled) } }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct SSOWebView: UIViewRepresentable {
    var url: URL
    var server: String
    var onLoaded: () -> Void
    var onDone: (SSOSheet.Result) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.parent = self }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: SSOWebView
        var done = false
        init(_ parent: SSOWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let u = action.request.url, let s = URL(string: parent.server), u.host == s.host, u.port == s.port, !done else { return .allow }
            // The server's own callback signs in; let it through.
            if u.path.hasPrefix("/rt/") { return .allow }
            done = true
            if u.path.hasPrefix("/signin") {
                let reason = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "error" }?.value
                parent.onDone(.failed(reason ?? "That sign-in didn’t finish. Try again."))
            } else {
                parent.onDone(.signedIn)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.onLoaded() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { parent.onLoaded() }
    }
}

/// The email's domain signs in with no single sign-on, so the way in is a sign-in link
/// from an admin (or Google, where the server has it): said plainly, with the next step.
private struct SignInNoSSOCard: View {
    var domain: String
    var google: Bool
    var onLink: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text("\(domain) doesn’t use single sign-on here").font(.headline)
            } icon: {
                Icon(.envelopeUnread).foregroundStyle(Palette.textDim)
            }
            Text(google
                ? "Use Continue with Google above, or sign in with a link: an admin can send you one from the Team page in the web app."
                : "This workspace signs you in with a link. Ask an admin to send you one from the Team page in the web app, then open it on this iPhone or paste it here.")
                .font(.subheadline).foregroundStyle(Palette.textDim)
            Button(action: onLink) {
                Label { Text("Paste sign-in link") } icon: { Icon(.link) }
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            Text("Opened a link in Mail or Messages and it went to Safari? Copy it and paste it here.")
                .font(.caption).foregroundStyle(Palette.textFaint)
        }
        .card(padding: 18)
    }
}
