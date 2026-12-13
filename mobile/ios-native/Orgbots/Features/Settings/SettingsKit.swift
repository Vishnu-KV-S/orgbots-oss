import SwiftUI
import UIKit

// The Flutter app's grouped rows and cards (`widgets/rows.dart`, `widgets/common.dart`,
// `glassCard` in `theme.dart`), for Settings and the pages it opens: one rounded card of
// rows with hairlines between them inset past their icons, a plain line icon, a label,
// an optional line under it, a quiet value and a chevron.

/// The grouped look's colours: a grey page with white cards on it (dark grey with lighter
/// cards in dark), as iOS's grouped lists and the Flutter app's sheets (`sheetColor`,
/// `sheetCardColor`) are.
enum SettingsTone {
    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    /// A grouped page's ground (Flutter's `sheetColor`).
    static let ground = dyn(0xF2F2F7, 0x1C1C1E)
    /// A card's face on it (Flutter's `sheetCardColor`).
    static let card = dyn(0xFFFFFF, 0x2C2C2E)
}

private struct SettingsGroupedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Whether the page is a grouped one (grey ground, white cards), as Flutter's
    /// `GroupedPage` / `InSheet` mark it.
    var settingsGrouped: Bool {
        get { self[SettingsGroupedKey.self] }
        set { self[SettingsGroupedKey.self] = newValue }
    }
}

extension View {
    /// A page of grouped settings or details (Flutter's `GroupedPage`): a small title in
    /// the system bar, a grey ground and white cards on it.
    func settingsGroupedPage(_ title: String) -> some View {
        self
            .environment(\.settingsGrouped, true)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(SettingsTone.ground.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    /// A card in the glass style (Flutter's `glassCard`): continuous corners, a face a
    /// touch brighter at the top, a hairline rim. [strong] for one that asks for attention.
    func settingsCard(strong: Bool = false, radius: CGFloat = Radii.lg, face: Color? = nil) -> some View {
        modifier(SettingsCardFace(strong: strong, radius: radius, face: face))
    }
}

private struct SettingsCardFace: ViewModifier {
    var strong: Bool
    var radius: CGFloat
    var face: Color?
    @Environment(\.settingsGrouped) private var grouped
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let base = face ?? (strong ? Palette.raised : (grouped ? SettingsTone.card : Palette.surface))
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(base)
                    shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.035 : 0.55), .white.opacity(0)],
                                              startPoint: .top, endPoint: .bottom))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(strong ? Palette.lineStrong : (dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)),
                                   lineWidth: 0.5)
            }
    }
}

/// A card of rows (Flutter's `RowGroup`): hairlines between the rows, from where their
/// text starts.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content()) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle().fill(Palette.lineStrong).frame(height: 0.5).padding(.leading, 56)
                    }
                    row
                }
            }
        }
        .settingsCard()
    }
}

/// One row of a [SettingsGroup] (Flutter's `NavRow`): a plain line icon, a label, an
/// optional line under it, what it is set to, and a chevron when it opens something.
/// [trailing] replaces the value and chevron (a switch, a spinner).
struct SettingsRowLabel<Trailing: View>: View {
    var icon: Ic?
    var label: String
    var detail: String?
    var value: String?
    var chevron = false
    var danger = false
    @ViewBuilder var trailing: () -> Trailing

    init(icon: Ic?, label: String, detail: String? = nil, value: String? = nil, chevron: Bool = false, danger: Bool = false,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() })
    {
        self.icon = icon
        self.label = label
        self.detail = detail
        self.value = value
        self.chevron = chevron
        self.danger = danger
        self.trailing = trailing
    }

    var body: some View {
        let color = danger ? Palette.danger : Palette.text
        HStack(spacing: 16) {
            if let icon { Icon(icon, size: 22).foregroundStyle(color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 16.5)).tracking(-0.2).foregroundStyle(color).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if Trailing.self != EmptyView.self {
                trailing()
            } else {
                HStack(spacing: 8) {
                    if let value {
                        Text(value).font(.system(size: 16)).foregroundStyle(Palette.textDim).lineLimit(1)
                            .frame(maxWidth: 150, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                    }
                    if chevron && !danger { Icon(.arrowForwardIosRounded, size: 14).foregroundStyle(Palette.textFaint) }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(.rect)
    }
}

/// A row's press: a soft wash, as iOS's own lists answer a touch.
struct SettingsRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Palette.text.opacity(configuration.isPressed ? 0.07 : 0))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A row that does something when tapped.
struct SettingsButtonRow<Trailing: View>: View {
    var icon: Ic?
    var label: String
    var detail: String?
    var value: String?
    var chevron = true
    var danger = false
    var action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    init(icon: Ic?, label: String, detail: String? = nil, value: String? = nil, chevron: Bool = true, danger: Bool = false,
         action: @escaping () -> Void, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() })
    {
        self.icon = icon
        self.label = label
        self.detail = detail
        self.value = value
        self.chevron = chevron
        self.danger = danger
        self.action = action
        self.trailing = trailing
    }

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            SettingsRowLabel(icon: icon, label: label, detail: detail, value: value, chevron: chevron, danger: danger, trailing: trailing)
        }
        .buttonStyle(SettingsRowPress())
    }
}

