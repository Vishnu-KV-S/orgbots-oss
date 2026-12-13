import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A drive file's icon, by the kind the server gives it (Flutter's `fileIcon`).
func filesIcon(_ f: TeamFile) -> Ic {
    switch f.kind {
    case "image": .imageOutlined
    case "PDF": .pictureAsPdfOutlined
    case "spreadsheet": .tableChartOutlined
    case "presentation": .slideshowOutlined
    case "text": .descriptionOutlined
    default: .insertDriveFileOutlined
    }
}

/// Who changed it last, and when: "Price Tracker · 2h ago".
func filesChangedBy(_ f: TeamFile) -> String {
    let who = f.updatedByKind == "person" && f.updatedByName.isEmpty ? "You" : f.updatedByName
    let when = timeAgo(f.deletedAt ?? f.updatedAt)
    return "\(who.isEmpty ? "" : "\(who) · ")\(when == "now" ? "just now" : "\(when) ago")"
}

/// A folder as a person reads it: `/notes/` → `notes`, `/` → `Top level`.
func filesFolderLabel(_ folder: String) -> String {
    if folder.isEmpty || folder == "/" { return "Top level" }
    var f = folder
    while f.hasPrefix("/") { f.removeFirst() }
    while f.hasSuffix("/") { f.removeLast() }
    return f
}

/// Phosphor glyphs the shared set has no name for (the same font, by codepoint).
extension Ic {
    static let filesShare = Ic(0xE408) // share-network
    static let filesLockOpen = Ic(0xE30A) // lock-simple-open
}

/// One file in a list. `boxed` is the Files tab's row (Flutter's `FileRow`: the kind on a
/// small tile, the name, who changed it); otherwise a team drive's (`_FileRow`: the bare
/// kind icon, the name and lock, who changed it, and the text around a search hit).
struct FilesRow: View {
    var file: TeamFile
    /// Where it lives, when the list mixes several folders or drives.
    var place: String?
    var boxed = true

    var body: some View {
        HStack(spacing: 16) {
            if boxed {
                Icon(filesIcon(file), size: 18)
                    .foregroundStyle(Palette.textDim)
                    .frame(width: 34, height: 34)
                    .background(Palette.raised, in: .rect(cornerRadius: 9))
            } else {
                Icon(filesIcon(file), size: 24).foregroundStyle(Palette.textDim)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name)
                        .font(.system(size: boxed ? 15.5 : 16.5, weight: boxed ? .medium : .semibold))
                        .tracking(boxed ? 0 : -0.2)
                        .foregroundStyle(Palette.text).lineLimit(1)
                    if file.locked {
                        Icon(.lockOutline, size: 15).foregroundStyle(Palette.textFaint)
                            .accessibilityLabel("Locked")
                    }
                }
                Text([place, filesChangedBy(file)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Palette.textFaint).lineLimit(1)
                if !boxed, let snippet = file.snippet.map(preview), !snippet.isEmpty {
                    Text(snippet).font(.system(size: 13.5)).foregroundStyle(Palette.textDim).lineLimit(2).lineSpacing(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: boxed ? 56 : 64)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: the Flutter app's furniture, as these pages use it

/// A grouped page's ground and its cards' face (Flutter's `GroupedPage`: iOS's grouped
/// greys), for the pages that sit on it — a team drive, a new file.
enum FilesGround {
    static let page = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1C1C1E) : UIColor(hex: 0xF2F2F7) })
    static let card = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2C2C2E) : UIColor(hex: 0xFFFFFF) })
}

/// Rows in one rounded card, as Flutter's `RowGroup` draws them: a face a touch brighter
/// at the top, a hairline rim, and the rows' own hairlines between them. `face` is the
/// card's colour (a grouped page's cards are white on its grey).
struct FilesRowGroup<Content: View>: View {
    var face: Color = Palette.surface
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: Radii.lg, style: .continuous)
        VStack(spacing: 0) { content() }
            .background {
                shape.fill(face)
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.035 : 0.55), .clear], startPoint: .top, endPoint: .bottom)))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07), lineWidth: 0.5))
    }
}

/// The hairline between two rows of a `FilesRowGroup`, from where the text starts.
struct FilesRowDivider: View {
    var body: some View {
        Rectangle().fill(Palette.lineStrong).frame(height: 0.5).padding(.leading, 56)
    }
}

/// A row's press: the highlight a Material row shows while it is held.
struct FilesRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Palette.pressed.opacity(0.6) : .clear)
    }
}

/// A notice over a list or a form (Flutter's `Notice`): danger for an error, quiet for
/// an explanation.
struct FilesNotice: View {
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
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.raised, in: .rect(cornerRadius: Radii.md))
    }
}

