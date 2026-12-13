import SwiftUI

enum AppTab: Hashable, CaseIterable { case chat, projects, files, agents }

/// Somewhere the drawer sends the person, pushed onto the tab they are on.
enum ShellRoute: Hashable {
    case project(Project)
    case calendar
    case apps
    case inbox, agentsAtWork
    /// One agent's chat, on the Chats tab.
    case chat(Bot)
    /// A group chat, on the Chats tab.
    case group(ChatGroup)
}

/// The app's frame, as the Flutter app's: four pages — chats, projects, files and agents
/// — over a tab bar of icons at the foot with a glass drop under the one in view,
/// and a drawer of everything recent that slides in from the left, pushing the page
/// aside (scaled a touch, its corners rounded). A swipe right anywhere on a tab's first
/// page opens it, as a swipe back would go back a page.
struct Shell: View {
    @Environment(Session.self) private var session
    @State private var shell = ShellState()
    @State private var paths: [AppTab: NavigationPath] = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, NavigationPath()) })
    /// How far the drawer is out. Read only by the small modifiers that move things, so a
    /// frame of the slide redraws transforms, not the app.
    @State private var drawerState = DrawerState()
    @State private var dragFrom: CGFloat?
    /// How far the finger had gone when the drawer took the drag: the page moves from
    /// there, so it doesn't jump by the distance it took to tell a sideways swipe.
    @State private var dragStart: CGFloat = 0
    /// True while the drawer's drag is under way; false again however it ends, cancelled
    /// too (when the system's back swipe takes the touch, there is no onEnded).
    @GestureState private var dragging = false
    @State private var keyboard = false
    @State private var opened: Bot?
    /// The Control center tab's badge: the problems its "Needs attention" lists.
    @State private var attention = 0
    /// The home indicator's room: the page container ignores the safe area.
    @State private var safeBottom: CGFloat = 34
    /// The finger on the tab bar, in tabs, while it is down: the page follows it.
    /// The finger on the tab bar — read only by the bits that follow it.
    @State private var scrub = ScrubState()
    /// The page's own fade and slide as tabs change: out fully, then the next one in.
    @State private var fade: Double = 1
    @State private var shift: CGFloat = 0

    private static let bar: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.84, 380)
            let _ = DispatchQueue.main.async { if safeBottom != geo.safeAreaInsets.bottom { safeBottom = geo.safeAreaInsets.bottom } }
            ZStack(alignment: .topLeading) {
                Palette.drawer.ignoresSafeArea()
                // The drawer sits under the page and is uncovered as the page slides.
                DrawerPanel(onMain: selectMain, onBot: { showChat($0); close() }, onGroup: { showGroup($0); close() },
                            onChat: openChat, onTab: { select($0); close() },
                            onRoute: { route in close(); paths[shell.tab, default: NavigationPath()].append(route) },
                            onClose: close)
                    .frame(width: width)
                    .modifier(DrawerUnder(state: drawerState))

                pages
                    .modifier(PageAside(state: drawerState, width: width, onTap: close))
                    // While the drawer has the swipe (or is out), the page underneath holds
                    // still: no scrolling up and down with the sideways drag.
                    .scrollDisabled(dragFrom != nil)
                    .simultaneousGesture(drag(width, height: geo.size.height))
                    // A drag cancelled under way (the system took the touch): settle the
                    // drawer rather than leave it part open.
                    .onChange(of: dragging) { _, now in
                        if !now, dragFrom != nil {
                            dragFrom = nil
                            drawerState.progress > 0.5 ? open() : close()
                        }
                    }
                    // The tab bar sits outside the drawer's swipe, so a drag along it is the
                    // bar's alone (a gesture over it would cancel the lens mid-drag). It slides
                    // aside with the page and fades as the drawer opens.
                    .overlay(alignment: .bottom) {
                        ZStack(alignment: .bottom) {
                            // Under the bar, the page goes soft, where the page doesn't do it
                            // itself (pushed pages, the system's own lists).
                            if shell.showsBar && !keyboard && shell.ownFeet == 0 {
                                EdgeBlur(edge: .bottom, clear: Self.bar + max(safeBottom - 6, 12), measures: false)
                                    .transition(.opacity)
                            }
                            tabBar
                        }
                        .modifier(BarAside(state: drawerState, width: width))
                    }
                    .ignoresSafeArea()
            }
        }
        .banners()
        .environment(shell)
        .environment(\.openDrawer, open)
        .solidSheet(isPresented: $shell.settings) {
            NavigationStack {
                SettingsView(inSheet: true) {
                    shell.settings = false
                    select(.agents)
                }
            }
            .presentationDetents([.large])
            .presentationCornerRadius(38)
        }
        // The Control center's badge, kept fresh whichever tab is in view.
        .task {
            while !Task.isCancelled {
                if let items = try? await session.api.inbox() { attention = ChatLines.attentionCount(items) }
                try? await Task.sleep(for: .seconds(8))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
        // A tapped notification (or `orgbots://bot/<id>`) opens that bot's conversation.
        .task(id: session.openBotRequest) {
            guard let id = session.openBotRequest else { return }
            session.openBotRequest = nil
            if let bot = try? await session.api.getBot(id) { opened = bot }
        }
        .fullScreenCover(item: $opened) { bot in
            NavigationStack {
                ChatView(bot: bot)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { opened = nil } label: { Icon(.close) }.accessibilityLabel("Close")
                        }
                    }
            }
        }
    }

    // MARK: the pages

    private var pages: some View {
        TabView(selection: $shell.tab) {
            Tab(value: AppTab.chat) { stack(.chat) { ChatsView() } }
            Tab(value: AppTab.projects) { stack(.projects) { ProjectsView() } }
            Tab(value: AppTab.files) { stack(.files) { FilesView() } }
            Tab(value: AppTab.agents) { stack(.agents) { ControlCenterView() } }
        }
        // While a finger drags along the tab bar, the page follows it: it slides the way the
        // finger goes and fades as it leaves its own tab, and once over another tab that
        // tab's icon shows faintly in the middle — as Claude's app does.
        // The page is fully gone by the halfway point before anything of the next shows.
        .modifier(PageFollow(scrub: scrub, current: shell.tab, fade: fade, shift: shift))
        .overlay(alignment: .top) { OfflineBanner() }
        .background(Palette.bg)
    }

    private func stack<Root: View>(_ tab: AppTab, @ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })) {
            root()
                .shellRoot()
                // Room for the tab bar, which floats over every page's foot: kept on the
                // tab's navigation controller, so pushed pages have it as the first does.
                .background(BarRoom(tab: tab, bottom: keyboard || !shell.showsBar ? 0 : Self.bar + 2))
                .navigationDestination(for: ShellRoute.self) { route in
                    switch route {
                    case .project(let p): ProjectView(project: p)
                    case .calendar: CalendarView()
                    case .apps: AppsView()
                    case .inbox: InboxView()
                    case .agentsAtWork: AgentsAtWorkView()
                    case .chat(let bot): ChatView(bot: bot)
                    case .group(let g): GroupChatView(group: g)
                    }
                }
        }
        .environment(\.shellTab, tab)
        .toolbarVisibility(.hidden, for: .tabBar)
    }

    @ViewBuilder private var tabBar: some View {
        ZStack {
            if shell.showsBar && !keyboard {
                // Just above the home indicator, clear of the screen's rounded foot. (The page
                // blurs its own foot under it: one blur, not two stacked.)
                LiquidTabBar(selected: shell.tab, onSelect: select, onScrub: { scrub.at = $0 })
                    .frame(height: Self.bar)
                    .overlay { TabBadge(count: attention, tab: .agents) }
                    .overlay(alignment: .topLeading) { ScrubLabel(scrub: scrub) }
                    // Closely set, as Claude's: the icons about 74 points apart.
                    .frame(maxWidth: 296)
                    .padding(.horizontal, 40)
                    .padding(.bottom, max(safeBottom - 6, 12))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.smooth(duration: 0.28), value: shell.showsBar && !keyboard)
    }

    private func tabIcon(_ icon: Ic, _ title: String) -> some View {
        Image(uiImage: icon.image(size: 25)).accessibilityLabel(title)
    }

    // MARK: the drawer

    private func drag(_ width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { g in
                if dragFrom == nil {
                    // Only a tab's first page opens the drawer (a pushed one swipes back) —
                    // asked of the navigation controller itself: a page over the first, or
                    // a swipe back under way (which shows the first page before it is
                    // back), and the swipe is the system's.
                    if drawerState.progress == 0, let nav = ShellNavs.of(shell.tab),
                       nav.viewControllers.count > 1 || nav.transitionCoordinator != nil { return }
                    guard shell.rooted || drawerState.progress > 0 else { return }
                    // The Control center opens the drawer only from its menu button: a swipe
                    // there is the page's.
                    guard shell.tab != .agents || drawerState.progress > 0 else { return }
                    // A swipe that starts on the tab bar is the bar's, not the drawer's.
                    let barTop = height - (Self.bar + safeBottom + 16)
                    guard drawerState.progress > 0 || !shell.showsBar || g.startLocation.y < barTop else { return }
                    // Only a sideways drag: rightward opens it, either way while it is out.
                    let sideways = abs(g.translation.width) > abs(g.translation.height) * 1.4
                    guard sideways, drawerState.progress > 0 || g.translation.width > 0 else { return }
                    dragStart = g.translation.width
                    dragFrom = drawerState.progress
                }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    drawerState.progress = min(1, max(0, dragFrom! + (g.translation.width - dragStart) / width))
                }
            }
            .onEnded { g in
                guard dragFrom != nil else { return }
                dragFrom = nil
                // The finger's speed, in drawer widths a second: a flick decides, and the
                // drawer carries on at the speed it was let go at.
                let speed = g.velocity.width / width
                let opening = abs(speed) > 0.5 ? speed > 0 : drawerState.progress > 0.5
                settle(opening, speed: speed)
            }
    }

    private func open() { settle(true, speed: 0) }

    private func close() { settle(false, speed: 0) }

    /// Out or away on a spring with no overshoot, starting at the finger's speed (as a
    /// share of the distance left, which is what the spring's velocity is in).
    private func settle(_ opening: Bool, speed: CGFloat) {
        let target: CGFloat = opening ? 1 : 0
        let left = target - drawerState.progress
        if opening {
            Haptic.tap()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        let velocity = abs(left) > 0.01 ? min(12, max(-12, speed / left)) : 0
        withAnimation(.interpolatingSpring(duration: opening ? 0.42 : 0.34, bounce: 0, initialVelocity: velocity)) {
            drawerState.progress = target
        }
    }

    /// The tab changes at once; the new page only fades in, quickly, from a touch to the
    /// side it is on — no waiting for the old one to go first.
    private func select(_ tab: AppTab) {
        // The tab in view again: back to its first page.
        guard tab != shell.tab else {
            if !(paths[tab]?.isEmpty ?? true) {
                Haptic.tap()
                paths[tab] = NavigationPath()
            }
            return
        }
        Haptic.tap()
        let order = LiquidTabBar.tabs.map(\.0)
        let dir: CGFloat = (order.firstIndex(of: tab) ?? 0) > (order.firstIndex(of: shell.tab) ?? 0) ? 1 : -1
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            shell.tab = tab
            shift = dir * 10
            fade = 0.4
        }
        withAnimation(.easeOut(duration: 0.16)) {
            fade = 1
            shift = 0
        }
    }

    /// From the drawer: talk to this main agent, its chat opened on the Chats tab.
    private func selectMain(_ bot: Bot) {
        session.setMainAgent(bot.id)
        shell.mainShown = bot.id
        showChat(bot)
        close()
    }

    /// From the drawer: one of the main agent's chats (nil for a new one), opened on the
    /// Chats tab.
    private func openChat(_ botId: String, _ conversation: String?) async {
        do {
            if let conversation { try await session.api.openConversation(botId, conversation) } else { try await session.api.newConversation(botId) }
            let bot = try await session.api.getBot(botId)
            showChat(bot)
        } catch {
            session.say(error.localizedDescription)
            return
        }
        close()
    }

    /// The Chats tab with this group's chat on top.
    private func showGroup(_ g: ChatGroup) {
        var path = NavigationPath()
        path.append(ShellRoute.group(g))
        shell.tab = .chat
        paths[.chat] = path
    }

    /// The Chats tab with this agent's chat on top: a fresh one, so a chat just changed
    /// starts over.
    private func showChat(_ bot: Bot) {
        var path = NavigationPath()
        path.append(ShellRoute.chat(bot))
        shell.tab = .chat
        paths[.chat] = path
    }
}

