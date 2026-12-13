import SwiftUI

/// An app's icon: its brand mark, white on the brand's colour, in a rounded tile — or its
/// initial where there is no mark (or the mark can't be read).
struct AppTile: View {
    var icon: AppIcon
    var size: CGFloat = 38
    var faded = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color(hex: icon.color, fallback: Color(red: 0.29, green: 0.33, blue: 0.39)))
            if let mark = icon.mark.flatMap(AppMarkPath.parse) {
                AppMarkShape(path: mark)
                    .fill(.white)
                    .frame(width: size * 0.56, height: size * 0.56)
            } else {
                Text(icon.letter)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .opacity(faded ? 0.45 : 1)
        .accessibilityHidden(true)
    }
}

/// A mark on its 24×24 canvas, scaled to whatever frame it is given.
private struct AppMarkShape: Shape {
    var path: Path
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        return path.applying(CGAffineTransform(scaleX: s, y: s).concatenating(
            CGAffineTransform(translationX: rect.minX + (rect.width - 24 * s) / 2, y: rect.minY + (rect.height - 24 * s) / 2)))
    }
}

/// SVG path data (`d`) as a SwiftUI `Path`: every command — moves, lines, cubic and
/// quadratic curves with their smooth forms, elliptical arcs and close — absolute and
/// relative, with numbers written the compact ways SVG allows (`1.5.5`, `-1-2`, `1e-3`,
/// arc flags run together). Parsed once per mark and cached.
enum AppMarkPath {
    private static var cache: [String: Path] = [:]

    static func parse(_ d: String) -> Path? {
        if let hit = cache[d] { return hit }
        var reader = Reader(Array(d.utf8))
        guard let path = reader.read(), !path.isEmpty else { return nil }
        if cache.count > 300 { cache.removeAll() }
        cache[d] = path
        return path
    }

    private struct Reader {
        let s: [UInt8]
        var i = 0
        init(_ s: [UInt8]) { self.s = s }

        mutating func skipSeparators() {
            while i < s.count, s[i] == 0x20 || s[i] == 0x2C || s[i] == 0x09 || s[i] == 0x0A || s[i] == 0x0D { i += 1 }
        }

        func isCommand(_ c: UInt8) -> Bool {
            switch c {
            case UInt8(ascii: "M"), UInt8(ascii: "m"), UInt8(ascii: "L"), UInt8(ascii: "l"), UInt8(ascii: "H"), UInt8(ascii: "h"),
                 UInt8(ascii: "V"), UInt8(ascii: "v"), UInt8(ascii: "C"), UInt8(ascii: "c"), UInt8(ascii: "S"), UInt8(ascii: "s"),
                 UInt8(ascii: "Q"), UInt8(ascii: "q"), UInt8(ascii: "T"), UInt8(ascii: "t"), UInt8(ascii: "A"), UInt8(ascii: "a"),
                 UInt8(ascii: "Z"), UInt8(ascii: "z"): true
            default: false
            }
        }

        /// Whether a number follows (after separators).
        mutating func hasNumber() -> Bool {
            skipSeparators()
            guard i < s.count else { return false }
            let c = s[i]
            return (c >= 0x30 && c <= 0x39) || c == UInt8(ascii: "-") || c == UInt8(ascii: "+") || c == UInt8(ascii: ".")
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let start = i
            if i < s.count, s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+") { i += 1 }
            var digits = false, dot = false
            while i < s.count {
                let c = s[i]
                if c >= 0x30 && c <= 0x39 { digits = true; i += 1 } else if c == UInt8(ascii: "."), !dot { dot = true; i += 1 } else { break }
            }
            if i < s.count, s[i] == UInt8(ascii: "e") || s[i] == UInt8(ascii: "E") {
                var j = i + 1
                if j < s.count, s[j] == UInt8(ascii: "-") || s[j] == UInt8(ascii: "+") { j += 1 }
                if j < s.count, s[j] >= 0x30 && s[j] <= 0x39 {
                    i = j
                    while i < s.count, s[i] >= 0x30 && s[i] <= 0x39 { i += 1 }
                }
            }
            guard digits, let text = String(bytes: s[start..<i], encoding: .ascii), let v = Double(text) else { i = start; return nil }
            return CGFloat(v)
        }

        /// An arc's flag: a single 0 or 1, which may run into what follows.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < s.count else { return nil }
            if s[i] == UInt8(ascii: "0") { i += 1; return false }
            if s[i] == UInt8(ascii: "1") { i += 1; return true }
            return nil
        }

        mutating func read() -> Path? {
            var path = Path()
            var current = CGPoint.zero, start = CGPoint.zero
            var lastCubic: CGPoint?, lastQuad: CGPoint?
            var command: UInt8 = 0
            while true {
                skipSeparators()
                if i >= s.count { break }
                if isCommand(s[i]) {
                    command = s[i]
                    i += 1
                } else if command == 0 {
                    return nil
                }
                let relative = command >= UInt8(ascii: "a")
                let base = relative ? current : .zero
                func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + x, y: base.y + y) }

