import Foundation
import HaloNotes
import Testing

/// The per-keystroke `BlockScanner` against the full parse over every fixture
/// (design D3, K2). Styling is cosmetic and never changes text, so the scanner may
/// differ only where a line scanner cannot model a CommonMark rule; each such
/// difference is listed in `knownDifferences` with the rule it comes from.
@Suite struct ScannerDifferentialTests {
    struct Difference: Hashable, CustomStringConvertible {
        var fixture: String
        /// `block` or an inline group: `link`, `tag`, `highlight`, `code`, `footnote`.
        var kind: String
        /// The source text of the block's first line or of the token.
        var text: String

        var description: String { "\(fixture) \(kind) \(text.debugDescription)" }
    }

    static let knownDifferences: Set<Difference> = [
        // CommonMark 4.7, link reference definitions: a definition is not a block of
        // its own and renders nothing; the scanner, which reads one block at a time,
        // sees a paragraph with a URL or autolink in it.
        Difference(
            fixture: "commonmark-sample", kind: "block",
            text: "[ref]: https://example.com/reference \"Reference title\""),
        Difference(fixture: "commonmark-sample", kind: "link", text: "https://example.com/reference"),
        Difference(fixture: "commonmark-sample", kind: "link", text: "https://example.com/collapsed"),
        Difference(fixture: "commonmark-sample", kind: "link", text: "<https://example.com/shortcut>"),
        // CommonMark 6.3 and 6.4, full, collapsed and shortcut reference links and
        // images: they are links only when a definition elsewhere in the note matches,
        // which a one-block scan cannot know. The scanner styles them as text.
        Difference(fixture: "commonmark-sample", kind: "link", text: "[full reference][ref]"),
        Difference(fixture: "commonmark-sample", kind: "link", text: "[collapsed][]"),
        Difference(fixture: "commonmark-sample", kind: "link", text: "[shortcut]"),
        Difference(fixture: "commonmark-sample", kind: "link", text: "![a reference image][ref]"),
    ]

    @Test(arguments: Fixtures.names)
    func blockKindsAgree(name: String) throws {
        let text = try Fixtures.text(name)
        let string = text as NSString
        let lines = LineTable(text)
        let parsed = HaloMarkdown.parse(text).blocks
        let scanned = BlockScanner.scanAll(string)

        func span(_ range: NSRange) -> ClosedRange<Int> {
            lines.line(containing: range.location)...lines.line(containing: max(range.location, NSMaxRange(range) - 1))
        }
        func firstLine(_ range: NSRange) -> String {
            string.substring(with: lines.contentRange(ofLine: lines.line(containing: range.location)))
        }

        var differences: [Difference] = []
        for block in scanned {
            let line = lines.line(containing: block.range.location)
            let containing = parsed.filter { span($0.range).contains(line) }
            if !containing.contains(where: { compatible(block.kind, $0.kind) }) {
                differences.append(Difference(fixture: name, kind: "block", text: firstLine(block.range)))
            }
        }
        let scannedStarts = Set(scanned.map { lines.line(containing: $0.range.location) })
        for block in parsed where block.depth == 0 {
            if !scannedStarts.contains(lines.line(containing: block.range.location)) {
                differences.append(Difference(fixture: name, kind: "block", text: firstLine(block.range)))
            }
        }
        let unexpected = differences.filter { !Self.knownDifferences.contains($0) }
        #expect(unexpected.isEmpty, "\(unexpected)")
    }

    @Test(arguments: Fixtures.names)
    func inlineTokenRangesAgree(name: String) throws {
        let text = try Fixtures.text(name)
        let string = text as NSString
        let document = HaloMarkdown.parse(text)

        struct Token: Hashable {
            var group: String
            var range: NSRange
        }
        var parsed = Set<Token>()
        for link in document.links {
            if case .property = link.kind { continue }
            parsed.insert(Token(group: "link", range: link.range))
        }
        for tag in document.tags where tag.source == .body { parsed.insert(Token(group: "tag", range: tag.range)) }
        for reference in document.footnoteReferences { parsed.insert(Token(group: "footnote", range: reference.range)) }
        for span in document.spans {
            switch span.kind {
            case .highlight: parsed.insert(Token(group: "highlight", range: span.range))
            case .code: parsed.insert(Token(group: "code", range: span.range))
            default: break
            }
        }

        var scanned = Set<Token>()
        for block in BlockScanner.scanAll(string) {
            for token in BlockScanner.tokens(of: block, in: string) {
                let group: String
                switch token.kind {
                case .wikilink, .embed, .link, .image, .autolink, .url: group = "link"
                case .tag: group = "tag"
                case .highlight: group = "highlight"
                case .codeSpan: group = "code"
                case .footnoteReference: group = "footnote"
                default: continue
                }
                scanned.insert(Token(group: group, range: token.range))
            }
        }

        let differences = parsed.symmetricDifference(scanned).map {
            Difference(fixture: name, kind: $0.group, text: string.substring(with: $0.range))
        }
        let unexpected = differences.filter { !Self.knownDifferences.contains($0) }
        #expect(unexpected.isEmpty, "\(unexpected.sorted { $0.description < $1.description })")
    }

    @Test func everyKnownDifferenceStillOccurs() throws {
        // A listed difference that no longer happens is stale and must be removed.
        for difference in Self.knownDifferences {
            #expect(Fixtures.names.contains(difference.fixture), "\(difference)")
            #expect(try Fixtures.text(difference.fixture).contains(difference.text), "\(difference)")
        }
    }

    func compatible(_ scanned: BlockKind, _ parsed: BlockKind) -> Bool {
        switch (scanned, parsed) {
        case (.frontMatter, .frontMatter), (.thematicBreak, .thematicBreak), (.html, .html),
            (.footnoteDefinition, .footnoteDefinition), (.blockQuote, .blockQuote), (.paragraph, .paragraph),
            (.tableRow, .table):
            return true
        case (.heading(let a), .heading(let b)): return a == b
        case (.callout(let a), .callout(let b)): return a == b
        case (.codeBlock(let a), .codeBlock(let b)): return a == b
        case (.listItem(let a), .listItem(let b)): return a == b
        // Paragraphs and code after a blank line inside a list item belong to the item.
        case (.paragraph, .listItem), (.codeBlock, .listItem): return true
        default: return false
        }
    }

    /// The scanner and the parser read a `\|` wikilink in a table row as the same link (task 1.14).
    @Test func escapedPipeInATableRowAgrees() throws {
        let text = "| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |\n\nAfter [[Roadmap\\|x]]"
        let string = text as NSString
        let parsed = HaloMarkdown.parse(text).links
        var scanned: [Link] = []
        for block in BlockScanner.scanAll(string) {
            for token in BlockScanner.tokens(of: block, in: string) where token.kind == .wikilink {
                let link = try #require(
                    BlockScanner.wikilink(at: token.range.location, in: string, inTableRow: block.kind == .tableRow))
                scanned.append(link)
            }
        }
        #expect(parsed.map(\.range) == scanned.map(\.range))
        #expect(parsed.map(\.target) == scanned.map(\.target))
        #expect(scanned.map(\.target) == ["Roadmap", "Roadmap\\"])
        #expect(scanned.first?.display == "the plan")
    }
}
