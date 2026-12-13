import SwiftUI
import WebKit

/// The bot's browser, streamed; Take control to drive it.
///
/// The bot's computer, live, as the web's computer pane is. Watching is free: pinch to
/// look closer. "Take control" pauses the bot and hands you its browser the way a remote
/// desktop does — tap to click (twice quickly for a double click), hold for a right
/// click, drag to drag, two fingers to scroll, the keyboard types as you go — for what
/// only a person can do: a sign-in, a code, a CAPTCHA. Turn the phone, or press full
/// screen, for the whole width. Leaving gives control back.
///
/// The picture is drawn natively from the server's stream of JPEG frames. On your own
/// computer you can switch to its whole desktop.
struct LiveScreenView: View {
    let bot: Bot

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var model: LiveScreenModel?
    @State private var address = ""
    @State private var typing = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        Group {
            if let model {
                if model.full || verticalSizeClass == .compact {
                    immersive(model)
                } else {
                    page(model)
                }
            } else {
                LoadingState()
            }
        }
        .task {
            if model == nil {
                let m = LiveScreenModel(api: session.api, botId: bot.id)
                model = m
                m.start()
            }
        }
        .onDisappear {
            model?.stop()
            if model?.full == true { LiveScreenOrientation.request(.portrait) }
        }
        .onChange(of: model?.url) { _, url in
            if let url, !addressFocused { address = url }
        }
        .onChange(of: model?.human) { _, human in
            if human != true { typing = false }
        }
    }

    // MARK: portrait

    private func page(_ model: LiveScreenModel) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack {
                    LiveStatusPill(human: model.human, live: model.live)
                    Spacer()
                    if model.desktopURL != nil {
                        LiveScreenChoice(options: ["Page", "Desktop"], selected: model.desktop ? 1 : 0) { model.toDesktop($0 == 1) }
                    }
                }
                .padding(.bottom, 10)

                // The bot's screen, in a frame of its own.
                screen(model)
                    .clipShape(.rect(cornerRadius: Radii.lg))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radii.lg)
                            .strokeBorder(model.human ? LiveScreenColors.amber.opacity(0.9) : Palette.lineStrong, lineWidth: model.human ? 2 : 0.5)
                    }
                    .animation(.smooth, value: model.human)

                Text(model.human
                    ? "Tap to click, twice for a double click, hold for a right click. Drag to drag, two fingers to scroll, pinch to zoom."
                    : "Pinch to look closer. Take control to use it yourself; the agent waits until you give it back.")
                    .font(.system(size: 12.5))
                    .lineSpacing(3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.textFaint)
                    .padding(.top, 8)

                if !model.desktop {
                    addressBar(model).padding(.top, 14)
                }
                if model.human && !model.desktop {
                    keys(model, compact: false).padding(.top, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let error = model.error {
                    BotDetailsNotice(error).padding(.top, 16)
                }
                controlButton(model, long: true)
                    .padding(.top, 16)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 20)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
            .animation(.smooth, value: model.human)
            .animation(.smooth, value: model.error)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("\(bot.name)’s computer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptic.tap()
                    withAnimation(.smooth) { model.full = true }
                    LiveScreenOrientation.request(.landscape)
                } label: { Icon(.openInFull) }
                    .accessibilityLabel("Full screen")
            }
        }
    }

    // MARK: full screen, or the phone turned

    /// The screen edge to edge, the controls floating.
    private func immersive(_ model: LiveScreenModel) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            screen(model)
        }
        .overlay(alignment: .topLeading) {
            Button {
                if model.full { exitFull(model) } else { dismiss() }
            } label: {
                Icon(model.full ? .close : .arrowBack).frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel(model.full ? "Leave full screen" : "Back")
            .padding(12)
        }
        .overlay(alignment: .topTrailing) {
            LiveStatusPill(human: model.human, live: model.live).padding(12)
        }
        .overlay(alignment: .bottomLeading) {
            controlButton(model, long: false).padding(12)
        }
        .overlay(alignment: .bottomTrailing) {
            if model.human { keys(model, compact: true).padding(12) }
        }
        .environment(\.colorScheme, .dark)
        .coversShellBar()
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private func exitFull(_ model: LiveScreenModel) {
        Haptic.tap()
        withAnimation(.smooth) { model.full = false }
        LiveScreenOrientation.request(.portrait)
    }

    // MARK: pieces

    @ViewBuilder
    private func screen(_ model: LiveScreenModel) -> some View {
        if model.desktop, let path = model.desktopURL {
            LiveDesktopLoader(server: session.server, path: path)
                .aspectRatio(16 / 10, contentMode: .fit)
        } else {
            let size = model.image.map { CGSize(width: $0.size.width * $0.scale, height: $0.size.height * $0.scale) }
                ?? CGSize(width: 16, height: 10)
            LiveScreenSurface(image: model.image, human: model.human) { model.send($0) }
                // Driving it, the keyboard types into the computer: taps on it keep it up.
                .keepsKeyboard()
                .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
                .overlay {
                    if model.image == nil {
                        if model.live == false {
                            Text("The screen isn’t available right now. Trying again…")
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(20)
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                }
        }
    }

    private func controlButton(_ model: LiveScreenModel, long: Bool) -> some View {
        BotDetailsPill(
            label: model.human ? (long ? "Give control back" : "Give back") : "Take control",
            kind: model.human ? .secondary : .primary,
            busy: model.busy,
            expand: long
        ) { Task { await model.toggle() } }
            .sensoryFeedback(.impact(weight: .medium), trigger: model.human)
    }

    /// Back, forward, reload and the address, as the bot's browser has them.
    private func addressBar(_ model: LiveScreenModel) -> some View {
        HStack(spacing: 0) {
            barButton("Back", .arrowBack, enabled: model.human) { model.send([["kind": "back"]]) }
            barButton("Forward", .arrowForward, enabled: model.human) { model.send([["kind": "forward"]]) }
            barButton("Reload", .refresh, enabled: model.human) { model.send([["kind": "reload"]]) }
            TextField("Address", text: $address, prompt: Text("Address").foregroundStyle(Palette.textFaint))
                .focused($addressFocused)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { model.navigate(address) }
                .disabled(!model.human)
                .font(.system(size: 14.5))
                .foregroundStyle(Palette.text)
                .padding(.leading, 4)
                .padding(.trailing, 12)
                .padding(.vertical, 14)
        }
        .padding(.horizontal, 4)
        .background(Palette.surface, in: .capsule)
    }

    private func barButton(_ label: String, _ icon: Ic, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            Icon(icon, size: 20).frame(width: 48, height: 48).contentShape(.rect)
        }
        .buttonStyle(PressScale(scale: 0.88))
        .disabled(!enabled)
        .foregroundStyle(enabled ? Palette.text : Palette.textFaint)
        .accessibilityLabel(label)
    }

    /// The phone's keyboard, typing into the bot's page as you go, and the keys a phone
    /// keyboard hasn't: Escape, Tab, arrows, Enter and Backspace, and paste.
    @ViewBuilder
    private func keys(_ model: LiveScreenModel, compact: Bool) -> some View {
        let catcher = LiveKeyCatcher(typing: $typing, onType: { model.send([["kind": "type", "text": .string($0)]]) },
                                     onKey: { model.key($0) })
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .accessibilityHidden(true)
        let keyboard = LiveScreenKey(label: typing ? "Hide keyboard" : "Keyboard", icon: .keyboardOutlined, selected: typing, expand: !compact) {
            typing.toggle()
        }
        let paste = PasteButton(payloadType: String.self) { strings in
            let text = strings.joined(separator: "\n")
            if !text.isEmpty { Task { @MainActor in model.send([["kind": "paste", "text": .string(text)]]) } }
        }
        // The system's paste control: it pastes without asking, and draws itself — its
        // own colours, which it checks for legibility — so only its shape is the app's.
        .buttonBorderShape(.roundedRectangle(radius: Radii.md))
        .controlSize(.large)
        if compact {
            HStack(spacing: 8) {
                catcher
                paste.labelStyle(.iconOnly)
                keyboard
            }
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    catcher
                    keyboard
                    paste.frame(maxWidth: .infinity)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        key("Esc", "Escape", model: model)
                        key("Tab", "Tab", model: model)
                        key("Left", "ArrowLeft", icon: .arrowBack, model: model)
                        key("Up", "ArrowUp", icon: .keyboardArrowUp, model: model)
                        key("Down", "ArrowDown", icon: .keyboardArrowDown, model: model)
                        key("Right", "ArrowRight", icon: .arrowForward, model: model)
                        key("Delete", "Backspace", icon: .backspaceOutlined, model: model)
                        key("Enter", "Enter", icon: .keyboardReturn, model: model)
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                if typing {
                    Text("What you type goes straight to the page.")
                        .font(.system(size: 12.5))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Palette.textFaint)
                }
            }
        }
    }

    private func key(_ label: String, _ name: String, icon: Ic? = nil, model: LiveScreenModel) -> some View {
        LiveScreenKey(label: label, icon: icon, iconOnly: icon != nil) { model.key(name) }
    }
}

