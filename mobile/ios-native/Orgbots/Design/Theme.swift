import SwiftUI
import UIKit

/// Design tokens, mirroring `ui/styles/tokens.css`: minimal, cool and quiet. Neutrals with
/// a faint blue undertone, and one hue in the chrome, `signal`, spent sparingly;
/// everything else that has colour is an agent. Dark is all but black, the way an OLED
/// phone wants it; light is the same ranking inverted. Chrome is the system's Liquid Glass.
enum Palette {
    private static func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: da) : UIColor(hex: light, alpha: la) })
    }

    static let bg = dyn(0xFFFFFF, 0x050608)
    static let surface = dyn(0xF1F3F7, 0x191C24)
    static let raised = dyn(0xECEFF4, 0x20242D)
    static let pressed = dyn(0xE1E5EC, 0x323744)
    static let line = dyn(0xE3E7EE, 0x232731)
    static let lineStrong = dyn(0xCBD2DD, 0x373D4A)
    static let text = dyn(0x080B10, 0xE9ECF2)
    static let textDim = dyn(0x475161, 0xA9B0BE)
    static let textFaint = dyn(0x555D6C, 0x8D95A5)
    /// Emphasis — the send button, a live card's border: near-white on dark.
    static let accent = dyn(0x161B24, 0xE9ECF2)
    static let onAccent = dyn(0xFFFFFF, 0x050608)
    /// The one hue in the chrome: the text cursor and selection, a live state.
    static let signal = dyn(0x2F7FE0, 0x8EC5FF)
    static let bubble = dyn(0xEEF1F5, 0x232731)
    static let danger = dyn(0xB42318, 0xFF6B5E)
    static let drawer = dyn(0xF3F5F8, 0x0C0E13)
    static let ok = dyn(0x1E7F4F, 0x5FD49A)
    static let warn = dyn(0xA15C07, 0xFFB547)
}

enum Radii {
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 26
    static let sheet: CGFloat = 38
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    /// `#rrggbb` (or `rrggbb`); `fallback` when it isn't one.
    init(hex: String, fallback: Color = Color(red: 0.17, green: 0.29, blue: 0.64)) {
        let digits = hex.replacingOccurrences(of: "#", with: "")
        if digits.count == 6, let v = UInt32(digits, radix: 16) {
            self.init(uiColor: UIColor(hex: v))
        } else {
            self = fallback
        }
    }
}

extension Font {
    /// Large display lines (greetings, sign-in): the system face, semibold — sized down a
    /// step from the serif it replaced, which ran large for its size.
    static func display(_ size: CGFloat) -> Font { .system(size: (size * 0.8).rounded(), weight: .semibold) }
}

extension View {
    /// The app's page background.
    func pageBackground() -> some View { background(Palette.bg.ignoresSafeArea()) }

    /// A card: a soft surface with a hairline, as the web draws one.
    func card(padding: CGFloat = 14, live: Bool = false) -> some View {
        self.padding(padding)
            .background(Palette.surface, in: .rect(cornerRadius: Radii.lg - 6))
            .overlay(RoundedRectangle(cornerRadius: Radii.lg - 6).strokeBorder(live ? Palette.accent.opacity(0.6) : Palette.line, lineWidth: live ? 1.2 : 1))
    }
}
