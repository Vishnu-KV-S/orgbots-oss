import SwiftUI
import UIKit

// The tab bar's selection is the system's own Liquid Glass lens. iOS 26 gives that lens —
// the bubbly glass that swells on touch, refracts what it passes over (fringe and all) and
// stretches as it is dragged — only to the tab bar and the segmented control. So, as
// ChatGPT's bar and the FabBar package (MIT, github.com/ryanashcraft/FabBar) do, this is a
// segmented control with the app's icons as its segments and its own grey track hidden:
// no bar behind the icons, only the lens.

/// The tab bar: the four tabs' icons, and the system's glass lens on the one in view.
struct LiquidTabBar: UIViewRepresentable {
    var selected: AppTab
    var onSelect: (AppTab) -> Void
    /// Where the finger is along the bar, in tabs (0 … 3), while it is down; nil once lifted.
    var onScrub: (CGFloat?) -> Void = { _ in }

    static let tabs: [(AppTab, Ic, String)] = [(.chat, .chat, "Chats"), (.projects, .projects, "Projects"), (.files, .files, "Files"), (.agents, .settingsOutlined, "Control center")]

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeUIView(context: Context) -> LensSegmentedControl {
        let control = LensSegmentedControl(items: Self.tabs.map { Self.face(of: $0.1, selected: false) })
        control.showsLargeContentViewer = false
        control.selectedSegmentIndex = Self.tabs.firstIndex { $0.0 == selected } ?? 0
        Self.paint(control)
        control.selectedSegmentTintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.label.withAlphaComponent(0.15) : UIColor.label.withAlphaComponent(0.08) }
        control.tintColor = UIColor(Palette.text)
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        control.onScrub = onScrub
        control.onCommit = { i in context.coordinator.onSelect(LiquidTabBar.tabs[i].0) }
        control.onSelected = { Self.paint(control) }
        return control
    }

    /// The tab in view filled, the others in bold outline: each change a short cross-fade
    /// of that icon alone, so the lens moving over them isn't touched.
    static func paint(_ control: LensSegmentedControl) {
        for (i, tab) in tabs.enumerated() {
            let image = face(of: tab.1, selected: i == control.selectedSegmentIndex)
            image.accessibilityLabel = tab.2
            guard let old = control.imageForSegment(at: i), old !== image else {
                if control.imageForSegment(at: i) == nil { control.setImage(image, forSegmentAt: i) }
                continue
            }
            if control.window != nil, let shown = imageView(showing: old, in: control) {
                UIView.transition(with: shown, duration: 0.28, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
                    shown.image = image
                    control.setImage(image, forSegmentAt: i)
                }
            } else {
                control.setImage(image, forSegmentAt: i)
            }
        }
    }

    /// A tab's icon: the one in view filled, in the text's colour; the others in outline,
    /// quieter. Each made once, so a repaint can tell an image is already showing.
    private static var faces: [String: UIImage] = [:]
    static func face(of icon: Ic, selected: Bool) -> UIImage {
        let key = "\(icon.glyph)|\(selected)"
        if let made = faces[key] { return made }
        let made = selected
            ? icon.image(size: 22, weight: .fill).withTintColor(UIColor(Palette.text), renderingMode: .alwaysOriginal)
            : icon.image(size: 22, weight: .regular).withTintColor(UIColor(Palette.textDim).withAlphaComponent(0.8), renderingMode: .alwaysOriginal)
        faces[key] = made
        return made
    }

    /// The control's own view drawing a segment's image.
    private static func imageView(showing image: UIImage, in view: UIView) -> UIImageView? {
        for sub in view.subviews {
            if let iv = sub as? UIImageView, iv.image === image { return iv }
            if let found = imageView(showing: image, in: sub) { return found }
        }
        return nil
    }

    func updateUIView(_ control: LensSegmentedControl, context: Context) {
        context.coordinator.onSelect = onSelect
        control.onScrub = onScrub
        let index = Self.tabs.firstIndex { $0.0 == selected } ?? 0
        if control.selectedSegmentIndex != index && !control.isTracking { control.selectedSegmentIndex = index }
        // A touch can move the selection without the setter: the fill follows the tab in view.
        Self.paint(control)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LensSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 46)
    }

    final class Coordinator: NSObject {
        var onSelect: (AppTab) -> Void
        init(onSelect: @escaping (AppTab) -> Void) { self.onSelect = onSelect }
        @objc func changed(_ control: UISegmentedControl) {
            guard LiquidTabBar.tabs.indices.contains(control.selectedSegmentIndex) else { return }
            onSelect(LiquidTabBar.tabs[control.selectedSegmentIndex].0)
        }
    }
}

/// A segmented control that shows only its segments' icons and the selection lens: its
/// own track (the plain image views directly inside it) is hidden, and the lens moves as
/// soon as a segment is touched — the change itself is sent when the finger lifts.
final class LensSegmentedControl: UISegmentedControl, UIGestureRecognizerDelegate {
    var onScrub: ((CGFloat?) -> Void)?
    /// The tab the finger lifted on.
    var onCommit: ((Int) -> Void)?
    /// Called whenever the selected segment changes, by touch or by code.
    var onSelected: (() -> Void)?

    override var selectedSegmentIndex: Int {
        didSet { if oldValue != selectedSegmentIndex { onSelected?() } }
    }

