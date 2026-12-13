import QuickLook
import SwiftUI
import UIKit

// The files a bot's reply carries, as Claude shows them: a document as a card with its
// first page on a grey panel, a picture as itself. A tap on either zooms it open.

/// A reply's files: its pictures, then a card for each document.
struct ReplyFiles: View {
    var botId: String
    var files: [Attachment]

    var body: some View {
        let images = files.filter(\.isImage)
        let docs = files.filter { !$0.isImage }
        VStack(alignment: .leading, spacing: 12) {
            if !images.isEmpty { ImageStrip(botId: botId, images: images) }
            ForEach(docs) { DocCard(botId: botId, file: $0) }
        }
    }
}

// MARK: documents

/// Documents already opened, so a card and its viewer never fetch the same file twice.
@MainActor
enum DocStore {
    static var files: [String: TeamFile] = [:]

    static func load(_ api: API, botId: String, fileId: String) async throws -> TeamFile {
        if let f = files[fileId] { return f }
        return try await fetch(api, botId: botId, fileId: fileId)
    }

    /// The document as it is now, past the cache: a bot may have rewritten it since.
    static func fetch(_ api: API, botId: String, fileId: String) async throws -> TeamFile {
        let f = try await api.getFile(botId, fileId: fileId)
        files[fileId] = f
        return f
    }

    /// The document's title: its first `# heading`, else its name without the extension.
    static func title(_ file: Attachment, _ doc: TeamFile?) -> String {
        if let first = heading(doc?.content) { return first }
        let name = file.name
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    /// The text under the title (the heading that became the title is not repeated).
    static func body(_ doc: TeamFile?) -> String {
        guard let text = doc?.content else { return "" }
        guard heading(text) != nil else { return text }
        var lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { lines.remove(at: i) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func heading(_ text: String?) -> String? {
        guard let text,
              let line = text.split(separator: "\n", omittingEmptySubsequences: true).first,
              let m = String(line).wholeMatch(of: /\s*#\s+(.+)/) else { return nil }
        return String(m.1).trimmingCharacters(in: .whitespaces)
    }

    /// What it is, in a word, under the card's title.
    static func kind(_ file: Attachment) -> String {
        switch file.kind {
        case "PDF": return "PDF"
        case "Word document": return "Word document"
        case "spreadsheet": return "Spreadsheet"
        case "presentation": return "Presentation"
        case "video": return "Video"
        case "audio": return "Audio"
        default:
            let ext = file.name.split(separator: ".").last.map { $0.lowercased() } ?? ""
            switch ext {
            case "md", "markdown", "txt", "rtf", "": return "Doc"
            case "csv", "tsv": return "Table"
            case "html", "htm": return "Page"
            default: return ext.count <= 5 ? ext.uppercased() : "File"
            }
        }
    }
}

/// A document in a reply: its first page, small, on a grey panel, fading out at the
/// foot; its title and what it is under that. A tap zooms the card open into the page.
struct DocCard: View {
    @Environment(Session.self) private var session
    var botId: String
    var file: Attachment
    @State private var doc: TeamFile?
    @State private var open = false
    @Namespace private var zoom

    var body: some View {
        TapButton {
            Haptic.tap()
            open = true
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                DocThumb(title: DocStore.title(file, doc), date: doc?.updatedAt, text: DocStore.body(doc), loaded: doc != nil)
                    .frame(height: 214)
                    .clipShape(.rect(cornerRadius: 20, style: .continuous))
                    .padding(8)
                VStack(alignment: .leading, spacing: 4) {
                    Text(DocStore.title(file, doc))
                        .font(.system(size: 17, weight: .semibold)).lineSpacing(3)
                        .foregroundStyle(Palette.text).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(DocStore.kind(file)).font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                }
                .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.bg, in: .rect(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Palette.line))
            .matchedTransitionSource(id: file.id, in: zoom) { $0.clipShape(.rect(cornerRadius: 28, style: .continuous)) }
        }
        .accessibilityLabel("\(DocStore.title(file, doc)), \(DocStore.kind(file)). Open")
        .fullScreenCover(isPresented: $open) {
            DocViewer(botId: botId, file: file, doc: $doc)
                .navigationTransition(.zoom(sourceID: file.id, in: zoom))
        }
        .task(id: file.id) {
            guard doc == nil else { return }
            let loaded = try? await DocStore.load(session.api, botId: botId, fileId: file.id)
            withAnimation(.smooth(duration: 0.35)) { doc = loaded }
        }
    }
}

/// The card's panel: the page as the viewer draws it, shrunk, on grey.
private struct DocThumb: View {
    var title: String
    var date: Date?
    var text: String
    var loaded: Bool

    /// The page is laid out at a phone's reading width, then drawn at this scale.
    private static let scale: CGFloat = 0.62

    var body: some View {
        ZStack(alignment: .top) {
            Palette.surface
            GeometryReader { g in
                // Nothing to draw until the panel has a width (its first layout is zero).
                let paper = max(64, g.size.width - 76)
                VStack(alignment: .leading, spacing: 0) {
                    DocPage(title: title, date: date, text: String(text.prefix(1200)), compact: true)
                        .frame(width: (paper - 32) / Self.scale, alignment: .leading)
                        .scaleEffect(Self.scale, anchor: .topLeading)
                        .frame(width: paper - 32, alignment: .topLeading)
                        .padding(16)
                        .opacity(loaded ? 1 : 0.0)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 0.98)],
                                             startPoint: .top, endPoint: .bottom))
                }
                .frame(width: paper, height: g.size.height + 40, alignment: .topLeading)
                .background(Palette.bg, in: .rect(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.06), radius: 10, y: 2)
                .padding(.top, 24)
                .frame(width: g.size.width)
            }
            .allowsHitTesting(false)
        }
    }
}

