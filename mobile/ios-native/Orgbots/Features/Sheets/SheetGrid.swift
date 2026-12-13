import SwiftUI
import UIKit

// MARK: addresses

/// The sheet's limits (`domain/sheets.py`): 10,000 rows by 200 columns (A to GR).
let sheetMaxRows = 10_000
let sheetMaxCols = 200

/// A column's letters from its 0-based index: 0 → A, 26 → AA.
func sheetColumnLetter(_ col: Int) -> String {
    var n = col + 1
    var letters: [Character] = []
    while n > 0 {
        let m = (n - 1) % 26
        letters.append(Character(UnicodeScalar(UInt8(65 + m))))
        n = (n - 1) / 26
    }
    return String(letters.reversed())
}

/// A cell's address from its 0-based row and column: (4, 1) → B5.
func sheetCellRef(_ row: Int, _ col: Int) -> String { "\(sheetColumnLetter(col))\(row + 1)" }

/// A cell's 0-based row and column from its address, or nil when it isn't one.
func sheetParseCellRef(_ ref: String) -> (row: Int, col: Int)? {
    var col = 0
    var i = ref.startIndex
    while i < ref.endIndex, let a = ref[i].asciiValue {
        if a >= 65 && a <= 90 { col = col * 26 + Int(a - 64) } else if a >= 97 && a <= 122 { col = col * 26 + Int(a - 96) } else { break }
        i = ref.index(after: i)
    }
    if i == ref.startIndex || i == ref.endIndex { return nil }
    guard let row = Int(ref[i...]), row >= 1 else { return nil }
    return (row - 1, col - 1)
}

private func sheetHex(_ s: String) -> UIColor? {
    let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
    return UIColor(hex: v)
}

/// Phosphor glyphs the shared set has no name for (the same font, by codepoint).
extension Ic {
    static let sheetUnderline = Ic(0xE5C4) // text-underline
    static let sheetAlignLeft = Ic(0xE484) // text-align-left
    static let sheetAlignCenter = Ic(0xE480) // text-align-center
    static let sheetAlignRight = Ic(0xE486) // text-align-right
    static let sheetPaintbrush = Ic(0xE6F0) // paint-brush
    static let sheetPaintBucket = Ic(0xE392) // paint-bucket
    static let sheetCircleSlash = Ic(0xE3DE) // prohibit
    static let sheetType = Ic(0xE48A) // text-t
}

/// A Phosphor glyph as a template image, for a UIKit menu (which shows only images).
func sheetMenuImage(_ icon: Ic, size: CGFloat = 22) -> UIImage? {
    guard let font = UIFont(name: Icon.fontName, size: size) else { return nil }
    let glyph = NSAttributedString(string: icon.glyph, attributes: [.font: font, .foregroundColor: UIColor.black])
    let box = CGSize(width: size, height: size)
    let image = UIGraphicsImageRenderer(size: box).image { _ in
        let s = glyph.size()
        glyph.draw(at: CGPoint(x: (box.width - s.width) / 2, y: (box.height - s.height) / 2))
    }
    return image.withRenderingMode(.alwaysTemplate)
}

/// A colour's swatch, for the text and fill menus.
func sheetSwatch(_ color: UIColor, size: CGFloat = 18) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
        color.setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: size - 2, height: size - 2))
    }
    .withRenderingMode(.alwaysOriginal)
}

// MARK: what the grid can be asked to do

/// What a long press on a cell offers.
enum SheetCellAction {
    case edit, clear
    case bold, italic, underline
    case align(String?)
    case number(String)
    case color(String?), fill(String?)
    case sortAscending, sortDescending
    case rowAbove, rowBelow, rowDelete
    case columnLeft, columnRight, columnDelete
    case wider, narrower, defaultWidth
    case freeze, unfreeze
}