    /// Watches the finger for the page to follow — alongside the control's own handling,
    /// never instead of it: it cancels and delays no touches.
    private lazy var watcher: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(watched(_:)))
        g.minimumPressDuration = 0
        g.allowableMovement = .greatestFiniteMagnitude
        g.cancelsTouchesInView = false
        g.delaysTouchesBegan = false
        g.delaysTouchesEnded = false
        g.delegate = self
        return g
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if watcher.view == nil { addGestureRecognizer(watcher) }
    }

    /// A tap is a tap: the page follows, and the label shows, only once the finger has been
    /// held a moment or has moved.
    private var startAt: CGFloat = 0
    private var scrubbing = false
    private var hold: DispatchWorkItem?

    private func at(_ g: UIGestureRecognizer) -> CGFloat {
        guard numberOfSegments > 0, bounds.width > 0 else { return CGFloat(selectedSegmentIndex) }
        let x = g.location(in: self).x / (bounds.width / CGFloat(numberOfSegments)) - 0.5
        return min(CGFloat(numberOfSegments - 1), max(0, x))
    }

    @objc private func watched(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            startAt = at(g)
            scrubbing = false
            hold?.cancel()
            let work = DispatchWorkItem { [weak self, weak g] in
                guard let self, let g, g.state == .began || g.state == .changed else { return }
                self.scrubbing = true
                self.onScrub?(self.at(g))
            }
            hold = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        case .changed:
            let x = at(g)
            if !scrubbing && abs(x - startAt) > 0.18 { scrubbing = true }
            if scrubbing { onScrub?(x) }
        case .ended:
            hold?.cancel()
            // Where the finger lifts is the tab: the control's own drag doesn't report it.
            guard numberOfSegments > 0, bounds.width > 0 else { onScrub?(nil); return }
            let i = min(numberOfSegments - 1, max(0, Int(g.location(in: self).x / (bounds.width / CGFloat(numberOfSegments)))))
            if selectedSegmentIndex != i { selectedSegmentIndex = i }
            onCommit?(i)
            scrubbing = false
            onScrub?(nil)
        default:
            hold?.cancel()
            scrubbing = false
            onScrub?(nil)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }

    private func position(_ touch: UITouch) -> CGFloat {
        guard numberOfSegments > 0, bounds.width > 0 else { return CGFloat(selectedSegmentIndex) }
        let x = touch.location(in: self).x / (bounds.width / CGFloat(numberOfSegments)) - 0.5
        return min(CGFloat(numberOfSegments - 1), max(0, x))
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        hideTrack()
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        hideTrack()
    }

    private func hideTrack() {
        for subview in subviews where subview is UIImageView { subview.alpha = 0 }
    }

}

/// A small bar of choices on the same glass lens as the tab bar: each with its icon over
/// its name. A tap chooses where it lands; a slide carries the choice along under the
/// finger (`onScrub`), and lifting keeps where it is.
struct LensBar: UIViewRepresentable {
    var items: [(icon: Ic, title: String)]
    var selected: Int
    var onSelect: (Int) -> Void
    var onScrub: (CGFloat?) -> Void = { _ in }
    /// Names only, no icons: a bar of its own at the top, not another tab bar.
    var namesOnly = false
    var height: CGFloat = 50

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeUIView(context: Context) -> LensSegmentedControl {
        let control = LensSegmentedControl(items: items.map { namesOnly ? Self.name($0.title) : Self.face($0.icon, $0.title) })
        for (i, item) in items.enumerated() { control.imageForSegment(at: i)?.accessibilityLabel = item.title }
        // The tab bar's lens shows icons with their names; the project page's bar, names
        // alone, offers them large to those who need it.
        control.showsLargeContentViewer = namesOnly
        if namesOnly { control.largeContentTitle = items.indices.contains(selected) ? items[selected].title : nil }
        control.selectedSegmentIndex = selected
        control.selectedSegmentTintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.label.withAlphaComponent(0.15) : UIColor.label.withAlphaComponent(0.08) }
        control.tintColor = UIColor(Palette.text)
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        control.onScrub = onScrub
        control.onCommit = { context.coordinator.onSelect($0) }
        return control
    }

    func updateUIView(_ control: LensSegmentedControl, context: Context) {
        context.coordinator.onSelect = onSelect
        control.onScrub = onScrub
        if control.selectedSegmentIndex != selected && !control.isTracking { control.selectedSegmentIndex = selected }
        if namesOnly { control.largeContentTitle = items.indices.contains(selected) ? items[selected].title : nil }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LensSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: height)
    }

    final class Coordinator: NSObject {
        var onSelect: (Int) -> Void
        init(onSelect: @escaping (Int) -> Void) { self.onSelect = onSelect }
        @objc func changed(_ control: UISegmentedControl) { onSelect(control.selectedSegmentIndex) }
    }

    /// The name alone, as a template image (so the lens treats it as the icons are).
    private static func name(_ title: String) -> UIImage {
        // At the reader's text size, up to what the bar has room for.
        let font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 14.5, weight: .semibold), maximumPointSize: 19)
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: UIColor.black])
        let size = CGSize(width: ceil(text.size().width), height: ceil(text.size().height))
        return UIGraphicsImageRenderer(size: size).image { _ in text.draw(at: .zero) }.withRenderingMode(.alwaysTemplate)
    }

    /// The icon over its name, drawn as one template image (a segment shows one or the other).
    private static func face(_ icon: Ic, _ title: String) -> UIImage {
        let glyph = icon.image(size: 19, weight: .regular)
        let font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: UIColor.black])
        let textSize = text.size()
        let size = CGSize(width: max(glyph.size.width, ceil(textSize.width)), height: glyph.size.height + 2 + ceil(textSize.height))
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            glyph.withTintColor(.black).draw(at: CGPoint(x: (size.width - glyph.size.width) / 2, y: 0))
            text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: glyph.size.height + 2))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
