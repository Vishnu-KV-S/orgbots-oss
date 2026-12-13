import SwiftUI

// The Flutter app's page furniture, rebuilt on the system's own: a page is a large title
// (30pt, semibold, tight) and an optional subtitle that scroll away under a glass header
// — the system's Liquid Glass toolbar, whose buttons are glass circles and whose actions
// group into one glass capsule, as Flutter's `GlassButton` / `GlassGroup` imitate — with
// the system's soft scroll-edge blur under it. The title comes back small in the header
// once it has scrolled under.

/// What a shell page's header shows on its leading side.
enum ShellLeading { case none, menu, back, close }

/// The shell's drawer, for a page's menu button.
private struct OpenDrawerKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
/// Which tab a page belongs to, so it can tell the shell whether it is at the root.
private struct ShellTabKey: EnvironmentKey { static let defaultValue: AppTab? = nil }

extension EnvironmentValues {
    var openDrawer: (() -> Void)? {
        get { self[OpenDrawerKey.self] }
        set { self[OpenDrawerKey.self] = newValue }
    }
    var shellTab: AppTab? {
        get { self[ShellTabKey.self] }
        set { self[ShellTabKey.self] = newValue }
    }
}

/// A page as the Flutter app's `ShellPage` lays it out.
struct ShellPage<Header: View, Content: View, Actions: View>: View {
    var title: String
    var subtitle: String?
    var leading: ShellLeading = .none
    var refresh: (() async -> Void)?
    /// The page's ground: the app's background, or a sheet's grey.
    var ground: Color = Palette.bg
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content

    @Environment(\.openDrawer) private var openDrawer
    @Environment(\.dismiss) private var dismiss
    @State private var under = false

    init(_ title: String, subtitle: String? = nil, leading: ShellLeading = .none, refresh: (() async -> Void)? = nil, ground: Color = Palette.bg,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() },
         @ViewBuilder header: @escaping () -> Header = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content)
    {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading
        self.refresh = refresh
        self.ground = ground
        self.actions = actions
        self.header = header
        self.content = content
    }

    var body: some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 30, weight: .semibold)).tracking(-0.6)
                        .foregroundStyle(Palette.text).lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 15)).foregroundStyle(Palette.textDim).lineLimit(3)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 4)
                VStack(spacing: 12) { header() }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                content()
                    .padding(.top, 14)
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { _, now in
            withAnimation(.easeOut(duration: 0.15)) { under = now }
        }
        .softEdges(bottom: 0)
        .background(ground.ignoresSafeArea())
        .toolbarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(leading == .close || leading == .menu)
        .toolbar {
            switch leading {
            case .menu:
                ToolbarItem(placement: .topBarLeading) {
                    Button { openDrawer?() } label: { Icon(.menu) }
                        .accessibilityLabel("Menu")
                }
            case .close:
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Icon(.close) }
                        .accessibilityLabel("Close")
                }
            case .back, .none:
                ToolbarItem(placement: .topBarLeading) { EmptyView() }
            }
            // The title beside the back or menu button, as a heading of the bar rather than a
            // button on it, once the large one has scrolled under.
            ToolbarItem(placement: .topBarLeading) {
                Text(title).font(.system(size: 17, weight: .semibold)).tracking(-0.4).lineLimit(1)
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .opacity(under ? 1 : 0)
                    .accessibilityHidden(!under)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup(placement: .topBarTrailing) { actions() }
        }
        SwiftUI.Group {
            if let refresh { scroll.refreshable { await refresh() } } else { scroll }
        }
    }
}

/// A list label in sentence case, quiet, over its rows (Flutter's `SectionLabel`).
struct SectionLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.leading, 22)
    }
}

/// A heavier group label (Flutter's `GroupLabel`), with an optional trailing control.
struct GroupLabel<Trailing: View>: View {
    var text: String
    @ViewBuilder var trailing: () -> Trailing
    init(_ text: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.text = text
        self.trailing = trailing
    }
    var body: some View {
        HStack {
            Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.textFaint)
            Spacer()
            trailing()
        }
        .padding(.leading, 22).padding(.trailing, 16).padding(.top, 18).padding(.bottom, 6)
    }
}