/// Colours offered for text and fill: quiet ones, readable in light and dark.
let sheetTextColors: [(String, String)] = [
    ("Red", "#d93025"), ("Orange", "#e8710a"), ("Yellow", "#f9ab00"), ("Green", "#188038"),
    ("Blue", "#1a73e8"), ("Purple", "#9334e6"), ("Grey", "#5f6368"),
]
let sheetFillColors: [(String, String)] = [
    ("Red", "#fce8e6"), ("Orange", "#feefe3"), ("Yellow", "#fef7e0"), ("Green", "#e6f4ea"),
    ("Blue", "#e8f0fe"), ("Purple", "#f3e8fd"), ("Grey", "#f1f3f4"),
]

/// Sizes at 100%, before pinch zoom.
private enum SheetGeometry {
    static let rowHeight: CGFloat = 30
    static let colWidth: CGFloat = 100
    static let headHeight: CGFloat = 26
    static let numbersWidth: CGFloat = 46
    static let fontSize: CGFloat = 13.5
}

/// A default column's width, for widening and narrowing.
let sheetDefaultColumnWidth: Double = 100

// MARK: SwiftUI side

/// A tab as a grid. It scrolls itself, both ways, with the system's physics, and draws
/// only the cells on screen. The column letters and row numbers stay put, and so do
/// frozen rows and columns. Pinch to zoom; tap to select, tap again to type; hold for
/// the cell's menu.
struct SheetGrid: UIViewRepresentable {
    var tab: SheetTab
    /// Typed but not yet saved: shown in place of what the cell held.
    var typed: [String: String]
    /// Changes whenever `tab` or `typed` does, so the grid re-indexes only then.
    var contentKey: String
    var row: Int
    var col: Int
    var onTap: (Int, Int) -> Void
    var onSelect: (Int, Int) -> Void
    var onAction: (SheetCellAction, Int, Int) -> Void

    func makeUIView(context: Context) -> SheetGridView { SheetGridView() }

    func updateUIView(_ view: SheetGridView, context: Context) {
        view.onTap = onTap
        view.onSelect = onSelect
        view.onAction = onAction
        view.update(tab: tab, typed: typed, key: contentKey, row: row, col: col)
    }
}

// MARK: UIKit side

