import SwiftUI
import UIKit

// The Flutter app's grouped pages and pop-up sheets (`GroupedPage`, `InSheet`,
// `RowGroup`, `NavRow`, `GlassCard`, `fieldDecoration`, `PillButton`, `Notice`), shared
// by the bot's details, the new-agent sheet and routines: a grey ground with white
// cards and fields on it (dark grey and lighter cards in dark), as iOS's grouped lists.

/// The grouped ground and the cards on it (Flutter's `sheetColor` and `sheetCardColor`).
enum BotDetailsGround {
    static let page = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1C1C1E) : UIColor(hex: 0xF2F2F7) })
    static let card = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2C2C2E) : UIColor(hex: 0xFFFFFF) })
}

/// A card on the grouped ground (Flutter's `GlassCard` in a sheet): its face lit a little
/// at the top, a hairline round it; `strong` is a raised one with a firmer line.
struct BotDetailsCard<Content: View>: View {
    var strong = false
    var radius: CGFloat = Radii.lg
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    init(strong: Bool = false, radius: CGFloat = Radii.lg, @ViewBuilder content: @escaping () -> Content) {
        self.strong = strong
        self.radius = radius
        self.content = content
    }

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(strong ? Palette.raised : BotDetailsGround.card)
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.035 : 0.55), .white.opacity(0)], startPoint: .top, endPoint: .bottom)))
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(strong ? Palette.lineStrong : (dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)), lineWidth: 0.5)
            }
    }
}

/// The hairline between a card's rows, from where their text starts.
struct BotDetailsHairline: View {
    var inset: CGFloat = 56
    var body: some View {
        Rectangle().fill(Palette.lineStrong).frame(height: 0.5).padding(.leading, inset)
    }
}

/// A card of rows, as in Settings (Flutter's `RowGroup`): hairlines between the rows.
struct BotDetailsRowGroup<Content: View>: View {
    var inset: CGFloat = 56
    var strong = false
    @ViewBuilder var content: () -> Content

    init(inset: CGFloat = 56, strong: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.inset = inset
        self.strong = strong
        self.content = content
    }

    var body: some View {
        BotDetailsCard(strong: strong) {
            VStack(spacing: 0) {
                SwiftUI.Group(subviews: content()) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        if i > 0 { BotDetailsHairline(inset: inset) }
                        row
                    }
                }
            }
        }
    }
}

/// A row's press highlight, showing through on its card (Flutter's `InkWell`).
struct BotDetailsRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Palette.text.opacity(configuration.isPressed ? 0.07 : 0))
            .animation(.easeOut(duration: configuration.isPressed ? 0.05 : 0.25), value: configuration.isPressed)
    }
}

/// One row of a card (Flutter's `NavRow`): a plain line icon, a label, an optional line
/// under it, and a chevron when it opens something; `value` shows what it is set to,
/// quiet, before the chevron. An accessory (a spinner, a count) replaces the chevron.
struct BotDetailsNavRow<Accessory: View>: View {
    var icon: Ic?
    var label: String
    var detail: String?
    var value: String?
    var danger = false
    var chevron = true
    var action: (() -> Void)?
    @ViewBuilder var accessory: () -> Accessory

    init(icon: Ic?, label: String, detail: String? = nil, value: String? = nil, danger: Bool = false, chevron: Bool = true,
         action: (() -> Void)? = nil, @ViewBuilder accessory: @escaping () -> Accessory)
    {
        self.icon = icon
        self.label = label
        self.detail = detail
        self.value = value
        self.danger = danger
        self.chevron = chevron
        self.action = action
        self.accessory = accessory
    }

