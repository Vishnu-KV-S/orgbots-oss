import SwiftUI
import UIKit

// The pieces the Flutter app's projects, task board and calendar are drawn with:
// `glassCard` / `GlassCard`, `RowGroup`, a full-width `PillButton`, `fieldDecoration`,
// chips and `Wrap` — for the screens in Features/Projects and Features/Calendar.

/// A pop-up page's grey (Flutter's `sheetColor`) and the white cards on it (`sheetCardColor`).
enum ProjectsSheet {
    static let ground = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1C1C1E) : UIColor(hex: 0xF2F2F7) })
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2C2C2E) : UIColor(hex: 0xFFFFFF) })
}

/// Flutter's `glassCard`: a soft surface, lighter at its top, with a hairline rim.
struct ProjectsCardSurface: ViewModifier {
    var strong = false
    var face: Color?
    var radius: CGFloat = Radii.lg
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(face ?? (strong ? Palette.raised : Palette.surface))
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.035 : 0.55), .white.opacity(0)], startPoint: .top, endPoint: .bottom)))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(strong ? Palette.lineStrong : (dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)), lineWidth: 0.5))
    }
}

extension View {
    /// A card, as the Flutter app's `GlassCard`; on a sheet, `face` is the sheet's white.
    func projectsCard(strong: Bool = false, face: Color? = nil, radius: CGFloat = Radii.lg) -> some View {
        modifier(ProjectsCardSurface(strong: strong, face: face, radius: radius))
    }

    /// A hairline over a row of a `RowGroup`, from where its text starts.
    func projectsDivider(_ on: Bool, indent: CGFloat = 56) -> some View {
        overlay(alignment: .top) {
            if on { Rectangle().fill(Palette.lineStrong).frame(height: 0.5).padding(.leading, indent) }
        }
    }

    /// A text field as `fieldDecoration` draws one: filled, borderless, a ring while typing.
    func projectsField(face: Color? = nil, focused: Bool = false) -> some View {
        self.font(.system(size: 16))
            .foregroundStyle(Palette.text)
            .tint(Palette.signal)
            .padding(.horizontal, 16).padding(.vertical, 15)
            .background(face ?? Palette.raised, in: .rect(cornerRadius: Radii.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radii.md, style: .continuous).strokeBorder(Palette.lineStrong.opacity(focused ? 1 : 0), lineWidth: 1.5))
    }
}

/// Flutter's `RowGroup`: one card of rows. Give each row after the first a `projectsDivider`.
struct ProjectsRowGroup<Content: View>: View {
    var face: Color?
    @ViewBuilder var content: () -> Content
    init(face: Color? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.face = face
        self.content = content
    }
    var body: some View {
        VStack(spacing: 0) { content() }.projectsCard(face: face)
    }
}

/// A row's press highlight showing on its card, as Flutter's InkWell does.
struct ProjectsRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(Palette.pressed.opacity(configuration.isPressed ? 0.7 : 0))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Flutter's `PillButton` with its `expand` (full width by default, as Flutter's is).
struct ProjectsPill: View {
    var label: String
    var icon: Ic?
    var kind: PillButton.Kind = .primary
    var expand = true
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
                if busy { ProgressView().tint(fg) } else if let icon { Icon(icon, size: 19) }
                Text(label).font(.system(size: 16, weight: .semibold)).tracking(-0.2)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: 52)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .secondary, .danger: Capsule().fill(Palette.raised)
                case .ghost: Capsule().strokeBorder(Palette.lineStrong)
                }
            }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .disabled(busy || !enabled)
    }
}

/// Flutter's `ChoiceChip` / `FilterChip` in the app's theme: raised, the picked one in
/// the accent.
struct ProjectsChip: View {
    var label: String
    var icon: Ic?
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Icon(icon, size: 16) }
                Text(label).font(.system(size: 14, weight: selected ? .semibold : .medium)).lineLimit(1)
            }
            .foregroundStyle(selected ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 12).frame(minHeight: 34)
            .background(selected ? Palette.accent : Palette.raised, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Flutter's `Wrap`: children left to right, onto the next line when full.
struct ProjectsFlow: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + runSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + runSpacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > maxWidth, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.items.isEmpty }
    }
}