/// A document as it reads: its title in the serif, the day it was last written on a
/// small grey tag, then the text with serif headings.
struct DocPage: View {
    var title: String
    var date: Date?
    var text: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 29, design: .serif)).tracking(-0.4).lineSpacing(1)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            if let date {
                Text(date.formatted(.dateTime.month(.abbreviated).day().year()))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.textDim)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.surface, in: .rect(cornerRadius: 6, style: .continuous))
                    .padding(.top, 10)
            }
            if !text.isEmpty {
                RichText(text: text, size: 16, serifHeadings: true)
                    .padding(.top, compact ? 22 : 30)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A document opened over the chat: a close button, and share and more in a capsule,
/// floating over the page as it scrolls. The page fades in once its text has come.
struct DocViewer: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    var botId: String
    var file: Attachment
    @Binding var doc: TeamFile?
    @State private var failed = false
    @State private var opening = false
    @State private var original: URL?

    private var rawURL: URL { session.api.rawFileURL(botId, fileId: file.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DocPage(title: DocStore.title(file, doc), date: doc?.updatedAt, text: DocStore.body(doc))
                if doc == nil {
                    SwiftUI.Group {
                        if failed {
                            Text("This document couldn’t be loaded.").font(.system(size: 15)).foregroundStyle(Palette.textFaint)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 220)
                } else if DocStore.body(doc).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(file.kind == "text" ? "This document is empty." : "There’s no text in this \(DocStore.kind(file).lowercased()) to show here.")
                        .font(.system(size: 15)).foregroundStyle(Palette.textFaint).padding(.top, 28)
                    if file.kind != "text" {
                        FilesPill(label: "Open the original", icon: .openInNew, kind: .secondary, busy: opening) { Task { await openOriginal() } }
                            .padding(.top, 16)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 84).padding(.bottom, 48)
            .animation(.smooth(duration: 0.35), value: doc?.id)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Palette.bg.ignoresSafeArea())
        .overlay(alignment: .top) { bar }
        .quickLookPreview($original)
        .task {
            // Opened, it reads the file as it is now: the card's copy may be older.
            do {
                let loaded = try await DocStore.fetch(session.api, botId: botId, fileId: file.id)
                if loaded.version != doc?.version || doc == nil {
                    withAnimation(.smooth(duration: 0.35)) { doc = loaded }
                }
            } catch is CancellationError {} catch {
                if doc == nil { withAnimation { failed = true } }
            }
        }
    }

    private var bar: some View {
        HStack {
            Button {
                Haptic.tap()
                dismiss()
            } label: {
                Icon(.close, size: 21).foregroundStyle(Palette.text).frame(width: 46, height: 46).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Close")
            Spacer()
            HStack(spacing: 0) {
                ShareLink(item: FilesSharedFile(request: session.api.request(rawURL), name: file.name),
                          preview: SharePreview(DocStore.title(file, doc))) {
                    Icon(.filesShare, size: 20).foregroundStyle(Palette.text).frame(width: 52, height: 46).contentShape(.rect)
                }
                .accessibilityLabel("Share")
                Menu {
                    if let text = doc?.content, !text.isEmpty {
                        Button { UIPasteboard.general.string = text; session.say("Copied") } label: {
                            Label { Text("Copy text") } icon: { Icon(.copyRounded) }
                        }
                    }
                    Button { Task { await openOriginal() } } label: {
                        Label { Text("Open the original") } icon: { Icon(.openInNew) }
                    }
                } label: {
                    Icon(.more, size: 20).foregroundStyle(Palette.text).frame(width: 52, height: 46).contentShape(.rect)
                }
                .accessibilityLabel("More")
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    /// The file itself in QuickLook: a PDF's pages, a Word document as Word lays it out.
    private func openOriginal() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        do {
            let url = try await FilesDownload.fetch(session.api.request(rawURL), name: file.name)
            if QLPreviewController.canPreview(url as NSURL) { original = url } else { session.say("Nothing on this phone could open \(file.name).") }
        } catch {
            session.say("Couldn’t open \(file.name).")
        }
    }
}

// MARK: pictures

/// Pictures already loaded, so the viewer opens on the same image the chat shows,
/// with nothing to wait for while it zooms open.
@MainActor
enum ImageStore {
    private static let cache = NSCache<NSURL, UIImage>()

    static func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    static func load(_ api: API, _ url: URL) async throws -> UIImage {
        if let image = cached(url) { return image }
        let data = try await api.data(url)
        guard let image = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
        // Decoded now, off the first frame the viewer draws.
        let ready = await image.byPreparingForDisplay() ?? image
        cache.setObject(ready, forKey: url as NSURL)
        return ready
    }
}

/// A picture from the server, kept once loaded; it fades in as it arrives.
struct CachedImage: View {
    @Environment(Session.self) private var session
    var url: URL
    var contentMode: ContentMode = .fit
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image = image ?? ImageStore.cached(url) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else if failed {
                Icon(.image).foregroundStyle(Palette.textFaint)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            guard ImageStore.cached(url) == nil else { return }
            do {
                let loaded = try await ImageStore.load(session.api, url)
                withAnimation(.easeOut(duration: 0.25)) { image = loaded }
            } catch is CancellationError {} catch { failed = true }
        }
    }
}

/// A reply's pictures: one shown large, several in a row to slide through.
private struct ImageStrip: View {
    @Environment(Session.self) private var session
    var botId: String
    var images: [Attachment]
    @State private var opened: Int?
    @Namespace private var zoom

    var body: some View {
        let items = images.map { ImageViewer.Item(id: $0.id, url: session.api.rawFileURL(botId, fileId: $0.id), name: $0.name) }
        SwiftUI.Group {
            if items.count == 1 {
                thumb(items[0], 0)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(maxWidth: 320)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            thumb(item, i).frame(width: 168, height: 168)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
        .fullScreenCover(item: Binding(get: { opened.map { Opened(index: $0) } }, set: { opened = $0?.index })) { o in
            ImageViewer(images: items, start: o.index)
                .navigationTransition(.zoom(sourceID: items[o.index].id, in: zoom))
        }
    }

    private struct Opened: Identifiable { var index: Int; var id: Int { index } }

    private func thumb(_ item: ImageViewer.Item, _ i: Int) -> some View {
        TapButton {
            Haptic.tap()
            opened = i
        } label: {
            Color.clear
                .overlay { CachedImage(url: item.url, contentMode: .fill) }
                .background(Palette.surface)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line))
                .matchedTransitionSource(id: item.id, in: zoom) { $0.clipShape(.rect(cornerRadius: 18, style: .continuous)) }
        }
        .accessibilityLabel("\(item.name). Open")
    }
}

/// Pictures full screen, on black: pinch or double-tap to zoom (to where you tapped),
/// drag about when zoomed, slide between pictures, swipe down to close. A tap hides
/// the buttons, or brings them back.
struct ImageViewer: View {
    struct Item: Identifiable, Hashable {
        var id: String
        var url: URL
        var name: String
    }

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    var images: [Item]
    @State private var index: Int
    @State private var chrome = true

    init(images: [Item], start: Int = 0) {
        self.images = images
        _index = State(initialValue: start)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(images.enumerated()), id: \.element.id) { i, item in
                    ZoomPage(url: item.url) {
                        withAnimation(.easeOut(duration: 0.2)) { chrome.toggle() }
                    }
                    .tag(i)
                    .ignoresSafeArea()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if chrome { bar.transition(.opacity) }
        }
        .statusBarHidden(!chrome)
        .preferredColorScheme(.dark)
    }

    private var bar: some View {
        let item = images[min(index, images.count - 1)]
        return HStack {
            Button {
                Haptic.tap()
                dismiss()
            } label: {
                Icon(.close, size: 21).foregroundStyle(.white).frame(width: 46, height: 46).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Close")
            Spacer()
            if images.count > 1 {
                Text("\(index + 1) of \(images.count)").font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 36)
                    .glassEffect(.regular, in: .capsule)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: index)
                Spacer()
            }
            ShareLink(item: FilesSharedFile(request: session.api.request(item.url), name: item.name), preview: SharePreview(item.name)) {
                Icon(.filesShare, size: 20).foregroundStyle(.white).frame(width: 46, height: 46).contentShape(.circle)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Share")
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }
}

/// One picture of the viewer, in a zooming scroll view.
private struct ZoomPage: View {
    @Environment(Session.self) private var session
    var url: URL
    var onTap: () -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image = image ?? ImageStore.cached(url) {
                ZoomScroll(image: image, onTap: onTap)
            } else if failed {
                Text("The picture couldn’t be loaded.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: url) {
            guard ImageStore.cached(url) == nil else { return }
            do {
                let loaded = try await ImageStore.load(session.api, url)
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            } catch is CancellationError {} catch { failed = true }
        }
    }
}

/// UIKit's zooming scroll view: the pinch, the pan and the bounce feel as they do in
/// Photos. The picture fits the screen and stays centred while it is smaller than it.
private struct ZoomScroll: UIViewRepresentable {
    var image: UIImage
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FittingScrollView {
        let s = FittingScrollView()
        s.delegate = context.coordinator
        s.minimumZoomScale = 1
        s.maximumZoomScale = 5
        s.bouncesZoom = true
        s.showsVerticalScrollIndicator = false
        s.showsHorizontalScrollIndicator = false
        s.contentInsetAdjustmentBehavior = .never
        s.decelerationRate = .fast
        s.backgroundColor = .clear
        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        s.addSubview(iv)
        s.imageView = iv

        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        s.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        s.addGestureRecognizer(single)
        context.coordinator.onTap = onTap
        return s
    }

    func updateUIView(_ s: FittingScrollView, context: Context) {
        context.coordinator.onTap = onTap
        if s.imageView?.image !== image {
            s.imageView?.image = image
            s.refit()
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTap: () -> Void = {}

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? FittingScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { scrollView.setNeedsLayout() }

        @objc func singleTap() { onTap() }

        /// In to where it was tapped, or back out.
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let s = g.view as? FittingScrollView, let iv = s.imageView else { return }
            if s.zoomScale > 1.01 {
                s.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: iv)
                let scale: CGFloat = 2.5
                let size = CGSize(width: s.bounds.width / scale, height: s.bounds.height / scale)
                s.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

final class FittingScrollView: UIScrollView {
    var imageView: UIImageView?
    private var fittedTo: CGSize = .zero

    func refit() {
        fittedTo = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let iv = imageView, let image = iv.image, bounds.width > 0, bounds.height > 0 else { return }
        if fittedTo != bounds.size {
            zoomScale = 1
            let fit = min(bounds.width / max(image.size.width, 1), bounds.height / max(image.size.height, 1))
            iv.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * fit, height: image.size.height * fit))
            contentSize = iv.frame.size
            fittedTo = bounds.size
        }
        // Centred while smaller than the screen.
        let dx = max(0, (bounds.width - contentSize.width) / 2)
        let dy = max(0, (bounds.height - contentSize.height) / 2)
        iv.center = CGPoint(x: contentSize.width / 2 + dx, y: contentSize.height / 2 + dy)
    }
}