/// The tab bar, as ChatGPT's and the Flutter app's: the tabs' icons across the foot, on
/// the page, with a soft pill under the one in view. Hold it and the pill becomes a lens of
/// clear Liquid Glass, swelling over the icons so they bend through it, following the
/// finger and stretching the way it goes — the faster, the longer; let go and it settles on
/// the nearest tab (a flick carries it on) and turns back into the pill.
private struct ShellTabBar: View {
    var selected: AppTab
    var onSelect: (AppTab) -> Void

    static let tabs: [(AppTab, Ic, String)] = [(.chat, .chat, "Chats"), (.projects, .projects, "Projects"), (.files, .files, "Files"), (.agents, .settingsOutlined, "Control center")]
    private static let pill = CGSize(width: 76, height: 48)

    /// Where the finger is, in tabs (0 … 3), while held. Reset by the system when the touch
    /// ends or is cancelled, so the lens can never stay up.
    @GestureState private var finger: CGFloat?
    /// Where the lens settles once let go, before it becomes the pill again.
    @State private var settle: CGFloat?
    @State private var under = 0
    /// How fast the finger moves, in tabs a second: what stretches the lens.
    @State private var speed: CGFloat = 0
    @State private var last: (x: CGFloat, t: Date)?

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 5
            let slot = (geo.size.width - inset * 2) / CGFloat(Self.tabs.count)
            let index = CGFloat(Self.tabs.firstIndex { $0.0 == selected } ?? 0)
            let held = finger != nil
            let x = finger ?? settle ?? index
            let stretch = held ? min(0.4, abs(speed) * 0.05) : 0
            let left = inset + x * slot + (slot - Self.pill.width) / 2
            ZStack(alignment: .leading) {
                // At rest: a soft pill under the icon in view.
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Palette.raised)
                    .frame(width: Self.pill.width, height: Self.pill.height)
                    .keyframeAnimator(initialValue: CGFloat(1), trigger: selected) { content, s in
                        content.scaleEffect(x: s, y: 1 / sqrt(s))
                    } keyframes: { _ in
                        KeyframeTrack {
                            SpringKeyframe(1.3, duration: 0.15, spring: .snappy)
                            SpringKeyframe(0.94, duration: 0.15, spring: .snappy)
                            SpringKeyframe(1, duration: 0.24, spring: .bouncy)
                        }
                    }
                    .offset(x: left)
                    .opacity(held ? 0 : 1)