/// A key on the keys bar: a small rounded tile, filled when it is on.
private struct LiveScreenKey: View {
    var label: String
    var icon: Ic?
    var iconOnly = false
    var selected = false
    var expand = false
    var action: () -> Void

    var body: some View {
        let fg = selected ? Palette.onAccent : Palette.text
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            SwiftUI.Group {
                if iconOnly, let icon {
                    Icon(icon, size: 20)
                } else {
                    HStack(spacing: 6) {
                        if let icon { Icon(icon, size: 18) }
                        Text(label).font(.system(size: 14.5))
                    }
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 14)
            .frame(minWidth: 52, maxWidth: expand ? .infinity : nil, minHeight: 48)
            .background(selected ? Palette.accent : Palette.surface, in: .rect(cornerRadius: Radii.md))
            .contentShape(.rect(cornerRadius: Radii.md))
        }
        .buttonStyle(PressScale(scale: 0.92))
        .accessibilityLabel(label)
        .animation(.smooth(duration: 0.15), value: selected)
    }
}

/// Two choices side by side, the picked one filled (Page or Desktop).
private struct LiveScreenChoice: View {
    var options: [String]
    var selected: Int
    var onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, label in
                Button { onSelect(i) } label: {
                    Text(label).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(i == selected ? Palette.onAccent : Palette.text)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 40)
                        .background(i == selected ? Palette.accent : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.surface, in: .capsule)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

enum LiveScreenColors {
    static let amber = Color(red: 1, green: 0.69, blue: 0.18)
    static let green = Color(red: 0.24, green: 1, blue: 0.69)
}

/// Live, reconnecting, or yours.
private struct LiveStatusPill: View {
    var human: Bool
    var live: Bool?