/// The grid: an empty `UIScrollView` for the touches and the physics, over a view that
/// draws what the scroll offset says is on screen.
final class SheetGridView: UIView, UIScrollViewDelegate, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    var onTap: (Int, Int) -> Void = { _, _ in }
    var onSelect: (Int, Int) -> Void = { _, _ in }
    var onAction: (SheetCellAction, Int, Int) -> Void = { _, _, _ in }

    private let canvas = SheetGridCanvas()
    private let scroll = UIScrollView()

    private(set) var tab: SheetTab?
    private(set) var typed: [String: String] = [:]
    private var key: String?
    private(set) var row = 0
    private(set) var col = 0
    private(set) var zoom: CGFloat = 1
    private var zoomAtStart: CGFloat = 1
    private var laidOut = false

    // Laid out from the tab: column edges, and which columns of each row hold something.
    private(set) var lefts: [CGFloat] = [0]
    private(set) var filled: [Int: [Int]] = [:]
    private(set) var rows = 100
    private(set) var cols = 26

    init() {
        super.init(frame: .zero)
        canvas.owner = self
        canvas.isUserInteractionEnabled = false
        canvas.contentMode = .redraw
        canvas.backgroundColor = UIColor(Palette.bg)
        addSubview(canvas)

        scroll.backgroundColor = .clear
        scroll.delegate = self
        scroll.isDirectionalLockEnabled = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .normal
        scroll.keyboardDismissMode = .none
        addSubview(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        scroll.addGestureRecognizer(tap)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        scroll.addGestureRecognizer(pinch)
        scroll.addInteraction(UIContextMenuInteraction(delegate: self))

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SheetGridView, _) in
            view.canvas.setNeedsDisplay()
        }
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(tab: SheetTab, typed: [String: String], key: String, row: Int, col: Int) {
        var dirty = false
        if key != self.key {
            self.key = key
            self.tab = tab
            self.typed = typed
            index()
            dirty = true
        }
        if row != self.row || col != self.col {
            self.row = row
            self.col = col
            reveal(row, col)
            dirty = true
        }
        if dirty { canvas.setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        scroll.frame = bounds
        updateContentSize()
        if !laidOut, bounds.width > 0 {
            laidOut = true
            reveal(row, col)
        }
        canvas.setNeedsDisplay()
    }

    private func index() {
        guard let tab else { return }
        var filled: [Int: [Int]] = [:]
        func add(_ ref: String) {
            guard let rc = sheetParseCellRef(ref) else { return }
            filled[rc.row, default: []].append(rc.col)
        }
        for ref in tab.cells.keys { add(ref) }
        for ref in tab.formats.keys where tab.cells[ref] == nil { add(ref) }
        for ref in typed.keys where tab.cells[ref] == nil && tab.formats[ref] == nil { add(ref) }
        for k in filled.keys { filled[k]?.sort() }
        self.filled = filled
        // Room to type past what is filled, within the sheet's limits.
        rows = min(sheetMaxRows, max(tab.rows + 50, 100))
        cols = min(sheetMaxCols, max(tab.cols + 6, 26))
        layoutColumns()
        updateContentSize()
    }

    private func layoutColumns() {
        var lefts = [CGFloat](repeating: 0, count: cols + 1)
        for c in 0..<cols {
            let w = CGFloat(tab?.widths[sheetColumnLetter(c)] ?? Double(SheetGeometry.colWidth))
            lefts[c + 1] = lefts[c] + w * zoom
        }
        self.lefts = lefts
    }

    // MARK: geometry

    var rowH: CGFloat { SheetGeometry.rowHeight * zoom }
    var headH: CGFloat { SheetGeometry.headHeight * max(1, min(zoom, 1.4)) }
    var numW: CGFloat { SheetGeometry.numbersWidth * max(1, min(zoom, 1.4)) }
    var fr: Int { min(tab?.freezeRows ?? 0, rows) }
    var fc: Int { min(tab?.freezeCols ?? 0, cols) }
    var frozenW: CGFloat { lefts[fc] }
    var frozenH: CGFloat { CGFloat(fr) * rowH }
    var bodyW: CGFloat { max(0, bounds.width - numW - frozenW) }
    var bodyH: CGFloat { max(0, bounds.height - headH - frozenH) }
    var sx: CGFloat { scroll.contentOffset.x }
    var sy: CGFloat { scroll.contentOffset.y }

    private func updateContentSize() {
        let size = CGSize(width: numW + lefts[cols], height: headH + CGFloat(rows) * rowH)
        if scroll.contentSize != size { scroll.contentSize = size }
        scroll.verticalScrollIndicatorInsets = UIEdgeInsets(top: headH + frozenH, left: 0, bottom: 0, right: 0)
        scroll.horizontalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: numW + frozenW, bottom: 0, right: 0)
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        let maxX = max(0, scroll.contentSize.width - bounds.width)
        let maxY = max(0, scroll.contentSize.height - bounds.height)
        return CGPoint(x: min(max(0, p.x), maxX), y: min(max(0, p.y), maxY))
    }

    /// The first column whose right edge is past `x`.
    func colAt(_ x: CGFloat) -> Int {
        var lo = 0, hi = cols - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if lefts[mid + 1] > x { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    /// Scrolls just enough to show the cell, as the selection moves past the edge.
    private func reveal(_ row: Int, _ col: Int) {
        guard bounds.width > 0, tab != nil else { return }
        var x = sx, y = sy
        if col >= fc && col < cols {
            let left = lefts[col] - frozenW, right = lefts[col + 1] - frozenW
            if left < x { x = left }
            if right > x + bodyW { x = right - bodyW }
        }
        if row >= fr {
            let top = CGFloat(row - fr) * rowH
            if top < y { y = top }
            if top + rowH > y + bodyH { y = top + rowH - bodyH }
        }
        let next = clamped(CGPoint(x: x, y: y))
        if next != scroll.contentOffset { scroll.setContentOffset(next, animated: false) }
    }

    /// The cell under a point on the grid, or nil on the letters or numbers.
    private func hit(_ at: CGPoint) -> (row: Int, col: Int)? {
        let x = at.x - numW, y = at.y - headH
        guard x >= 0, y >= 0 else { return nil }
        let cx = x < frozenW ? x : x + sx
        let cy = y < frozenH ? y : y + sy
        let row = Int((cy / rowH).rounded(.down))
        guard row >= 0, row < rows, cx < lefts[cols] else { return nil }
        return (row, colAt(cx))
    }

    /// Where a cell is drawn now, in this view.
    private func rectOf(_ row: Int, _ col: Int) -> CGRect {
        let x = col < fc ? numW + lefts[col] : numW + lefts[col] - sx
        let y = row < fr ? headH + CGFloat(row) * rowH : headH + CGFloat(row) * rowH - sy
        return CGRect(x: x, y: y, width: lefts[col + 1] - lefts[col], height: rowH)
    }

    // MARK: touches

    func scrollViewDidScroll(_ scrollView: UIScrollView) { canvas.setNeedsDisplay() }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if let h = hit(g.location(in: self)) { onTap(h.row, h.col) }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: zoomAtStart = zoom
        case .changed:
            let next = min(max(zoomAtStart * g.scale, 0.5), 2.5)
            guard next != zoom else { return }
            let ratio = next / zoom
            zoom = next
            layoutColumns()
            updateContentSize()
            let o = scroll.contentOffset
            scroll.contentOffset = clamped(CGPoint(x: o.x * ratio, y: o.y * ratio))
            canvas.setNeedsDisplay()
        default: break
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: the cell's menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let tab, let h = hit(scroll.convert(location, to: self)) else { return nil }
        let (row, col) = (h.row, h.col)
        onSelect(row, col)
        let ref = sheetCellRef(row, col)
        let format = tab.formats[ref]
        let letter = sheetColumnLetter(col)
        let frozen = tab.freezeRows > 0 || tab.freezeCols > 0
        let act = { [weak self] (a: SheetCellAction) in self?.onAction(a, row, col) }
        return UIContextMenuConfiguration(identifier: "\(row),\(col)" as NSString, previewProvider: nil) { _ in
            func item(_ title: String, _ image: Ic, on: Bool = false, danger: Bool = false, _ a: SheetCellAction) -> UIAction {
                UIAction(title: title, image: sheetMenuImage(image), attributes: danger ? .destructive : [], state: on ? .on : .off) { _ in act(a) }
            }
            func swatch(_ hex: String) -> UIImage? { sheetSwatch(sheetHex(hex) ?? .gray) }
            let align = format?.align ?? ""
            let num = format?.numFormat ?? ""
            let numbers: [(String, String)] = [
                ("general", "General"), ("number", "Number (1,234.50)"), ("currency", "Currency"), ("percent", "Percent (12%)"), ("date", "Date"),
            ]
            let formatMenu = UIMenu(title: "Format", image: sheetMenuImage(.sheetType), children: [
                UIMenu(options: .displayInline, children: [
                    item("Bold", .bold, on: format?.bold == true, .bold),
                    item("Italic", .italic, on: format?.italic == true, .italic),
                    item("Underline", .sheetUnderline, on: format?.underline == true, .underline),
                ]),
                UIMenu(title: "Number format", image: sheetMenuImage(.numberFormat), children: numbers.map { item($0.1, .numberFormat, on: num == $0.0, .number($0.0)) }),
                UIMenu(title: "Align", image: sheetMenuImage(.sheetAlignLeft), children: [
                    item("Automatic", .sheetAlignLeft, on: align.isEmpty, .align(nil)),
                    item("Left", .sheetAlignLeft, on: align == "left", .align("left")),
                    item("Center", .sheetAlignCenter, on: align == "center", .align("center")),
                    item("Right", .sheetAlignRight, on: align == "right", .align("right")),
                ]),
                UIMenu(title: "Text colour", image: sheetMenuImage(.sheetPaintbrush), children:
                    [item("Automatic", .sheetCircleSlash, on: (format?.color ?? "").isEmpty, .color(nil))]
                    + sheetTextColors.map { c in
                        UIAction(title: c.0, image: swatch(c.1), state: format?.color.lowercased() == c.1 ? .on : .off) { _ in act(.color(c.1)) }
                    }),
                UIMenu(title: "Fill", image: sheetMenuImage(.sheetPaintBucket), children:
                    [item("None", .sheetCircleSlash, on: (format?.fill ?? "").isEmpty, .fill(nil))]
                    + sheetFillColors.map { c in
                        UIAction(title: c.0, image: swatch(c.1), state: format?.fill.lowercased() == c.1 ? .on : .off) { _ in act(.fill(c.1)) }
                    }),
            ])
            return UIMenu(title: ref, children: [
                UIMenu(options: .displayInline, children: [
                    item("Edit", .editOutlined, .edit),
                    item("Clear", .eraser, .clear),
                ]),
                formatMenu,
                UIMenu(options: .displayInline, children: [
                    item("Sort sheet by \(letter), A → Z", .sortAsc, .sortAscending),
                    item("Sort sheet by \(letter), Z → A", .sortDesc, .sortDescending),
                ]),
                UIMenu(title: "Rows", image: sheetMenuImage(.rows), children: [
                    item("Insert row above", .rowInsertAbove, .rowAbove),
                    item("Insert row below", .rowInsertBelow, .rowBelow),
                    item("Delete row \(row + 1)", .rows, danger: true, .rowDelete),
                ]),
                UIMenu(title: "Columns", image: sheetMenuImage(.columns), children: [
                    item("Insert column left", .colInsertLeft, .columnLeft),
                    item("Insert column right", .colInsertRight, .columnRight),
                    item("Delete column \(letter)", .columns, danger: true, .columnDelete),
                    UIMenu(options: .displayInline, children: [
                        item("Widen column \(letter)", .ruler, .wider),
                        item("Narrow column \(letter)", .ruler, .narrower),
                        item("Default width", .ruler, .defaultWidth),
                    ]),
                ]),
                UIMenu(options: .displayInline, children: [item("Freeze rows above and columns left of \(ref)", .freeze, .freeze)]
                    + (frozen ? [item("Unfreeze", .freeze, .unfreeze)] : [])),
            ])
        }
    }

    private func preview(_ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let id = configuration.identifier as? String else { return nil }
        let parts = id.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        let rect = rectOf(parts[0], parts[1]).intersection(bounds.inset(by: UIEdgeInsets(top: headH, left: numW, bottom: 0, right: 0)))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        let params = UIPreviewParameters()
        params.visiblePath = UIBezierPath(roundedRect: rect, cornerRadius: 4)
        params.backgroundColor = UIColor(Palette.bg)
        return UITargetedPreview(view: canvas, parameters: params)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        preview(configuration)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        preview(configuration)
    }

    // MARK: drawing

    private var fonts: [String: UIFont] = [:]

    private func font(bold: Bool, italic: Bool, number: Bool) -> UIFont {
        let size = SheetGeometry.fontSize * zoom
        let k = "\(size)-\(bold)-\(italic)-\(number)"
        if let f = fonts[k] { return f }
        var f = number ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .bold : .regular) : UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        if italic, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            f = UIFont(descriptor: d, size: size)
        }
        if fonts.count > 64 { fonts.removeAll() }
        fonts[k] = f
        return f
    }

    func draw(in ctx: CGContext, traits: UITraitCollection) {
        guard tab != nil else { return }
        let c = SheetColors(traits)
        ctx.setFillColor(c.bg.cgColor)
        ctx.fill(bounds)
        let numW = numW, headH = headH, frozenW = frozenW, frozenH = frozenH, bodyW = bodyW, bodyH = bodyH
        // Bouncing past the start shows the edge; it never pulls the frozen panes along.
        let sx = sx, sy = sy
        // Cells: the frozen corner, the frozen rows, the frozen columns, and the rest.
        if fr > 0 && fc > 0 { pane(ctx, c, CGRect(x: numW, y: headH, width: frozenW, height: frozenH), 0, fr, 0, fc, 0, 0) }
        if fr > 0 { pane(ctx, c, CGRect(x: numW + frozenW, y: headH, width: bodyW, height: frozenH), 0, fr, fc, cols, sx, 0) }
        if fc > 0 { pane(ctx, c, CGRect(x: numW, y: headH + frozenH, width: frozenW, height: bodyH), fr, rows, 0, fc, 0, sy) }
        pane(ctx, c, CGRect(x: numW + frozenW, y: headH + frozenH, width: bodyW, height: bodyH), fr, rows, fc, cols, sx, sy)
        // The letters across the top, and the numbers down the side.
        if fc > 0 { letters(ctx, c, CGRect(x: numW, y: 0, width: frozenW, height: headH), 0, fc, 0) }
        letters(ctx, c, CGRect(x: numW + frozenW, y: 0, width: bodyW, height: headH), fc, cols, sx)
        if fr > 0 { numbers(ctx, c, CGRect(x: 0, y: headH, width: numW, height: frozenH), 0, fr, 0) }
        numbers(ctx, c, CGRect(x: 0, y: headH + frozenH, width: numW, height: bodyH), fr, rows, sy)
        // The corner.
        ctx.setFillColor(c.surface.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: numW, height: headH))
        ctx.setFillColor(c.lineStrong.cgColor)
        ctx.fill(CGRect(x: numW - 0.5, y: 0, width: 0.5, height: headH))
        ctx.fill(CGRect(x: 0, y: headH - 0.5, width: numW, height: 0.5))
        // Where the frozen panes end.
        if fr > 0 { ctx.fill(CGRect(x: 0, y: headH + frozenH - 1, width: bounds.width, height: 2)) }
        if fc > 0 { ctx.fill(CGRect(x: numW + frozenW - 1, y: 0, width: 2, height: bounds.height)) }
    }

    /// The visible rows of `r0..<r1` and columns of `c0..<c1`, scrolled by `sx`, `sy` within them.
    private func visible(_ area: CGRect, _ r0: Int, _ r1: Int, _ c0: Int, _ c1: Int, _ sx: CGFloat, _ sy: CGFloat) -> (r0: Int, r1: Int, c0: Int, c1: Int) {
        let first = min(r1, max(r0, r0 + Int((sy / rowH).rounded(.down))))
        let last = min(r1, max(r0, r0 + Int(((sy + area.height) / rowH).rounded(.up))))
        let x0 = lefts[c0] + sx
        let cFirst = c0 >= c1 ? c1 : max(c0, colAt(x0))
        var cLast = cFirst
        while cLast < c1 && lefts[cLast] < x0 + area.width { cLast += 1 }
        return (first, last, cFirst, cLast)
    }

    private func pane(_ ctx: CGContext, _ c: SheetColors, _ area: CGRect, _ r0: Int, _ r1: Int, _ c0: Int, _ c1: Int, _ sx: CGFloat, _ sy: CGFloat) {
        guard area.width > 0, area.height > 0, let tab else { return }
        let v = visible(area, r0, r1, c0, c1, sx, sy)
        let rowH = rowH
        let ox = lefts[c0] + sx - area.minX
        let oy = CGFloat(r0) * rowH + sy - area.minY
        ctx.saveGState()
        ctx.clip(to: area)
        // What the cells hold.
        if v.r0 < v.r1 && v.c0 < v.c1 {
            for r in v.r0..<v.r1 {
                guard let filledCols = filled[r] else { continue }
                for col in filledCols where col >= v.c0 && col < v.c1 {
                    let ref = sheetCellRef(r, col)
                    let rect = CGRect(x: lefts[col] - ox, y: CGFloat(r) * rowH - oy, width: lefts[col + 1] - lefts[col], height: rowH)
                    cell(ctx, c, rect, tab.cells[ref], tab.formats[ref], typed[ref])
                }
            }
        }
        // The gridlines.
        ctx.setStrokeColor(c.line.cgColor)
        ctx.setLineWidth(0.5)
        if v.c0 <= v.c1 {
            for col in v.c0...min(v.c1, cols) {
                let x = lefts[col] - ox
                ctx.move(to: CGPoint(x: x, y: area.minY)); ctx.addLine(to: CGPoint(x: x, y: area.maxY))
            }
        }
        if v.r0 <= v.r1 {
            for r in v.r0...v.r1 {
                let y = CGFloat(r) * rowH - oy
                ctx.move(to: CGPoint(x: area.minX, y: y)); ctx.addLine(to: CGPoint(x: area.maxX, y: y))
            }
        }
        ctx.strokePath()
        // The selection.
        if row >= r0 && row < r1 && col >= c0 && col < c1 {
            let rect = CGRect(x: lefts[col] - ox, y: CGFloat(row) * rowH - oy, width: lefts[col + 1] - lefts[col], height: rowH)
            ctx.setStrokeColor(c.signal.cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(rect)
        }
        ctx.restoreGState()
    }

    /// One cell that holds something: its text as worked out and formatted.
    private func cell(_ ctx: CGContext, _ c: SheetColors, _ rect: CGRect, _ cell: SheetCell?, _ f: CellFormat?, _ typed: String?) {
        let text = typed ?? cell?.text ?? ""
        let number = typed != nil ? Double(typed!.replacingOccurrences(of: ",", with: "")) != nil : (cell?.isNumber ?? false)
        let error = typed == nil && (cell?.isError ?? false)
        let fill = f.flatMap { sheetHex($0.fill) }
        var color = f.flatMap { sheetHex($0.color) } ?? (error ? c.danger : c.text)
        if let fill {
            ctx.setFillColor(fill.cgColor)
            ctx.fill(rect)
            if (f?.color ?? "").isEmpty {
                // Readable on the fill whatever the theme: dark text on a light fill.
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                fill.getRed(&r, green: &g, blue: &b, alpha: &a)
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                color = lum > 0.5 ? UIColor(hex: 0x111111) : UIColor(hex: 0xF5F5F5)
            }
        }
        guard !text.isEmpty else { return }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font(bold: f?.bold == true, italic: f?.italic == true, number: number),
            .foregroundColor: color,
        ]
        if f?.underline == true { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        let s = NSAttributedString(string: line, attributes: attrs)
        let size = s.size()
        let pad = 5 * zoom
        let x: CGFloat
        switch f?.align ?? "" {
        case "left": x = rect.minX + pad
        case "center": x = rect.midX - size.width / 2
        case "right": x = rect.maxX - pad - size.width
        default:
            if number { x = rect.maxX - pad - size.width } else if error { x = rect.midX - size.width / 2 } else { x = rect.minX + pad }
        }
        ctx.saveGState()
        ctx.clip(to: rect)
        UIGraphicsPushContext(ctx)
        s.draw(at: CGPoint(x: x, y: rect.midY - size.height / 2))
        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    private func letters(_ ctx: CGContext, _ c: SheetColors, _ area: CGRect, _ c0: Int, _ c1: Int, _ sx: CGFloat) {
        guard area.width > 0 else { return }
        let v = visible(area, 0, 1, c0, c1, sx, 0)
        let ox = lefts[c0] + sx - area.minX
        let size = 11.5 * max(1, min(zoom, 1.4))
        ctx.saveGState()
        ctx.clip(to: area)
        ctx.setFillColor(c.surface.cgColor)
        ctx.fill(area)
        UIGraphicsPushContext(ctx)
        if v.c0 < v.c1 {
            for col in v.c0..<v.c1 {
                let rect = CGRect(x: lefts[col] - ox, y: area.minY, width: lefts[col + 1] - lefts[col], height: area.height)
                let on = col == self.col
                if on { ctx.setFillColor(c.raised.cgColor); ctx.fill(rect) }
                ctx.setFillColor(c.line.cgColor)
                ctx.fill(CGRect(x: rect.maxX - 0.5, y: rect.minY, width: 0.5, height: rect.height))
                centered(sheetColumnLetter(col), in: rect, size: size, color: on ? c.text : c.textFaint, bold: on)
            }
        }
        UIGraphicsPopContext()
        ctx.setFillColor(c.lineStrong.cgColor)
        ctx.fill(CGRect(x: area.minX, y: area.maxY - 0.5, width: area.width, height: 0.5))
        ctx.restoreGState()
    }

    private func numbers(_ ctx: CGContext, _ c: SheetColors, _ area: CGRect, _ r0: Int, _ r1: Int, _ sy: CGFloat) {
        guard area.height > 0 else { return }
        let v = visible(area, r0, r1, 0, 0, 0, sy)
        let rowH = rowH
        let oy = CGFloat(r0) * rowH + sy - area.minY
        let size = 11.5 * max(1, min(zoom, 1.4))
        ctx.saveGState()
        ctx.clip(to: area)
        ctx.setFillColor(c.surface.cgColor)
        ctx.fill(area)
        UIGraphicsPushContext(ctx)
        if v.r0 < v.r1 {
            for r in v.r0..<v.r1 {
                let rect = CGRect(x: area.minX, y: CGFloat(r) * rowH - oy, width: area.width, height: rowH)
                let on = r == row
                if on { ctx.setFillColor(c.raised.cgColor); ctx.fill(rect) }
                ctx.setFillColor(c.line.cgColor)
                ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 0.5, width: rect.width, height: 0.5))
                centered("\(r + 1)", in: rect, size: size, color: on ? c.text : c.textFaint, bold: on, digits: true)
            }
        }
        UIGraphicsPopContext()
        ctx.setFillColor(c.lineStrong.cgColor)
        ctx.fill(CGRect(x: area.maxX - 0.5, y: area.minY, width: 0.5, height: area.height))
        ctx.restoreGState()
    }

    private func centered(_ text: String, in rect: CGRect, size: CGFloat, color: UIColor, bold: Bool, digits: Bool = false) {
        let weight: UIFont.Weight = bold ? .bold : .medium
        let font = digits ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : UIFont.systemFont(ofSize: size, weight: weight)
        let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let sz = s.size()
        s.draw(at: CGPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2))
    }
}

/// The palette, resolved for one drawing pass.
private struct SheetColors {
    let bg, surface, raised, line, lineStrong, text, textFaint, signal, danger: UIColor
    init(_ t: UITraitCollection) {
        func r(_ c: Color) -> UIColor { UIColor(c).resolvedColor(with: t) }
        bg = r(Palette.bg); surface = r(Palette.surface); raised = r(Palette.raised)
        line = r(Palette.line); lineStrong = r(Palette.lineStrong); text = r(Palette.text)
        textFaint = r(Palette.textFaint); signal = r(Palette.signal); danger = r(Palette.danger)
    }
}

/// Draws what the grid's scroll offset says is on screen.
final class SheetGridCanvas: UIView {
    weak var owner: SheetGridView?

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        owner?.draw(in: ctx, traits: traitCollection)
    }
}
