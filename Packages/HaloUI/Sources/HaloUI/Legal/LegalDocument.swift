import Foundation

/// One offline legal document, parsed from the bundled Markdown (add-app-settings). Relative links to `privacy.md`
/// and `terms.md` stay inside Halo. `http` and `https` links open in the browser.
public struct LegalDocument: Sendable, Equatable {
    public struct Link: Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            case document(String)
            case browser(URL)
        }

        public var target: Target

        public var opensInBrowser: Bool {
            if case .browser = target { return true }
            return false
        }
    }

    public struct Inline: Sendable, Equatable {
        public enum Style: Sendable, Equatable {
            case plain
            case strong
            case link(Link)
        }

        public var text: String
        public var style: Style
    }

    public struct Block: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case heading(Int)
            case paragraph
            case bullet
        }

        public var id: Int
        public var kind: Kind
        public var inlines: [Inline]
    }

    public var title: String
    public var blocks: [Block]

    public init(title: String, blocks: [Block]) {
        self.title = title
        self.blocks = blocks
    }

    /// Parses the heading, paragraph, list, bold and link subset the Privacy Policy and Terms use.
    public static func parse(_ markdown: String) -> LegalDocument {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flushParagraph() {
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            paragraph.removeAll()
            guard !text.isEmpty else { return }
            blocks.append(Block(id: blocks.count, kind: .paragraph, inlines: inlines(in: text)))
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flushParagraph()
                continue
            }
            if line.hasPrefix("#") {
                flushParagraph()
                let level = line.prefix { $0 == "#" }.count
                let text = line.drop { $0 == "#" || $0 == " " }
                blocks.append(
                    Block(id: blocks.count, kind: .heading(min(level, 3)), inlines: inlines(in: String(text))))
                continue
            }
            if line.hasPrefix("- ") {
                flushParagraph()
                blocks.append(Block(id: blocks.count, kind: .bullet, inlines: inlines(in: String(line.dropFirst(2)))))
                continue
            }
            paragraph.append(line)
        }
        flushParagraph()
        let title =
            blocks.first { if case .heading(1) = $0.kind { return true } else { return false } }
            .map { $0.inlines.map(\.text).joined() } ?? "Halo"
        return LegalDocument(title: title, blocks: blocks)
    }

    static func inlines(in text: String) -> [Inline] {
        var inlines: [Inline] = []
        var rest = text[...]
        while !rest.isEmpty {
            if rest.hasPrefix("**"), let end = rest.dropFirst(2).range(of: "**") {
                let body = rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound]
                if !body.isEmpty { inlines.append(Inline(text: String(body), style: .strong)) }
                rest = rest[end.upperBound...]
                continue
            }
            if rest.hasPrefix("["), let close = rest.range(of: "]("),
                let end = rest[close.upperBound...].firstIndex(of: ")")
            {
                let label = rest[rest.index(after: rest.startIndex)..<close.lowerBound]
                let destination = rest[close.upperBound..<end]
                if !label.isEmpty {
                    inlines.append(Inline(text: String(label), style: .link(link(String(destination)))))
                }
                rest = rest[rest.index(after: end)...]
                continue
            }
            let next = rest.dropFirst().firstIndex { $0 == "*" || $0 == "[" } ?? rest.endIndex
            let plain = rest[..<next]
            if !plain.isEmpty { inlines.append(Inline(text: String(plain), style: .plain)) }
            rest = rest[next...]
        }
        return inlines
    }

    static func link(_ destination: String) -> Link {
        if destination.hasPrefix("privacy.md") { return Link(target: .document("privacy")) }
        if destination.hasPrefix("terms.md") { return Link(target: .document("terms")) }
        if let url = URL(string: destination), url.scheme == "https" || url.scheme == "http" {
            return Link(target: .browser(url))
        }
        return Link(target: .document(""))
    }
}
