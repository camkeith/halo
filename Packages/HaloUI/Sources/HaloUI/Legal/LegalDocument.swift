import Foundation

/// One offline legal document, parsed from the bundled Markdown (add-app-settings). Relative links to `privacy.md`
/// and `terms.md` stay inside Halo and keep their `#section` part, which names a heading by its GitHub-style anchor
/// (update-legal-terms, audit round 6, finding 6). `http` and `https` links open in the browser.
public struct LegalDocument: Sendable, Equatable {
    public struct Link: Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            case document(String)
            case browser(URL)
        }

        public var target: Target
        /// The heading a link to `privacy.md#x` or `terms.md#x` points at, as `Block.anchor` spells it.
        public var anchor: String? = nil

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
        /// A heading's GitHub-style anchor, unique in its document; nil for paragraphs and bullets.
        public var anchor: String? = nil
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
        var anchors: [String: Int] = [:]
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
                let parts = inlines(in: String(text))
                // GitHub numbers a repeated heading's anchor: x, x-1, x-2.
                let base = anchor(for: parts.map(\.text).joined())
                let seen = anchors[base, default: 0]
                anchors[base] = seen + 1
                blocks.append(
                    Block(
                        id: blocks.count, kind: .heading(min(level, 3)), inlines: parts,
                        anchor: seen == 0 ? base : "\(base)-\(seen)"))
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

    /// The anchor GitHub and the website give a heading: lowercased, letters, digits, `-` and `_` kept, each space a
    /// hyphen, everything else dropped.
    public static func anchor(for heading: String) -> String {
        String(
            heading.lowercased().compactMap { character -> Character? in
                if character == " " { return "-" }
                if character.isLetter || character.isNumber || character == "-" || character == "_" { return character }
                return nil
            })
    }

    static func link(_ destination: String) -> Link {
        for name in ["privacy", "terms"] where destination.hasPrefix("\(name).md") {
            let fragment = destination.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
            return Link(target: .document(name), anchor: fragment.flatMap { $0.isEmpty ? nil : $0 })
        }
        if let url = URL(string: destination), url.scheme == "https" || url.scheme == "http" {
            return Link(target: .browser(url))
        }
        return Link(target: .document(""))
    }
}