                switch command | 0x20 { // lowercase
                case UInt8(ascii: "z"):
                    path.closeSubpath()
                    current = start
                    lastCubic = nil; lastQuad = nil
                    command = 0
                    continue
                case UInt8(ascii: "m"):
                    guard let x = number(), let y = number() else { return nil }
                    current = pt(x, y); start = current
                    path.move(to: current)
                    // Further pairs after a move are lines.
                    command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
                    lastCubic = nil; lastQuad = nil
                case UInt8(ascii: "l"):
                    guard let x = number(), let y = number() else { return nil }
                    current = pt(x, y)
                    path.addLine(to: current)
                    lastCubic = nil; lastQuad = nil
                case UInt8(ascii: "h"):
                    guard let x = number() else { return nil }
                    current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                    path.addLine(to: current)
                    lastCubic = nil; lastQuad = nil
                case UInt8(ascii: "v"):
                    guard let y = number() else { return nil }
                    current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                    path.addLine(to: current)
                    lastCubic = nil; lastQuad = nil
                case UInt8(ascii: "c"):
                    guard let x1 = number(), let y1 = number(), let x2 = number(), let y2 = number(), let x = number(), let y = number() else { return nil }
                    let c1 = pt(x1, y1), c2 = pt(x2, y2), end = pt(x, y)
                    path.addCurve(to: end, control1: c1, control2: c2)
                    current = end; lastCubic = c2; lastQuad = nil
                case UInt8(ascii: "s"):
                    guard let x2 = number(), let y2 = number(), let x = number(), let y = number() else { return nil }
                    let c1 = lastCubic.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                    let c2 = pt(x2, y2), end = pt(x, y)
                    path.addCurve(to: end, control1: c1, control2: c2)
                    current = end; lastCubic = c2; lastQuad = nil
                case UInt8(ascii: "q"):
                    guard let x1 = number(), let y1 = number(), let x = number(), let y = number() else { return nil }
                    let c = pt(x1, y1), end = pt(x, y)
                    path.addQuadCurve(to: end, control: c)
                    current = end; lastQuad = c; lastCubic = nil
                case UInt8(ascii: "t"):
                    guard let x = number(), let y = number() else { return nil }
                    let c = lastQuad.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                    let end = pt(x, y)
                    path.addQuadCurve(to: end, control: c)
                    current = end; lastQuad = c; lastCubic = nil
                case UInt8(ascii: "a"):
                    guard let rx = number(), let ry = number(), let rotation = number(),
                          let large = flag(), let sweep = flag(), let x = number(), let y = number() else { return nil }
                    let end = pt(x, y)
                    Self.arc(&path, from: current, to: end, rx: rx, ry: ry, degrees: rotation, large: large, sweep: sweep)
                    current = end; lastCubic = nil; lastQuad = nil
                default:
                    return nil
                }
                // Implicit repeats of the same command need a number next.
                if !hasNumber(), i < s.count, !isCommand(s[i]) { return nil }
            }
            return path
        }

        /// An SVG elliptical arc, from its endpoint form, as cubic curves.
        static func arc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat,
                        degrees: CGFloat, large: Bool, sweep: Bool)
        {
            if p0 == p1 { return }
            var rx = abs(rxIn), ry = abs(ryIn)
            if rx == 0 || ry == 0 { path.addLine(to: p1); return }
            let phi = degrees * .pi / 180
            let cosP = cos(phi), sinP = sin(phi)
            let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
            let x1 = cosP * dx + sinP * dy
            let y1 = -sinP * dx + cosP * dy
            let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
            if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
            let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
            let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
            var coef = den == 0 ? 0 : sqrt(max(0, num / den))
            if large == sweep { coef = -coef }
            let cx1 = coef * rx * y1 / ry
            let cy1 = -coef * ry * x1 / rx
            let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
            let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
            func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
                let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
                return a
            }
            let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
            var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
            if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
            let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
            let step = delta / CGFloat(segments)
            let t = 4 / 3 * tan(step / 4)
            var a = theta1
            func point(_ angle: CGFloat) -> CGPoint {
                let ex = rx * cos(angle), ey = ry * sin(angle)
                return CGPoint(x: cx + cosP * ex - sinP * ey, y: cy + sinP * ex + cosP * ey)
            }
            func derivative(_ angle: CGFloat) -> CGPoint {
                let ex = -rx * sin(angle), ey = ry * cos(angle)
                return CGPoint(x: cosP * ex - sinP * ey, y: sinP * ex + cosP * ey)
            }
            for k in 0..<segments {
                let b = a + step
                let pa = point(a), pb = k == segments - 1 ? p1 : point(b)
                let da = derivative(a), db = derivative(b)
                path.addCurve(to: pb,
                              control1: CGPoint(x: pa.x + t * da.x, y: pa.y + t * da.y),
                              control2: CGPoint(x: pb.x - t * db.x, y: pb.y - t * db.y))
                a = b
            }
        }
    }
}