    var body: some View {
        let color = danger ? Palette.danger : Palette.text
        let row = HStack(spacing: 16) {
            if let icon { Icon(icon, size: 22).foregroundStyle(color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 16.5)).tracking(-0.2).foregroundStyle(color).lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if Accessory.self != EmptyView.self {
                accessory()
            } else {
                if let value {
                    Text(value).font(.system(size: 16)).foregroundStyle(Palette.textDim).lineLimit(1).frame(maxWidth: 150, alignment: .trailing)
                }
                if chevron, action != nil, !danger {
                    Icon(.arrowForwardIosRounded, size: 14).foregroundStyle(Palette.textFaint)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .frame(minHeight: 54)
        .contentShape(.rect)
        if let action {
            Button {
                Haptic.tap()
                action()
            } label: { row }
                .buttonStyle(BotDetailsRowPress())
        } else {
            row
        }
    }
}

extension BotDetailsNavRow where Accessory == EmptyView {
    init(icon: Ic?, label: String, detail: String? = nil, value: String? = nil, danger: Bool = false, chevron: Bool = true,
         action: (() -> Void)? = nil)
    {
        self.init(icon: icon, label: label, detail: detail, value: value, danger: danger, chevron: chevron, action: action) { EmptyView() }
    }
}

/// A row with a switch (Flutter's `SwitchListTile.adaptive`), in the app's colours.
struct BotDetailsSwitchRow: View {
    var icon: Ic?
    var title: String
    var detail: String?
    var bold = false
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(spacing: 16) {
            if let icon { Icon(icon, size: 22).foregroundStyle(Palette.text) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16.5, weight: bold ? .semibold : .regular)).tracking(-0.2).foregroundStyle(Palette.text)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineSpacing(1.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(Palette.accent)
                .disabled(disabled)
        }
        .padding(.leading, icon == nil ? 16 : 18)
        .padding(.trailing, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityElement(children: .combine)
    }
}

/// A quiet label over a card, in sentence case (Flutter's `SectionLabel`).
struct BotDetailsLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.leading, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A note in a box (Flutter's `Notice`): red when it is an error, quiet when it is news.
struct BotDetailsNotice: View {
    var text: String
    var error = true
    init(_ text: String, error: Bool = true) {
        self.text = text
        self.error = error
    }
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium)).lineSpacing(3)
            .foregroundStyle(error ? Palette.danger : Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
    }
}

/// A filled field (Flutter's `fieldDecoration` in a sheet): white on the grey, borderless,
/// a ring while typing.
private struct BotDetailsFieldStyle: ViewModifier {
    var external: FocusState<Bool>.Binding?
    @FocusState private var own: Bool
    func body(content: Content) -> some View {
        let focus = external ?? $own
        let focused = focus.wrappedValue
        content
            .font(.system(size: 16))
            .foregroundStyle(Palette.text)
            .tint(Palette.signal)
            .focused(focus)
            .padding(.horizontal, 16).padding(.vertical, 15)
            .background(BotDetailsGround.card, in: .rect(cornerRadius: Radii.md))
            .overlay {
                RoundedRectangle(cornerRadius: Radii.md).strokeBorder(Palette.lineStrong, lineWidth: 1.5).opacity(focused ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

extension View {
    func botDetailsField(focus: FocusState<Bool>.Binding? = nil) -> some View { modifier(BotDetailsFieldStyle(external: focus)) }
}

/// A field's hint, in the faint colour.
func botDetailsHint(_ text: String) -> Text { Text(text).foregroundStyle(Palette.textFaint) }

/// The app's one button (Flutter's `PillButton`): a pill as wide as it can be, a spinner
/// while busy, faded when it can't be pressed. Primary is filled; secondary is glass;
/// ghost is a line; danger stays solid.
struct BotDetailsPill: View {
    enum Kind { case primary, secondary, ghost, danger }
    var label: String
    var icon: Ic?
    var kind: Kind = .primary
    var busy = false
    var enabled = true
    var expand = true
    var action: () -> Void

    var body: some View {
        let fg: Color = switch kind {
        case .primary: Palette.onAccent
        case .danger: Palette.danger
        default: Palette.text
        }
        let live = enabled && !busy
        Button {
            Haptic.tap()
            action()
        } label: {
            ZStack {
                HStack(spacing: 8) {
                    if let icon { Icon(icon, size: 19) }
                    Text(label).font(.system(size: 16, weight: .semibold)).tracking(-0.2).lineLimit(2).multilineTextAlignment(.center)
                }
                .opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(fg) }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: 52)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .danger: Capsule().fill(Palette.raised)
                case .ghost: Capsule().strokeBorder(Palette.lineStrong, lineWidth: 1)
                case .secondary: Color.clear
                }
            }
            .modifier(BotDetailsPillGlass(on: kind == .secondary))
            .contentShape(.capsule)
            .animation(.easeOut(duration: 0.15), value: busy)
        }
        .buttonStyle(PressScale())
        .disabled(!live)
        .opacity(enabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.2), value: enabled)
    }
}

private struct BotDetailsPillGlass: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on {
            // Denser than a floating button's glass, so its label reads on any card.
            content.glassEffect(.regular.tint(Palette.raised.opacity(0.85)).interactive(), in: .capsule)
        } else {
            content
        }
    }
}