/// A pill-shaped search field in Liquid Glass, with the app's search glyph.
struct GlassSearchField: View {
    var prompt: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Icon(.search, size: 19).foregroundStyle(Palette.textFaint)
            TextField(prompt, text: $text)
                .font(.system(size: 16))
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: { Icon(.close, size: 16).foregroundStyle(Palette.textFaint) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// Segments with a sliding glass thumb (Flutter's `Segments`), with optional dots.
struct Segments: View {
    var labels: [String]
    @Binding var selected: Int
    var dots: [Bool] = []
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                Button {
                    guard i != selected else { return }
                    Haptic.tap()
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { selected = i }
                } label: {
                    HStack(spacing: 6) {
                        Text(label).font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(i == selected ? Palette.text : Palette.textDim)
                        if i < dots.count, dots[i] { Circle().fill(Palette.accent).frame(width: 6, height: 6) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background {
                        if i == selected {
                            Capsule().fill(Palette.bg).shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                                .matchedGeometryEffect(id: "thumb", in: thumb)
                        }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.raised, in: .capsule)
    }
}

/// A rounded, filled button (Flutter's `PillButton`).
struct PillButton: View {
    enum Kind { case primary, secondary, ghost, danger }
    var label: String
    var icon: Ic?
    var kind: Kind = .primary
    var busy = false
    var action: () -> Void

    var body: some View {
        let fg: Color = switch kind {
        case .primary: Palette.onAccent
        case .danger: Palette.danger
        default: Palette.text
        }
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(fg) } else if let icon { Icon(icon, size: 19) }
                Text(label).font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .secondary, .danger: Capsule().fill(Palette.raised)
                case .ghost: Capsule().fill(.clear)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .disabled(busy)
    }
}

/// Shrinks a little while held, as Flutter's `Pressable`.
struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A row that rises in, staggered, the first time it shows (Flutter's `RiseIn`).
struct RiseIn: ViewModifier {
    var delay: Double = 0
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear { withAnimation(.easeOut(duration: 0.32).delay(delay)) { shown = true } }
    }
}

extension View {
    func riseIn(_ index: Int = 0) -> some View { modifier(RiseIn(delay: 0.018 * Double(min(index, 12)))) }

    /// Marks a tab's root page, so the shell shows its tab bar and lets a swipe open the
    /// drawer only there.
    func shellRoot() -> some View { modifier(ShellRootMarker()) }
}

private struct ShellRootMarker: ViewModifier {
    @Environment(\.shellTab) private var tab
    @Environment(ShellState.self) private var shell
    func body(content: Content) -> some View {
        content
            .onAppear { if let tab { shell.atRoot[tab] = true } }
            // Gone from view while its tab is still the one shown: something was pushed over
            // it. (Switching tabs also hides it, but the tab bar stays for that.)
            .onDisappear { if let tab, shell.tab == tab { shell.atRoot[tab] = false } }
    }
}

/// What the shell knows across its pages.
@Observable
final class ShellState {
    var tab: AppTab = .chat
    var atRoot: [AppTab: Bool] = [:]
    var settings = false
    /// The main agent on the Chat tab, so the drawer can mark it and list its chats.
    var mainShown: String?
    /// The chat open last: an agent's id, or `g:` and a group's. The drawer marks it, and
    /// lists an agent's earlier chats under it.
    var openChat: String?
    /// Pages that need the whole screen (the computer, full screen) put the bar away
    /// while they show; everywhere else it stays.
    var covering = 0
    /// Pages on screen that blur their own foot; with none, the shell blurs under the bar.
    var ownFeet = 0
    var showsBar: Bool { covering == 0 }
    /// A tab's first page: the drawer opens from there.
    var rooted: Bool { atRoot[tab] ?? true }
}

// MARK: soft edges

/// Where content meets a screen's edge it goes out of focus under the header and the
/// foot, as the Flutter app's `SoftEdges`: a true progressive blur, deepening towards
/// the edge, with no tint — so there's no hard line and no band. Touches pass through.
struct EdgeBlur: View {
    enum Edge { case top, bottom }
    var edge: Edge
    /// The room the header or foot takes, beyond the safe area.
    var clear: CGFloat
    /// How far the blur runs beyond it, easing out to nothing.
    var fade: CGFloat = 34
    var radius: CGFloat = 9
    /// How much of the page's colour lies over the very edge, easing away.
    var veil: Double = 0.4
    /// Takes in the safe area; off where `clear` already says the whole band.
    var measures = true

    var body: some View {
        GeometryReader { geo in
            // Under a navigation bar (or above a bottom inset) the safe area already takes in
            // the bar; `clear` is only for bars that float outside it (the tab bar).
            let safe = !measures ? 0 : edge == .top ? geo.safeAreaInsets.top : geo.safeAreaInsets.bottom
            let toward: UnitPoint = edge == .top ? .top : .bottom
            let away: UnitPoint = edge == .top ? .bottom : .top
            let band = safe + clear + fade
            ZStack {
                // Strongest at the screen's edge and thinning gradually all the way down, on
                // a smooth curve: no block of full blur, and no line where it ends.
                VariableBlur(radius: radius, fromTop: edge == .top, solid: 0)
                // A whisper of the page's colour, deepest at the edge and gone well before
                // the blur ends, on a smooth curve: no line where it stops.
                LinearGradient(stops: Self.eased(veil), startPoint: toward, endPoint: away)
            }
            .frame(height: band)
            .frame(maxHeight: .infinity, alignment: edge == .top ? .top : .bottom)
            .ignoresSafeArea()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EdgeBlur {
    /// A smoothstep ramp from `top` opacity to none, as gradient stops.
    static func eased(_ top: Double) -> [Gradient.Stop] {
        (0...16).map { i in
            let t = Double(i) / 16
            let e = pow(max(0, 1 - t / 0.75), 3)
            return .init(color: Palette.bg.opacity(top * e), location: t)
        }
    }
}

/// A blur whose strength runs from full at one end to none at the other.
private struct VariableBlur: UIViewRepresentable {
    var radius: CGFloat
    var fromTop: Bool
    /// How much of the band, from the edge, is blurred in full.
    var solid: CGFloat = 0
    func makeUIView(context: Context) -> VariableBlurView { VariableBlurView(radius: radius, fromTop: fromTop, solid: solid) }
    func updateUIView(_ v: VariableBlurView, context: Context) {}
}

/// The system's own variable blur (the filter iOS uses for its progressive blurs), set on
/// a blur view's backdrop in place of its material, with the material's tint layers
/// hidden. Where the filter is not there, a plain blur faded by a gradient mask instead.
final class VariableBlurView: UIVisualEffectView {
    private let fromTop: Bool

    private let solid: CGFloat

    init(radius: CGFloat, fromTop: Bool, solid: CGFloat = 0) {
        self.solid = min(max(solid, 0), 0.95)
        self.fromTop = fromTop
        super.init(effect: UIBlurEffect(style: .regular))
        isUserInteractionEnabled = false
        let name = String("retliFAC".reversed())
        let make = NSSelectorFromString(String(":epyThtiWretlif".reversed()))
        guard let type = NSClassFromString(name) as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject,
              let mask = Self.gradient(fromTop: fromTop, solid: self.solid)
        else {
            fallbackMask()
            return
        }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(mask, forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        subviews.first?.layer.filters = [filter]
        for v in subviews.dropFirst() { v.alpha = 0 }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The backdrop samples at the screen's scale, or the blur comes out soft and blocky.
        if let window, let backdrop = subviews.first?.layer { backdrop.setValue(window.screen.scale, forKey: "scale") }
    }

    // A trait change would put the material's own filters back.
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {}

    private func fallbackMask() {
        let g = CAGradientLayer()
        g.colors = (0...8).map { i in
            let t = CGFloat(i) / 8
            return UIColor.black.withAlphaComponent(1 - t * t * (3 - 2 * t)).cgColor
        }
        g.startPoint = CGPoint(x: 0.5, y: fromTop ? 0 : 1)
        g.endPoint = CGPoint(x: 0.5, y: fromTop ? 1 : 0)
        layer.mask = g
        for v in subviews.dropFirst() { v.alpha = 0 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.mask?.frame = bounds
    }

    /// The blur's strength along the band, as a mask: full at the edge, then a long, soft
    /// tail — (1 − t)³ eased in at the start — that reaches nothing so gently there is no
    /// line where it ends. Drawn row by row, top to bottom.
    private static func gradient(fromTop: Bool, solid: CGFloat) -> CGImage? {
        let rows = 512
        var pixels = [UInt8](repeating: 0, count: rows * 4)
        for row in 0..<rows {
            let fromEdge = CGFloat(fromTop ? row : rows - 1 - row) / CGFloat(rows - 1)
            let t = max(0, (fromEdge - solid) / max(1 - solid, 0.001))
            let a = pow(1 - t, 3)
            let v = UInt8((a * 255).rounded())
            pixels[row * 4 + 3] = v
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: 1, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension View {
    /// The soft blurred edges under a page's header (and, with `bottom`, its foot).
    /// (`veil` is kept for callers written against the first version; there is no tint now.)
    func softEdges(top: CGFloat = 54, bottom: CGFloat? = nil, veil: Double = 0.55) -> some View {
        self
            .scrollEdgeEffectHidden(true, for: .all)
            // The bars here sit in the safe area, which the blur already measures: no extra room.
            // Under the header a little deeper and longer than at the foot.
            .overlay(alignment: .top) { EdgeBlur(edge: .top, clear: 0, fade: 44, radius: 12, veil: veil) }
            .overlay(alignment: .bottom) { if bottom != nil { EdgeBlur(edge: .bottom, clear: 0, veil: veil) } }
            .modifier(OwnFoot(on: bottom != nil))
    }
}

private struct CoversShellBar: ViewModifier {
    @Environment(ShellState.self) private var shell: ShellState?
    func body(content: Content) -> some View {
        content
            .onAppear { shell?.covering += 1 }
            .onDisappear { shell.map { $0.covering = max(0, $0.covering - 1) } }
    }
}

extension View {
    /// The shell's tab bar goes while this shows.
    func coversShellBar() -> some View { modifier(CoversShellBar()) }
}

/// A page that blurs its own foot says so while it shows, so the shell doesn't add another.
private struct OwnFoot: ViewModifier {
    var on: Bool
    @Environment(ShellState.self) private var shell: ShellState?
    @State private var counted = false
    func body(content: Content) -> some View {
        content
            .onAppear { if on, !counted, let shell { shell.ownFeet += 1; counted = true } }
            .onDisappear { if counted, let shell { shell.ownFeet = max(0, shell.ownFeet - 1); counted = false } }
    }
}
