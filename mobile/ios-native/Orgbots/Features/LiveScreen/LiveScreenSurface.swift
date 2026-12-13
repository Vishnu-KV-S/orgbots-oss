import SwiftUI
import UIKit

/// The picture, fitted and zoomable, and what a finger on it does. Watching, it only
/// zooms and pans (twice to look closer, twice again to see it all). In control, a tap
/// clicks (twice quickly for a double click), a hold right-clicks, one finger drags, two
/// scroll — or zoom, when they pinch. Input is in the picture's own pixels: the bot's
/// 1280×800 viewport.
struct LiveScreenSurface: UIViewRepresentable {
    var image: UIImage?
    var human: Bool
    var onInput: ([Json]) -> Void

    func makeUIView(context: Context) -> LiveScreenCanvas {
        let view = LiveScreenCanvas()
        view.onInput = onInput
        return view
    }

    func updateUIView(_ view: LiveScreenCanvas, context: Context) {
        view.onInput = onInput
        view.human = human
        if view.imageView.image !== image { view.imageView.image = image }
        view.accessibilityLabel = human ? "The agent’s screen — you have control" : "The agent’s screen"
    }
}

final class LiveScreenCanvas: UIView, UIGestureRecognizerDelegate {
    let imageView = UIImageView()
    var onInput: ([Json]) -> Void = { _ in }
    var human = false {
        didSet {
            guard human != oldValue else { return }
            zoomTap.isEnabled = !human
            tap.isEnabled = human
            hold.isEnabled = human
        }
    }

    // The zoom: a point p of the fitted picture is drawn at p * scale + offset.
    private var scale: CGFloat = 1
    private var offset: CGPoint = .zero

    // A gesture in progress.
    private var dragging = false
    private var zooming = false
    private var lastPinch: CGFloat = 1
    private var lastFocal: CGPoint = .zero
    private var lastPan: CGPoint = .zero