                HStack(spacing: 0) {
                    ForEach(Array(Self.tabs.enumerated()), id: \.offset) { i, tab in
                        let lit = max(0, 1 - abs(x - CGFloat(i)))
                        Icon(tab.1, size: 24)
                            .foregroundStyle(Palette.textFaint.mix(with: Palette.text, by: lit))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(.rect)
                            .accessibilityElement()
                            .accessibilityLabel(tab.2)
                            .accessibilityAddTraits(tab.0 == selected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { onSelect(tab.0) }
                    }
                }
                .padding(.horizontal, inset)

                // Held: a lens of clear glass over the icons, which refract through it.
                Capsule()
                    .fill(.clear)
                    .frame(width: Self.pill.width, height: Self.pill.height)
                    .glassEffect(.clear.interactive(), in: .capsule)
                    .scaleEffect(x: 1.3 * (1 + stretch), y: 1.3 * (1 - stretch * 0.3), anchor: speed >= 0 ? .trailing : .leading)
                    .offset(x: left)
                    .opacity(held ? 1 : 0)
                    .scaleEffect(held ? 1 : 0.8)
                    .allowsHitTesting(false)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.72), value: held)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: stretch)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($finger) { g, state, _ in
                        state = min(CGFloat(Self.tabs.count - 1), max(0, (g.location.x - inset) / slot - 0.5))
                    }
                    .onChanged { g in
                        let at = min(CGFloat(Self.tabs.count - 1), max(0, (g.location.x - inset) / slot - 0.5))
                        let now = Date.now
                        if let last, now.timeIntervalSince(last.t) > 0.008 {
                            let v = (at - last.x) / CGFloat(now.timeIntervalSince(last.t))
                            speed = speed * 0.5 + v * 0.5
                        }
                        last = (at, now)
                        let tab = Int(at.rounded())
                        if tab != under {
                            under = tab
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    .onEnded { g in
                        let at = min(CGFloat(Self.tabs.count - 1), max(0, (g.location.x - inset) / slot - 0.5))
                        let v = (g.predictedEndLocation.x - g.location.x) / slot
                        let tab = Int(min(CGFloat(Self.tabs.count - 1), max(0, at + v * 0.08)).rounded())
                        last = nil
                        speed = 0
                        settle = at
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.66)) { settle = nil }
                        onSelect(Self.tabs[tab].0)
                    }
            )
            .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.8), value: finger)
        }
        .frame(height: 56)
        .padding(.horizontal, 28)
        .animation(.spring(response: 0.46, dampingFraction: 0.68), value: selected)
    }
}