/// A page that couldn't load: what went wrong, and a way to try again.
struct FilesFailed: View {
    var message: String
    var retry: () async -> Void
    var body: some View {
        VStack(spacing: 10) {
            FilesNotice(message)
            FilesPill(label: "Try again", kind: .secondary) { Task { await retry() } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Flutter's `PillButton`, full width as it is by default there (`expand`).
struct FilesPill: View {
    var label: String
    var icon: Ic?
    var kind: PillButton.Kind = .primary
    var busy = false
    var expand = true
    var action: () -> Void

    var body: some View {
        let fg: Color = switch kind {
        case .primary: Palette.onAccent
        case .danger: Palette.danger
        default: Palette.text
        }
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(fg) } else if let icon { Icon(icon, size: 19) }
                Text(label).font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 22)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: 50)
            .background {
                switch kind {
                case .primary: Capsule().fill(Palette.accent)
                case .secondary, .danger: Capsule().fill(Palette.raised)
                case .ghost: Capsule().fill(.clear)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .disabled(busy)
    }
}

/// An empty list: an icon, what is missing, what would fill it, and a way to start.
struct FilesEmpty<Actions: View>: View {
    var icon: Ic
    var iconSize: CGFloat = 34
    var title: String
    var titleSize: CGFloat = 18
    var titleWeight: Font.Weight = .semibold
    var message: String?
    var messageColor: Color = Palette.textFaint
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            Icon(icon, size: iconSize).foregroundStyle(Palette.textFaint)
            Text(title).font(.system(size: titleSize, weight: titleWeight)).foregroundStyle(Palette.text)
                .multilineTextAlignment(.center)
            if let message {
                Text(message).font(.system(size: 15)).foregroundStyle(messageColor)
                    .multilineTextAlignment(.center).lineSpacing(15 * 0.45 - 4)
            }
            actions()
        }
        .frame(maxWidth: .infinity)
    }
}

extension FilesEmpty where Actions == EmptyView {
    init(icon: Ic, iconSize: CGFloat = 34, title: String, titleSize: CGFloat = 18, titleWeight: Font.Weight = .semibold,
         message: String? = nil, messageColor: Color = Palette.textFaint)
    {
        self.init(icon: icon, iconSize: iconSize, title: title, titleSize: titleSize, titleWeight: titleWeight,
                  message: message, messageColor: messageColor) { EmptyView() }
    }
}

/// A choice in a row of choices that wraps (Flutter's chips over an upload or a space).
struct FilesChip: View {
    var label: String
    var icon: Ic?
    var on: Bool
    var minHeight: CGFloat = 48
    var maxWidth: CGFloat = 260
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon { Icon(icon, size: 16).foregroundStyle(on ? Palette.onAccent : Palette.textDim) }
                Text(label).font(.system(size: 14.5)).lineLimit(1)
                    .foregroundStyle(on ? Palette.onAccent : Palette.text)
            }
            .padding(.horizontal, icon == nil ? 16 : 14)
            .frame(minHeight: minHeight)
            .frame(maxWidth: maxWidth)
            .fixedSize(horizontal: true, vertical: false)
            .background(on ? Palette.accent : Palette.raised, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Lays its views out in rows, wrapping, as Flutter's `Wrap` does.
struct FilesFlow: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            let w = min(size.width, width)
            if !row.items.isEmpty && row.width + spacing + w > width {
                let next = row.y + row.height + runSpacing
                rows.append(row)
                row = Row(y: next)
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + w
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// A row of a short menu in a sheet (Flutter's `pickSourceRows` / `showActions` rows):
/// an icon and a label.
struct FilesMenuRow: View {
    var icon: Ic
    var label: String
    var danger = false
    var inset: CGFloat = 16
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.tap()
            action()
        } label: {
            HStack(spacing: 16) {
                Icon(icon, size: 24)
                Text(label).font(.system(size: 16.5)).tracking(-0.2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(danger ? Palette.danger : Palette.text)
            .padding(.horizontal, inset)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(FilesRowPress())
    }
}

/// Files fetched to the phone with the session, for QuickLook and sharing.
enum FilesDownload {
    /// Downloads into a folder of its own, so two files with the same name never
    /// overwrite each other, and returns where it went.
    nonisolated static func fetch(_ request: URLRequest, name: String) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let (data, response) = try await URLSession(configuration: config).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { throw APIError(message: "HTTP \(status)", status: status) }
        return try save(data, name: name)
    }

    nonisolated static func save(_ data: Data, name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
        let url = dir.appendingPathComponent(safe.isEmpty ? "file" : safe)
        try data.write(to: url)
        return url
    }
}

/// A drive file for the share sheet. It is fetched only when the person picks where it
/// goes, so opening the share sheet never downloads a large file for nothing.
nonisolated struct FilesSharedFile: Transferable {
    let request: URLRequest
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            SentTransferredFile(try await FilesDownload.fetch(file.request, name: file.name))
        }
        .suggestedFileName { $0.name }
    }
}

/// A quiet label over a card of rows inside a padded list (Flutter's `SectionLabel`, in
/// `common.dart`: 6 points in from the card's edge).
struct FilesSectionLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Palette.textDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 22).padding(.bottom, 8).padding(.leading, 6)
    }
}

/// A filled field as Flutter's `fieldDecoration` draws one: borderless, rounded, a ring
/// while typing.
struct FilesFieldStyle: ViewModifier {
    var face: Color = Palette.raised
    var focused = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16).padding(.vertical, 15)
            .background(face, in: .rect(cornerRadius: Radii.md))
            .overlay(RoundedRectangle(cornerRadius: Radii.md).strokeBorder(focused ? Palette.lineStrong : .clear, lineWidth: 1.5))
    }
}

extension View {
    func filesField(face: Color = Palette.raised, focused: Bool = false) -> some View {
        modifier(FilesFieldStyle(face: face, focused: focused))
    }
}