    var body: some View {
        let (color, label): (Color, String) = human
            ? (LiveScreenColors.amber, "You have control")
            : live == false ? (Palette.textFaint, "Reconnecting") : (LiveScreenColors.green, "Live")
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
        .animation(.smooth, value: label)
        .accessibilityElement(children: .combine)
    }
}

/// The desktop, once the web views have the session.
private struct LiveDesktopLoader: View {
    @Environment(Session.self) private var session
    var server: String
    var path: String
    @State private var ready = false

    var body: some View {
        ZStack {
            Color.black
            if ready { LiveDesktop(server: server, path: path) } else { ProgressView().tint(.white) }
        }
        .task {
            await session.shareSessionWithWebViews()
            ready = true
        }
    }
}

/// Your computer's whole desktop (noVNC): every one of your bots' windows, this bot's
/// brought to the front. Touch drives its mouse.
private struct LiveDesktop: UIViewRepresentable {
    var server: String
    var path: String

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        if let url = URL(string: path, relativeTo: URL(string: server)) { web.load(URLRequest(url: url)) }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
}

/// Turning the phone for full screen.
@MainActor
enum LiveScreenOrientation {
    static func request(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

/// The live screen's state: the picture, who has control, the page's address.
@Observable
final class LiveScreenModel {
    let api: API
    let botId: String

    var image: UIImage?
    /// True while frames arrive, false while reconnecting, nil before the first.
    var live: Bool?
    var human = false
    var busy = false
    var error: String?
    var url = ""
    var desktopURL: String?
    var desktop = false
    var full = false

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var backoff = 500
    @ObservationIgnored private let inputs: LiveScreenInputs

    init(api: API, botId: String) {
        self.api = api
        self.botId = botId
        inputs = LiveScreenInputs(api: api, botId: botId)
        inputs.onURL = { [weak self] in self?.urlChanged($0) }
        inputs.onError = { [weak self] in self?.error = $0 }
    }

    func start() {
        streamTask = Task { [weak self] in await self?.runStream() }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .milliseconds(2500))
            }
        }
    }

    /// Stop streaming and polling, and give the screen back however this view closes.
    func stop() {
        streamTask?.cancel()
        pollTask?.cancel()
        if human {
            human = false
            let api = api, botId = botId
            Task { try? await api.setController(botId, "bot") }
        }
    }

    /// The stream, reconnecting with backoff when the computer restarts or the network drops.
    private func runStream() async {
        backoff = 500
        while !Task.isCancelled {
            let sink = LiveFrameSink(self)
            let connection = LiveMJPEGConnection { image in
                Task { @MainActor in sink.model?.show(image) }
            }
            await connection.run(api.request(api.streamURL(botId: botId)))
            if Task.isCancelled { return }
            live = false
            try? await Task.sleep(for: .milliseconds(backoff))
            backoff = min(max(backoff * 2, 500), 5000)
        }
    }

    fileprivate func show(_ frame: UIImage) {
        image = frame
        if live != true {
            live = true
            backoff = 500
        }
    }

    func refresh() async {
        // The stream says whether the computer is there; this only adds detail.
        guard let status = try? await api.computerStatus(botId) else { return }
        desktopURL = status["desktop_url"].stringOrNil
        if let mine = status["screens"].array.first(where: { $0["screen_id"].string == botId }) {
            human = mine["controller"].string == "human"
            urlChanged(mine["url"].string)
        }
    }

    private func urlChanged(_ next: String) {
        if next.isEmpty || next == url { return }
        url = next
    }

    func toggle() async {
        Haptic.tap()
        busy = true
        error = nil
        do {
            let next = human ? "bot" : "human"
            try await api.setController(botId, next)
            human = next == "human"
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }

    func send(_ events: [Json]) {
        if human { inputs.push(events) }
    }

    func key(_ name: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        send([["kind": "key", "key": .string(name)]])
    }

    func navigate(_ text: String) {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { return }
        send([["kind": "navigate", "url": .string(address)]])
    }

    func toDesktop(_ on: Bool) {
        Haptic.tap()
        desktop = on
        if on { Task { try? await api.showScreen(botId) } }
    }
}

/// The model, weakly, for frames decoded off the main thread.
private final class LiveFrameSink: @unchecked Sendable {
    weak var model: LiveScreenModel?
    init(_ model: LiveScreenModel) { self.model = model }
}
