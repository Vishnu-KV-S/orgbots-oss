import SwiftUI

/// Something went wrong loading a screen: what, and a way to try again.
struct ErrorState: View {
    var message: String
    var retry: (() async -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label { Text("Couldn’t load") } icon: { Icon(.warningCircle, size: 34) }
        } description: {
            Text(message)
        } actions: {
            if let retry {
                Button("Try again") { Task { await retry() } }
                    .buttonStyle(.glass)
            }
        }
    }
}

/// A spinner in the middle of the page.
struct LoadingState: View {
    var body: some View { ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

/// A button whose action is async: it shows a spinner while running, and is disabled.
struct AsyncButton<Label: View>: View {
    var role: ButtonRole?
    var action: () async -> Void
    @ViewBuilder var label: () -> Label
    @State private var running = false

    init(role: ButtonRole? = nil, action: @escaping () async -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.role = role
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(role: role) {
            guard !running else { return }
            running = true
            Task {
                await action()
                running = false
            }
        } label: {
            ZStack {
                label().opacity(running ? 0 : 1)
                if running { ProgressView() }
            }
        }
        .disabled(running)
    }
}

extension AsyncButton where Label == Text {
    init(_ title: String, role: ButtonRole? = nil, action: @escaping () async -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }
}

/// The app's toasts: one short line over the foot of the screen, with an optional action.
struct ToastHost: ViewModifier {
    @Environment(Session.self) private var session

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = session.toast {
                HStack(spacing: 12) {
                    Text(toast.text).font(.subheadline).lineLimit(3).foregroundStyle(Palette.text)
                    if let action = toast.action {
                        Button(action.label) {
                            action.run()
                            session.toast = nil
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 20)
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
                .task(id: toast.id) {
                    try? await Task.sleep(for: .seconds(toast.action == nil ? 3 : 5))
                    withAnimation(.smooth) { if session.toast?.id == toast.id { session.toast = nil } }
                }
                .onTapGesture { withAnimation(.smooth) { session.toast = nil } }
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.2), value: session.toast)
    }
}

extension View {
    func toasts() -> some View { modifier(ToastHost()) }
}

/// A small coloured dot that marks a live state (working, unread, waiting).
struct StatusDot: View {
    var color: Color
    var pulsing = false
    @State private var on = false

    var body: some View {
        Circle().fill(color).frame(width: 9, height: 9)
            .overlay {
                if pulsing {
                    Circle().stroke(color, lineWidth: 2).scaleEffect(on ? 2.2 : 1).opacity(on ? 0 : 0.7)
                        .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: on)
                        .onAppear { on = true }
                }
            }
    }
}

/// A rounded tag: a role, a kind, a status.
struct Tag: View {
    var text: String
    var color: Color = Palette.textDim
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).textCase(.uppercase).tracking(0.5)
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.12), in: .capsule)
    }
}

/// A notice in a card: a warning or an explanation over a form.
struct Notice: View {
    var text: String
    var symbol = "exclamationmark.triangle"
    var body: some View {
        Label { Text(text).font(.footnote) } icon: { Image(systemName: symbol) }
            .foregroundStyle(Palette.textDim)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
    }
}

/// A person's initial in a circle, for members and people in lists.
struct InitialAvatar: View {
    var name: String
    var size: CGFloat = 32
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(Palette.text)
            .frame(width: size, height: size)
            .background(Palette.raised, in: .circle)
    }
}

/// Run an API call from a view, turning a failure into a toast.
@MainActor
func attempt(_ session: Session, _ what: String = "Couldn’t do that", _ work: () async throws -> Void) async {
    do { try await work() } catch is CancellationError {} catch {
        session.say("\(what): \(error.localizedDescription)")
    }
}

/// Puts the keyboard away, whatever has it.
@MainActor
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Light haptics, as the Flutter app's `tap()`.
@MainActor
enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func heavy() { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

// MARK: solid sheets

extension View {
    /// A sheet on a solid ground, not see-through glass: the app's every pop-up uses this.
    func solidSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                   @ViewBuilder content: @escaping () -> Content) -> some View
    {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().presentationBackground(Palette.sheetGround)
        }
    }

    func solidSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                       @ViewBuilder content: @escaping (Item) -> Content) -> some View
    {
        sheet(item: item, onDismiss: onDismiss) { value in
            content(value).presentationBackground(Palette.sheetGround)
        }
    }
}

extension Palette {
    /// A pop-up's ground: solid, a shade off the page so it reads as lifted.
    static let sheetGround = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x111318) : UIColor(hex: 0xFBFBFD) })
}