/// The server can't be reached: a quiet line across the top, and a way to retry.
private struct OfflineBanner: View {
    @Environment(Session.self) private var session
    var body: some View {
        if session.status == .offline {
            Button {
                Task { await session.refresh() }
            } label: {
                Text("Can’t reach your server right now. Tap to retry.")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 52)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// How far the drawer is out (0 shut, 1 open), and whether it is out at all — the one the
/// app's views read, so they change only as it opens or shuts, not on every frame.
@Observable
final class DrawerState {
    var progress: CGFloat = 0 {
        didSet {
            if (progress > 0) != out {
                out = progress > 0
                // The bots' heads hold their frame while the page slides.
                ClipClock.shared.drawer = out
            }
        }
    }
    private(set) var out = false
}

/// The drawer under the page: fading in and drifting into place as the page uncovers it.
private struct DrawerUnder: ViewModifier {
    let state: DrawerState
    func body(content: Content) -> some View {
        let t = state.progress
        content
            .opacity(t)
            .offset(x: -24 * (1 - t))
            .allowsHitTesting(t > 0.5)
            .accessibilityHidden(t == 0)
    }
}

/// The page aside for the drawer: slid over, a touch smaller, its corners rounded and
/// rimmed — transforms only, so the slide stays smooth.
private struct PageAside: ViewModifier {
    /// About the rounding of a current iPhone's screen, so the page's corners match it.
    static let corner: CGFloat = 55
    let state: DrawerState
    let width: CGFloat
    var onTap: () -> Void = {}
    func body(content: Content) -> some View {
        let t = state.progress
        content
            // While the drawer is out the page is a target to close it — the page only,
            // laid over it before it moves, so the drawer's own buttons stay reachable.
            .overlay {
                if t > 0 { Color.clear.contentShape(.rect).onTapGesture(perform: onTap) }
            }
            // The screen's own rounding from the first movement on, so the page reads as
            // the screen itself sliding aside — never a square-cornered card.
            .clipShape(.rect(cornerRadius: t > 0 ? PageAside.corner : 0, style: .continuous))
            .overlay {
                if t > 0 {
                    RoundedRectangle(cornerRadius: PageAside.corner, style: .continuous)
                        .strokeBorder(Palette.lineStrong.opacity(t), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(1 - 0.04 * t, anchor: .leading)
            .offset(x: width * t)
    }
}

/// The tab bar aside with the page, fading as the drawer opens.
private struct BarAside: ViewModifier {
    let state: DrawerState
    let width: CGFloat
    func body(content: Content) -> some View {
        let t = state.progress
        content
            .offset(x: width * t)
            .opacity(1 - Double(t))
            .allowsHitTesting(t == 0)
    }
}

/// Where the finger is along the tab bar, in tabs, while it is down. Its own object, read
/// only by the views that follow it, so a moving finger redraws them and nothing else.
@Observable
final class ScrubState {
    var at: CGFloat? {
        didSet {
            if (at != nil) != active {
                active = at != nil
                ClipClock.shared.scrubbing = active
            }
        }
    }
    /// Whether a finger is down at all: changes only as it goes down and lifts.
    private(set) var active = false
}

/// The page following a drag along the tab bar: it slides the way the finger goes and fades
/// as it leaves its own tab, fully gone by the halfway point; then the next tab's icon
/// slides and fades in, as Claude's app does. Transforms only.
private struct PageFollow: ViewModifier {
    let scrub: ScrubState
    let current: AppTab
    let fade: Double
    let shift: CGFloat

    func body(content: Content) -> some View {
        let index = CGFloat(LiquidTabBar.tabs.firstIndex { $0.0 == current } ?? 0)
        let delta = scrub.at.map { $0 - index } ?? 0
        content
            .offset(x: -delta * 30 + shift)
            .opacity(fade * max(0, 1 - Double(abs(delta)) * 2))
            .overlay {
                if let s = scrub.at, let target = LiquidTabBar.tabs[safe: Int(s.rounded())], target.0 != current {
                    let shown = max(0, min(1, (Double(abs(delta)) - 0.5) * 2))
                    Icon(target.1, size: 64)
                        .foregroundStyle(Palette.textFaint.opacity(0.35))
                        .opacity(shown)
                        .scaleEffect(0.92 + 0.08 * shown)
                        .offset(x: (1 - shown) * (delta > 0 ? 56 : -56) - (s - s.rounded()) * 30)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The tab under the finger, named in a small dark label over it while it is down.
private struct ScrubLabel: View {
    let scrub: ScrubState

    var body: some View {
        GeometryReader { geo in
            let slot = geo.size.width / CGFloat(LiquidTabBar.tabs.count)
            if let s = scrub.at, let tab = LiquidTabBar.tabs[safe: Int(s.rounded())] {
                Text(tab.2)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Palette.accent, in: .capsule)
                    .fixedSize()
                    .contentTransition(.interpolate)
                    .position(x: (s + 0.5) * slot, y: -40)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)).combined(with: .offset(y: 8)),
                                            removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .bottom))))
            }
        }
        .allowsHitTesting(false)
        // In and out eased; while held it tracks the finger directly, with no spring to lag.
        .animation(.smooth(duration: 0.2), value: scrub.at == nil)
        .animation(.smooth(duration: 0.15), value: scrub.at.map { Int($0.rounded()) })
    }
}

/// Sets the room at the foot of the navigation controller it sits in: every page pushed
/// on it, not only the first, keeps clear of what floats there. (A SwiftUI inset on the
/// stack itself reaches no page.)
private struct BarRoom: UIViewRepresentable {
    var tab: AppTab
    var bottom: CGFloat

    func makeUIView(context: Context) -> Finder { Finder() }

    func updateUIView(_ view: Finder, context: Context) {
        view.tab = tab
        view.bottom = bottom
        view.apply()
    }

    final class Finder: UIView {
        var bottom: CGFloat = 0
        var tab: AppTab = .chat

        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            apply()
        }

        /// Found once, while this first page is on screen: later it is under the pages
        /// pushed over it, out of the window, and can't look again.
        private weak var nav: UINavigationController?

        func apply() {
            // The view controller tree may not be joined up yet on the first pass.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.nav == nil {
                    var r: UIResponder? = self
                    while let next = r?.next {
                        if let found = next as? UINavigationController {
                            self.nav = found
                            ShellNavs.byTab[self.tab] = Weak(found)
                            break
                        }
                        r = next
                    }
                }
                if let nav = self.nav, nav.additionalSafeAreaInsets.bottom != self.bottom {
                    nav.additionalSafeAreaInsets.bottom = self.bottom
                }
            }
        }
    }
}

/// Each tab's navigation controller, for the shell to ask what is on it.
@MainActor
enum ShellNavs {
    static var byTab: [AppTab: Weak<UINavigationController>] = [:]
    static func of(_ tab: AppTab) -> UINavigationController? { byTab[tab]?.value }
}

final class Weak<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// A count over one tab's icon in the tab bar, as the chat list marks what waits: the
/// number on the accent, gone at zero.
private struct TabBadge: View {
    var count: Int
    var tab: AppTab

    var body: some View {
        GeometryReader { geo in
            let slot = geo.size.width / CGFloat(LiquidTabBar.tabs.count)
            let index = CGFloat(LiquidTabBar.tabs.firstIndex { $0.0 == tab } ?? 0)
            if count > 0 {
                Text("\(count)").font(.system(size: 11, weight: .heavy)).foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, count > 9 ? 4 : 0)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(Palette.accent, in: .capsule)
                    .position(x: (index + 0.5) * slot + 14, y: 9)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.spring(duration: 0.3), value: count)
    }
}