    // The last click, to make the next one a double click.
    private var lastClick = Date.distantPast
    private var lastClickAt = CGPoint.zero
    private var clicks = 0

    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    private lazy var zoomTap: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(zoomTapped))
        g.numberOfTapsRequired = 2
        return g
    }()
    private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
    private lazy var drag: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        g.maximumNumberOfTouches = 1
        return g
    }()
    private lazy var scroll: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        g.minimumNumberOfTouches = 2
        g.maximumNumberOfTouches = 2
        return g
    }()
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .image
        imageView.contentMode = .scaleAspectFit
        imageView.layer.anchorPoint = .zero
        imageView.layer.magnificationFilter = .trilinear
        addSubview(imageView)
        for g in [tap, zoomTap, hold, drag, scroll, pinch] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        tap.isEnabled = false
        hold.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.bounds = CGRect(origin: .zero, size: bounds.size)
        imageView.layer.position = .zero
        clamp()
    }

    /// Watching a picture that isn't zoomed, a drag is the page's own scroll.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === drag || g === scroll { return human || scale > 1.001 }
        return super.gestureRecognizerShouldBegin(g)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === pinch && other === scroll) || (g === scroll && other === pinch)
    }

    // MARK: where a finger is on the bot's screen

    private var pictureSize: CGSize {
        guard let image = imageView.image else { return CGSize(width: viewportWidth, height: viewportHeight) }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    /// The bot's screen pixel under a point of this view, or nil off the picture.
    private func onScreen(_ local: CGPoint) -> CGPoint? {
        guard imageView.image != nil, bounds.width > 0, bounds.height > 0 else { return nil }
        let scene = CGPoint(x: (local.x - offset.x) / scale, y: (local.y - offset.y) / scale)
        let size = pictureSize
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        let rect = CGRect(x: (bounds.width - size.width * fit) / 2, y: (bounds.height - size.height * fit) / 2,
                          width: size.width * fit, height: size.height * fit)
        let x = (scene.x - rect.minX) / rect.width * size.width
        let y = (scene.y - rect.minY) / rect.height * size.height
        if x < 0 || y < 0 || x > size.width || y > size.height { return nil }
        return CGPoint(x: min(max(x, 0), size.width - 1).rounded(), y: min(max(y, 0), size.height - 1).rounded())
    }

    private func at(_ p: CGPoint) -> Json { ["x": .number(p.x), "y": .number(p.y)] }

    private func event(_ kind: String, _ p: CGPoint, _ extra: Json = [:]) -> Json {
        var e: Json = ["kind": .string(kind)]
        e.merge(at(p)) { $1 }
        e.merge(extra) { $1 }
        return e
    }

    private func click(_ local: CGPoint, button: String = "left") {
        guard let p = onScreen(local) else { return }
        let now = Date.now
        let again = button == "left" && now.timeIntervalSince(lastClick) < 0.35 && hypot(p.x - lastClickAt.x, p.y - lastClickAt.y) < 24
        clicks = again ? (clicks % 3) + 1 : 1
        lastClick = now
        lastClickAt = p
        UISelectionFeedbackGenerator().selectionChanged()
        let press: Json = ["button": .string(button), "clicks": .number(Double(clicks))]
        onInput([event("move", p), event("down", p, press), event("up", p, press)])
    }

    // MARK: zoom

    private func zoom(by factor: CGFloat, around focal: CGPoint) {
        let next = min(max(scale * factor, 1), 5)
        let f = next / scale
        offset = CGPoint(x: focal.x - (focal.x - offset.x) * f, y: focal.y - (focal.y - offset.y) * f)
        scale = next
        clamp()
    }

    private func pan(by delta: CGPoint) {
        offset.x += delta.x
        offset.y += delta.y
        clamp()
    }

    /// Keeps the zoomed picture covering its box: no panning off into nothing.
    private func clamp() {
        if scale <= 1.001 {
            scale = 1
            offset = .zero
        } else {
            offset.x = min(max(offset.x, bounds.width * (1 - scale)), 0)
            offset.y = min(max(offset.y, bounds.height * (1 - scale)), 0)
        }
        imageView.transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: offset.x, ty: offset.y)
    }

    // MARK: gestures

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if human { click(g.location(in: self)) }
    }

    @objc private func zoomTapped(_ g: UITapGestureRecognizer) {
        guard !human else { return }
        UIView.animate(withDuration: 0.25) {
            if self.scale > 1.01 {
                self.scale = 1
                self.clamp()
            } else {
                self.zoom(by: 2.2, around: g.location(in: self))
            }
        }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        if human && g.state == .began { click(g.location(in: self), button: "right") }
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        let here = g.location(in: self)
        if !human {
            // Watching: pan the zoomed picture.
            let t = g.translation(in: self)
            pan(by: t)
            g.setTranslation(.zero, in: self)
            return
        }
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let from = CGPoint(x: here.x - t.x, y: here.y - t.y)
            guard let start = onScreen(from) else { return }
            dragging = true
            onInput([event("move", start), event("down", start, ["button": "left", "clicks": 1])])
            if let p = onScreen(here) { onInput([event("move", p)]) }
        case .changed:
            if dragging, let p = onScreen(here) { onInput([event("move", p)]) }
        default:
            if dragging, let p = onScreen(here) ?? onScreen(lastPan) {
                onInput([event("up", p, ["button": "left", "clicks": 1])])
            }
            dragging = false
        }
        lastPan = here
    }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        let focal = g.location(in: self)
        if g.state == .began { lastFocal = focal }
        let delta = CGPoint(x: focal.x - lastFocal.x, y: focal.y - lastFocal.y)
        lastFocal = focal
        if zooming || !human {
            pan(by: delta)
            return
        }
        // A finger's travel, as the page would scroll under it.
        if let p = onScreen(focal), delta != .zero {
            onInput([event("wheel", p, ["dx": .number(-delta.x * 2.5), "dy": .number(-delta.y * 2.5)])])
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            lastPinch = 1
            zooming = false
        case .changed:
            if !zooming && abs(g.scale - 1) <= 0.06 { return }
            zooming = true
            zoom(by: g.scale / lastPinch, around: g.location(in: self))
            lastPinch = g.scale
        default:
            zooming = false
        }
    }
}

/// The phone's keyboard, typing into the bot's page as you go: every character as
/// typed, Delete as Backspace and Return as Enter.
struct LiveKeyCatcher: UIViewRepresentable {
    @Binding var typing: Bool
    var onType: (String) -> Void
    var onKey: (String) -> Void

    func makeUIView(context: Context) -> LiveKeyView {
        let v = LiveKeyView()
        v.onResign = { typing = false }
        return v
    }

    func updateUIView(_ v: LiveKeyView, context: Context) {
        v.onType = onType
        v.onKey = onKey
        v.onResign = { if typing { typing = false } }
        if typing && !v.isFirstResponder {
            DispatchQueue.main.async { v.becomeFirstResponder() }
        } else if !typing && v.isFirstResponder {
            v.resignFirstResponder()
        }
    }
}

final class LiveKeyView: UIView, UIKeyInput {
    var onType: (String) -> Void = { _ in }
    var onKey: (String) -> Void = { _ in }
    var onResign: () -> Void = {}

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var returnKeyType: UIReturnKeyType = .send
    var keyboardType: UIKeyboardType = .default

    override var canBecomeFirstResponder: Bool { true }
    // Always "something there", so Delete on an empty page still arrives.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        if text == "\n" {
            onKey("Enter")
        } else {
            onType(text)
        }
    }

    func deleteBackward() { onKey("Backspace") }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { onResign() }
        return done
    }
}
