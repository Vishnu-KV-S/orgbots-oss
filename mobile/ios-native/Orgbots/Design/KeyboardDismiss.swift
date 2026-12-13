import SwiftUI
import UIKit

/// The keyboard goes away at a tap anywhere but a text field, all over the app: search
/// bars, sheets, forms. One tap watcher on the window, which never takes a tap from what
/// it lands on. A place that types without a field of its own under the finger (a chat's
/// composer and its buttons, the live screen while you drive it) keeps the keyboard with
/// `.keepsKeyboard()`.
struct KeyboardDismisser: UIViewRepresentable {
    func makeUIView(context: Context) -> Installer { Installer() }
    func updateUIView(_ view: Installer, context: Context) {}

    final class Installer: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            guard let window, !(window.gestureRecognizers ?? []).contains(where: { $0 is KeyboardTap }) else { return }
            window.addGestureRecognizer(KeyboardTap())
        }
    }
}

/// Places that keep the keyboard, in window coordinates, each with a view of its own in
/// the place, to tell which window it is in and whether a sheet now covers it.
@MainActor
enum KeyboardKeepers {
    struct Keeper {
        var frame: CGRect = .zero
        weak var anchor: UIView?
    }
    static var keepers: [UUID: Keeper] = [:]

    /// Whether a tap at `point` in `window` lands on a place that keeps the
    /// keyboard: one in that window, not under a sheet presented over it.
    static func keeps(_ point: CGPoint, in window: UIWindow?) -> Bool {
        let top = topPresented(window)
        return keepers.values.contains { k in
            guard let anchor = k.anchor, anchor.window === window, k.frame.contains(point) else { return false }
            // A sheet is up: only a keeper inside it counts (the touch is on the sheet).
            if let top, !anchor.isDescendant(of: top) { return false }
            return true
        }
    }

    private static func topPresented(_ window: UIWindow?) -> UIView? {
        guard let root = window?.rootViewController else { return nil }
        var vc = root
        while let next = vc.presentedViewController, !next.isBeingDismissed { vc = next }
        return vc === root ? nil : vc.view
    }
}

private final class KeyboardTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private var shown = false
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(tapped))
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shown = true }
            },
            center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shown = false }
            },
        ]
    }

    @objc private func tapped() { view?.endEditing(true) }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard shown else { return false }
        // A field itself (or inside one): it is what is being typed in.
        var v = touch.view
        while let at = v {
            if at is UITextField || at is UITextView || at is UISearchBar { return false }
            v = at.superview
        }
        return !KeyboardKeepers.keeps(touch.location(in: nil), in: touch.window)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private struct KeepsKeyboard: ViewModifier {
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content
            .background(KeeperAnchor(id: id).allowsHitTesting(false))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { KeyboardKeepers.keepers[id, default: .init()].frame = $0 }
            .onDisappear { KeyboardKeepers.keepers[id] = nil }
    }
}

/// An empty view in the keeper's place, so the tap watcher can tell its window and
/// whether a sheet sits over it.
private struct KeeperAnchor: UIViewRepresentable {
    var id: UUID
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        KeyboardKeepers.keepers[id, default: .init()].anchor = v
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        KeyboardKeepers.keepers[id, default: .init()].anchor = v
    }
}

extension View {
    /// A tap here leaves the keyboard up.
    func keepsKeyboard() -> some View { modifier(KeepsKeyboard()) }
}