/// A grouped page (Flutter's `GroupedPage` with an `AppBar`): a small title in the
/// system's glass bar, the grey ground, cards on it, the soft blur under the bar.
struct BotDetailsPage<Content: View>: View {
    var title: String?
    var horizontal: CGFloat = 20
    var refresh: (() async -> Void)?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, horizontal: CGFloat = 20, refresh: (() async -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.horizontal = horizontal
        self.refresh = refresh
        self.content = content
    }

    var body: some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, horizontal)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .background(BotDetailsGround.page.ignoresSafeArea())
        .navigationTitle(title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        SwiftUI.Group {
            if let refresh { scroll.refreshable { await refresh() } } else { scroll }
        }
    }
}

/// A pop-up card of a form (Flutter's `showGlassSheet`): its title, what is on it, as
/// tall as that and no taller, on the grouped grey, dragged down to close.
struct BotDetailsSheet<Content: View>: View {
    var title: String?
    @ViewBuilder var content: () -> Content
    @State private var height: CGFloat = 420

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let title {
                    Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                }
                content()
            }
            .padding(.horizontal, 20)
            .padding(.top, title == nil ? 8 : 26)
            .padding(.bottom, 16)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.height(height + 34)])
        .presentationDragIndicator(.visible)
        .presentationBackground(BotDetailsGround.page)
    }
}

/// Rows that wrap: chips and swatches, as the Flutter screens lay them out with `Wrap`.
struct BotDetailsFlow: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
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
            if x > bounds.minX, x + size.width > bounds.maxX {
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

/// A choice in a row of choices: a capsule, filled when it is the one picked. Sized as
/// the Flutter chips are: 48 points tall for the designer's and memory's, 40 for a
/// `ChoiceChip`.
struct BotDetailsChip: View {
    var label: String
    var icon: Ic?
    var selected = false
    var size: CGFloat = 14
    var weight: Font.Weight = .medium
    var height: CGFloat = 40
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon { Icon(icon, size: 18) }
                Text(label).font(.system(size: size, weight: weight))
            }
            .foregroundStyle(selected ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 16)
            .frame(minHeight: height)
            .background(selected ? Palette.accent : Palette.raised, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(.smooth(duration: 0.2), value: selected)
    }
}

/// An empty page's icon, title and line (memory's and routines' "Nothing yet").
struct BotDetailsEmpty: View {
    var icon: Ic
    var title: String
    var text: String
    var body: some View {
        VStack(spacing: 10) {
            Icon(icon, size: 44).foregroundStyle(Palette.textFaint)
            Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Palette.text)
            Text(text).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Palette.textDim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .riseIn()
    }
}

/// A round add button floating at the foot of a page (Flutter's `FloatingActionButton`).
struct BotDetailsAddButton: View {
    var label: String
    var action: () -> Void
    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            Icon(.add, size: 24).foregroundStyle(Palette.onAccent).frame(width: 56, height: 56)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .tint(Palette.accent)
        .accessibilityLabel(label)
        .padding(.trailing, 16)
        .padding(.bottom, 16)
    }
}