/// A row that pushes a page.
struct SettingsLinkRow<Destination: View>: View {
    var icon: Ic?
    var label: String
    var detail: String?
    var value: String?
    @ViewBuilder var destination: () -> Destination

    init(icon: Ic?, label: String, detail: String? = nil, value: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.icon = icon
        self.label = label
        self.detail = detail
        self.value = value
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination) {
            SettingsRowLabel(icon: icon, label: label, detail: detail, value: value, chevron: true)
        }
        .buttonStyle(SettingsRowPress())
        .simultaneousGesture(TapGesture().onEnded { Haptic.tap() })
    }
}

/// A quiet label over a card (Flutter's `SectionLabel` inside a padded list: 6 in from
/// the card's edge).
struct SettingsSectionLabel<Trailing: View>: View {
    var text: String
    @ViewBuilder var trailing: () -> Trailing
    init(_ text: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            Spacer()
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22).padding(.bottom, 8).padding(.leading, 6)
    }
}

/// A notice (Flutter's `Notice`): a short line on a raised surface, red for a problem.
struct SettingsNotice: View {
    var text: String
    var error = true
    init(_ text: String, error: Bool = true) {
        self.text = text
        self.error = error
    }

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .lineSpacing(3)
            .foregroundStyle(error ? Palette.danger : Palette.textDim)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.raised, in: .rect(cornerRadius: Radii.md, style: .continuous))
    }
}

/// A filled field, borderless, as iOS draws them (Flutter's `fieldDecoration`): white on
/// a grouped page, raised elsewhere; a ring while typing.
struct SettingsFieldStyle: ViewModifier {
    var focused = false
    @Environment(\.settingsGrouped) private var grouped
    func body(content: Content) -> some View {
        content
            .font(.system(size: 16))
            .padding(.horizontal, 16).padding(.vertical, 15)
            .background(grouped ? SettingsTone.card : Palette.raised, in: .rect(cornerRadius: Radii.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radii.md, style: .continuous)
                    .strokeBorder(Palette.lineStrong.opacity(focused ? 1 : 0), lineWidth: 1.5)
            }
    }
}

extension View {
    func settingsField(focused: Bool = false) -> some View { modifier(SettingsFieldStyle(focused: focused)) }
}

/// A spinner the size of a row's chevron.
struct SettingsSpinner: View {
    var body: some View { ProgressView().controlSize(.small) }
}

/// Icons the hosted service's rows use that the shared set doesn't name
/// (Flutter's `billingIcon`, `platformIcon`, `resellerIcon`, `aiKeysIcon`).
enum SettingsIc {
    static let creditCard = Ic(0xE1D2) // credit-card
    static let shieldUser = Ic(0xEC34) // shield-star
    static let store = Ic(0xE470) // storefront
    static let sparkles = Ic(0xE6A2) // sparkle
    static let eye = Ic(0xE220) // eye
    static let eyeOff = Ic(0xE224) // eye-slash
}

/// The app's pill button across its card's width (Flutter's `PillButton` with `expand`):
/// filled when primary, glass when secondary, solid red text when danger, hairline when
/// ghost; a spinner while busy; faded while it can't be pressed.
struct SettingsWidePill: View {
    var label: String
    var icon: Ic?
    var kind: PillButton.Kind = .primary
    var busy = false
    var enabled = true
    var action: () -> Void

    var body: some View {
        let fg: Color = switch kind {
        case .primary: Palette.onAccent
        case .danger: Palette.danger
        default: Palette.text
        }
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(fg)
                } else {
                    if let icon { Icon(icon, size: 19) }
                    Text(label).font(.system(size: 16, weight: .semibold)).tracking(-0.2).lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .danger: Capsule().fill(Palette.raised)
                case .secondary: Capsule().fill(.clear).glassEffect(.regular.tint(Palette.raised.opacity(0.85)), in: .capsule)
                case .ghost: Capsule().strokeBorder(Palette.lineStrong)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .disabled(busy || !enabled)
        .opacity(enabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.2), value: busy)
    }
}

/// Choices that wrap onto more lines as they need (Flutter's `Wrap`).
struct SettingsFlow: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += line + runSpacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + runSpacing
                x = bounds.minX
                line = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// One choice in a row of them, filled when picked (Flutter's `_Pick`).
struct SettingsPick: View {
    var label: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            Text(label).font(.system(size: 15))
                .foregroundStyle(selected ? Palette.onAccent : Palette.text)
                .padding(.horizontal, 18)
                .frame(minHeight: 48)
                .background(selected ? Palette.accent : Palette.surface, in: .capsule)
                .contentShape(.capsule)
                .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A quiet label over a form field (13.5, 6 in).
struct SettingsFieldLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13.5)).foregroundStyle(Palette.textDim)
            .padding(.horizontal, 6).padding(.top, 18).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
