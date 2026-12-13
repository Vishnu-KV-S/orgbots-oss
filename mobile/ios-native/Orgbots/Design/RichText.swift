import SwiftUI

/// A bot's reply as it reads: paragraphs, headings, lists, quotes and code blocks, with
/// links, **bold**, *italic* and `code` inline — the markdown the bots write.
struct RichText: View {
    var text: String
    var size: CGFloat = 16.5
    /// Headings in the serif face, as a document reads (the chat keeps the sans).
    var serifHeadings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Block.parse(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .textSelection(.enabled)
        .tint(Palette.signal)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: Block) -> some View {
        switch block {
        case .paragraph(let s):
            Text(Self.inline(s)).font(.system(size: size)).lineSpacing(size * 0.32).foregroundStyle(Palette.text)
        case .heading(let level, let s) where serifHeadings:
            Text(Self.inline(s)).font(.system(size: size + CGFloat(max(0, 4 - level)) * 2.5 + 1, design: .serif))
                .tracking(-0.2).foregroundStyle(Palette.text)
                .padding(.top, level <= 2 ? 14 : 8)
        case .heading(let level, let s):
            Text(Self.inline(s)).font(.system(size: size + CGFloat(max(0, 4 - level)) * 2.5, weight: .semibold)).foregroundStyle(Palette.text)
                .padding(.top, 4)
        case .bullet(let depth, let marker, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(.system(size: size)).foregroundStyle(Palette.textDim)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(Self.inline(s)).font(.system(size: size)).lineSpacing(size * 0.28).foregroundStyle(Palette.text)
            }
            .padding(.leading, CGFloat(depth) * 18)
        case .quote(let s):
            Text(Self.inline(s)).font(.system(size: size)).foregroundStyle(Palette.textDim)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Palette.lineStrong).frame(width: 3) }
        case .code(let s):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(s).font(.system(size: size - 3, design: .monospaced)).foregroundStyle(Palette.text).padding(12)
            }
            .background(Palette.surface, in: .rect(cornerRadius: Radii.md))
        case .rule:
            Divider()
        }
    }

    /// Inline markdown — links, bold, italic, code — kept to one paragraph's whitespace.
    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)))
            ?? AttributedString(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = .system(.body, design: .monospaced)
            a[run.range].backgroundColor = Palette.surface
        }
        // Bare addresses become links too.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let plain = String(a.characters)
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = match.url, let r = Range(match.range, in: plain),
                      let lower = AttributedString.Index(r.lowerBound, within: a), let upper = AttributedString.Index(r.upperBound, within: a),
                      a[lower..<upper].link == nil
                else { continue }
                a[lower..<upper].link = url
            }
        }
        return a
    }

    enum Block: Hashable {
        case paragraph(String), heading(Int, String), bullet(Int, String, String), quote(String), code(String), rule

        static func parse(_ text: String) -> [Block] {
            var out: [Block] = []
            var para: [String] = []
            var code: [String]?
            func flush() {
                if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            }
            for raw in text.components(separatedBy: "\n") {
                if code != nil {
                    if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        out.append(.code(code!.joined(separator: "\n"))); code = nil
                    } else { code!.append(raw) }
                    continue
                }
                let line = raw.trimmingCharacters(in: .whitespaces)
                let indent = raw.prefix { $0 == " " }.count / 2
                if line.hasPrefix("```") { flush(); code = []; continue }
                if line.isEmpty { flush(); continue }
                if line == "---" || line == "***" { flush(); out.append(.rule); continue }
                if let m = line.wholeMatch(of: /(#{1,6})\s+(.*)/) { flush(); out.append(.heading(m.1.count, String(m.2))); continue }
                if let m = line.wholeMatch(of: /[-*•]\s+(.*)/) { flush(); out.append(.bullet(indent, "•", String(m.1))); continue }
                if let m = line.wholeMatch(of: /(\d+)[.)]\s+(.*)/) { flush(); out.append(.bullet(indent, "\(m.1).", String(m.2))); continue }
                if let m = line.wholeMatch(of: />\s?(.*)/) { flush(); out.append(.quote(String(m.1))); continue }
                para.append(line)
            }
            if let code { out.append(.code(code.joined(separator: "\n"))) }
            flush()
            return out
        }
    }
}

/// An image the server serves behind the session (a screenshot, a file), loaded with it.
struct AuthImage: View {
    @Environment(Session.self) private var session
    var url: URL
    var contentMode: ContentMode = .fit
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if failed {
                Icon(.image).foregroundStyle(Palette.textFaint)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            do {
                let data = try await session.api.data(url)
                image = UIImage(data: data)
                failed = image == nil
            } catch { failed = true }
        }
    }
}
