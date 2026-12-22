import Foundation
import HaloCore
import Markdown

/// The full Halo Markdown parse (design D3), run off the main thread: the pre-pass
/// takes out front matter and footnote markers with their exact ranges, the rest
/// goes through swift-markdown with smart punctuation off, and the Halo inline pass
/// scans the source outside code, HTML, autolinks and Markdown links for
/// wikilinks, embeds, tags, highlights, footnote references and URLs.
public enum HaloMarkdown {
    public static func parse(_ text: String) -> NoteDocument {
        var parser = Parser(text)
        return parser.run()
    }

    /// A code block or raw HTML block at any depth, as swift-markdown reads it: what Turn Into must not rewrite
    /// inside a quote, callout or list (add-notes-live-editing D3).
    struct VerbatimBlock: Equatable {
        var isHTML: Bool
        /// From its first line's content to its last line's content end.
        var range: NSRange
        /// 0 at the note's top level; more inside a quote, callout or list item.
        var depth: Int
        /// The code or the raw HTML, without the indent and markers of what holds it.
        var content: String
        /// Raw HTML only: its line count, from its raw text. cmark ends an HTML block in a container a line
        /// short when the block holds a blank line, so `range` alone can miss its last line.
        var lineCount: Int?
    }

    /// The note's code and raw HTML blocks at every depth, from the block pass alone (no inline pass).
    static func verbatimBlocks(_ text: String) -> [VerbatimBlock] {
        var parser = Parser(text)
        let document = Document(parsing: parser.masked, options: [.disableSmartOpts])
        for child in document.children { parser.visitBlock(child, depth: 0) }
        return parser.verbatim
    }

    /// A block that can start on a line, at any depth. Quotes and lists are left out: only what they hold counts.
    enum LineStart: Equatable {
        case item, paragraph, heading, table, rule
        /// With the code or the raw HTML, which a change of indent can alter.
        case code(String)
        case html(String)

        var isCode: Bool {
            if case .code = self { return true }
            return false
        }

        var isVerbatim: Bool {
            switch self {
            case .code, .html: true
            default: false
            }
        }
    }

    /// What starts on each line of the note, by line number from 1, as swift-markdown reads it. A line with nothing
    /// is blank or carries on the block above it.
    static func lineStarts(_ text: String) -> [Int: [LineStart]] {
        var result: [Int: [LineStart]] = [:]
        func visit(_ markup: Markup) {
            var start: LineStart?
            switch markup {
            case is ListItem: start = .item
            case is Paragraph: start = .paragraph
            case is Heading: start = .heading
            case let code as CodeBlock: start = .code(code.code)
            case let html as HTMLBlock: start = .html(html.rawHTML)
            case is Markdown.Table: start = .table
            case is ThematicBreak: start = .rule
            default: break
            }
            if let start, let line = markup.range?.lowerBound.line { result[line, default: []].append(start) }
            if start == nil || start == .item { for child in markup.children { visit(child) } }
        }
        visit(Document(parsing: Parser(text).masked, options: [.disableSmartOpts]))
        return result
    }
}

private struct Parser {
    let units: [UInt16]
    let lines: LineTable
    let frontMatter: FrontMatter.Cut?
    let footnoteCuts: [FootnoteDefinitions.Cut]
    let masked: String
    /// Per line: the UTF-8 byte in the line where a footnote marker was taken out,
    /// and how many bytes it had.
    let shifts: [Int: (at: Int, bytes: Int)]

    var blocks: [Block] = []
    var verbatim: [HaloMarkdown.VerbatimBlock] = []
    var links: [Link] = []
    var tags: [Tag] = []
    var tasks: [TaskItem] = []
    var callouts: [Callout] = []
    var spans: [InlineSpan] = []
    var footnoteReferences: [FootnoteReference] = []
    var exclusions: [NSRange] = []

    init(_ text: String) {
        let units = Array(text.utf16)
        let lines = LineTable(text)
        let frontMatter = FrontMatter.cut(units)
        let footnoteCuts = FootnoteDefinitions.cut(units, blocks: BlockScanner.scanAll(units))
        var removals: [NSRange] = []
        if let frontMatter {
            var position = frontMatter.range.location
            while position < frontMatter.range.end {
                let end = units.lineEnd(from: position)
                removals.append(NSRange(position, end))
                position = units.nextLineStart(afterContentEnd: end)
            }
        }
        var shifts: [Int: (at: Int, bytes: Int)] = [:]
        for cut in footnoteCuts {
            removals.append(cut.markerRange)
            let line = lines.line(containing: cut.markerRange.location)
            let lineStart = lines.contentRange(ofLine: line).location
            let before = units.string(NSRange(lineStart, cut.markerRange.location))
            shifts[line] = (before.utf8.count, units.string(cut.markerRange).utf8.count)
        }
        let masked = NSMutableString(string: text)
        for removal in removals.reversed() where removal.length > 0 {
            masked.deleteCharacters(in: removal)
        }
        self.units = units
        self.lines = lines
        self.frontMatter = frontMatter
        self.footnoteCuts = footnoteCuts
        self.masked = masked as String
        self.shifts = shifts
    }

    // MARK: Ranges

    func offset(_ location: SourceLocation) -> Int {
        var column = location.column
        if let shift = shifts[location.line], column - 1 >= shift.at { column += shift.bytes }
        return lines.utf16Offset(line: location.line, column: column)
    }

    func range(_ markup: Markup) -> NSRange? {
        guard let range = markup.range else { return nil }
        let start = offset(range.lowerBound)
        let end = max(start, offset(range.upperBound))
        return NSRange(start, end)
    }

    func blockRange(_ markup: Markup) -> NSRange? {
        guard let range = range(markup) else { return nil }
        return NSRange(range.location, lines.trimmedBlockEnd(range.end, start: range.location))
    }

    // MARK: Run

    mutating func run() -> NoteDocument {
        let document = Document(parsing: masked, options: [.disableSmartOpts])
        for child in document.children { visitBlock(child, depth: 0) }
        visitInlines(document)

        // Paragraphs swift-markdown saw in footnote text belong to the definition.
        let footnoteRanges = footnoteCuts.map(\.range)
        blocks.removeAll { block in footnoteRanges.contains { NSLocationInRange(block.range.location, $0) } }
        for cut in footnoteCuts {
            blocks.append(Block(kind: .footnoteDefinition, range: cut.range, depth: 0))
            exclusions.append(cut.markerRange)
        }
        if let frontMatter {
            blocks.append(Block(kind: .frontMatter, range: frontMatter.range, depth: 0))
        }
        blocks.sort { ($0.range.location, $0.depth) < ($1.range.location, $1.depth) }
        assignStandaloneBlockIDs()
        haloInlinePass()

        let properties = frontMatter.map { FrontMatterReader.read(units, cut: $0) } ?? []
        var aliases: [String] = []
        for property in properties {
            let items: [(String, NSRange)]
            switch property.value {
            case .scalar(let value): items = [(value, property.valueRanges[0])]
            case .list(let values): items = Array(zip(values, property.valueRanges))
            default: items = []
            }
            switch property.nameKey {
            case "tags", "tag":
                for (value, range) in items { tags.append(contentsOf: frontMatterTags(value, range)) }
            case "aliases", "alias":
                aliases.append(contentsOf: items.map(\.0).filter { !$0.isEmpty })
            default:
                for (_, range) in items {
                    guard
                        let link = HaloInline.wikilink(units, at: range.location, limit: range.end, inTableRow: false),
                        link.kind == .link, link.range == range
                    else { continue }
                    var propertyLink = link
                    propertyLink.kind = .property(name: property.name)
                    links.append(propertyLink)
                }
            }
        }

        let byLocation: (NSRange, NSRange) -> Bool = { ($0.location, $0.length) < ($1.location, $1.length) }
        return NoteDocument(
            frontMatter: frontMatter,
            blocks: blocks,
            links: links.sorted { byLocation($0.range, $1.range) },
            tags: tags.sorted { byLocation($0.range, $1.range) },
            aliases: aliases,
            properties: properties,
            tasks: tasks,
            footnotes: footnoteCuts.map {
                Footnote(label: $0.label, range: $0.range, textRange: $0.textRange, text: units.string($0.textRange))
            },
            footnoteReferences: footnoteReferences,
            callouts: callouts.sorted { byLocation($0.range, $1.range) },
            spans: spans.sorted { byLocation($0.range, $1.range) })
    }

    // MARK: Blocks

    mutating func visitBlock(_ markup: Markup, depth: Int) {
        guard let range = blockRange(markup) else { return }
        switch markup {
        case let heading as Heading:
            var block = Block(kind: .heading(level: heading.level), range: range, depth: depth)
            var title = heading.plainText
            if let id = HaloInline.blockID(units, from: range.location, to: range.end) {
                block.blockIDRange = id
                block.blockID = units.string(NSRange(id.location + 1, id.end))
                if title.hasSuffix("^" + block.blockID!) {
                    title.removeLast(block.blockID!.count + 1)
                    while title.last?.isWhitespace == true { title.removeLast() }
                }
            }
            block.headingText = title
            blocks.append(block)
        case is Paragraph:
            guard depth == 0 else { return }
            var block = Block(kind: .paragraph, range: range, depth: 0)
            setBlockID(&block, within: range)
            blocks.append(block)
        case let list as ListItemContainer:
            let ordered = list is OrderedList
            if depth == 0 { blocks.append(Block(kind: .list(ordered: ordered), range: range, depth: 0)) }
            for item in list.listItems { visitListItem(item, ordered: ordered, depth: depth + 1) }
        case let quote as BlockQuote:
            let line = BlockScanner.line(units, at: units.lineStart(containing: range.location))
            let (_, first) = units.indentation(line.start, line.end)
            var kind = BlockKind.blockQuote
            if let type = BlockScanner.calloutType(units, max(first, range.location), line.end) {
                kind = .callout(type: type)
                callouts.append(Callout(type: type, title: calloutTitle(line), range: range))
            }
            if depth == 0 {
                var block = Block(kind: kind, range: range, depth: 0)
                if let last = quote.children.reversed().first(where: { $0 is Paragraph }),
                    let lastRange = blockRange(last)
                {
                    setBlockID(&block, within: lastRange)
                }
                blocks.append(block)
            }
            for child in quote.children { visitBlock(child, depth: depth + 1) }
        case let code as CodeBlock:
            if let full = self.range(code) { exclusions.append(full) }
            verbatim.append(HaloMarkdown.VerbatimBlock(isHTML: false, range: range, depth: depth, content: code.code))
            let fenced = units[range.location] == Unit.backtick || units[range.location] == Unit.tilde
            if depth == 0 { blocks.append(Block(kind: .codeBlock(fenced: fenced), range: range, depth: 0)) }
        case is Markdown.Table:
            if depth == 0 { blocks.append(Block(kind: .table, range: range, depth: 0)) }
        case is ThematicBreak:
            if depth == 0 { blocks.append(Block(kind: .thematicBreak, range: range, depth: 0)) }
        case let html as HTMLBlock:
            if let full = self.range(markup) { exclusions.append(full) }
            let raw = html.rawHTML
            let lineCount = raw.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } + (raw.utf8.last == 0x0A ? 0 : 1)
            verbatim.append(
                HaloMarkdown.VerbatimBlock(
                    isHTML: true, range: range, depth: depth, content: raw, lineCount: lineCount))
            if depth == 0 { blocks.append(Block(kind: .html, range: range, depth: 0)) }
        default:
            for child in markup.children { visitBlock(child, depth: depth + 1) }
        }
    }

    mutating func visitListItem(_ item: ListItem, ordered: Bool, depth: Int) {
        guard let range = blockRange(item) else { return }
        var block = Block(kind: .listItem(ordered: ordered), range: range, depth: depth)
        if let paragraph = item.child(at: 0) as? Paragraph, let paragraphRange = blockRange(paragraph) {
            setBlockID(&block, within: paragraphRange)
        }
        blocks.append(block)
        if let checkbox = item.checkbox {
            let line = BlockScanner.line(units, at: range.location)
            let (_, first) = units.indentation(line.start, line.end)
            if var box = BlockScanner.listMarkerEnd(units, first, line.end) {
                while box < line.end, Unit.isSpaceOrTab(units[box]) { box += 1 }
                if box + 2 < line.end, units[box] == Unit.openBracket, units[box + 2] == Unit.closeBracket {
                    tasks.append(
                        TaskItem(range: range, markerRange: NSRange(box, box + 3), isChecked: checkbox == .checked))
                }
            }
        }
        for child in item.children { visitBlock(child, depth: depth) }
    }

    func setBlockID(_ block: inout Block, within range: NSRange) {
        guard let id = HaloInline.blockID(units, from: range.location, to: range.end),
            !exclusions.contains(where: { NSIntersectionRange($0, id).length > 0 })
        else { return }
        block.blockIDRange = id
        block.blockID = units.string(NSRange(id.location + 1, id.end))
    }

    /// A paragraph that is only `^id`, after a list, quote, callout, table or code
    /// block, names that block (Obsidian's rule for structured blocks).
    mutating func assignStandaloneBlockIDs() {
        var previous: Int?
        for index in blocks.indices where blocks[index].depth == 0 {
            defer { previous = index }
            guard blocks[index].kind == .paragraph, let id = blocks[index].blockIDRange,
                id.location == blocks[index].range.location, let previous, blocks[previous].blockID == nil
            else { continue }
            switch blocks[previous].kind {
            case .list, .blockQuote, .callout, .table, .codeBlock:
                blocks[previous].blockID = blocks[index].blockID
                blocks[previous].blockIDRange = id
                blocks[index].blockID = nil
                blocks[index].blockIDRange = nil
            default:
                break
            }
        }
    }

    func calloutTitle(_ line: BlockScanner.Line) -> String? {
        var index = line.start
        while index < line.end, units[index] != Unit.closeBracket { index += 1 }
        index += 1
        if index < line.end, units[index] == Unit.plus || units[index] == Unit.hyphen { index += 1 }
        let (start, end) = HaloInline.trim(units, min(index, line.end), line.end)
        return start < end ? units.string(NSRange(start, end)) : nil
    }

    // MARK: Inlines from swift-markdown

    mutating func visitInlines(_ markup: Markup) {
        for child in markup.children {
            switch child {
            case let link as Markdown.Link:
                if let range = range(link), !isInsideWikilink(range) {
                    exclusions.append(range)
                    let destination = link.destination ?? ""
                    let isAutolink = units[range.location] == Unit.lessThan
                    links.append(
                        markdownLink(
                            kind: .link, syntax: isAutolink ? .autolink : .markdown, destination: destination,
                            display: link.plainText, range: range))
                }
                visitInlines(child)
            case let image as Image:
                if let range = range(image), !isInsideWikilink(range) {
                    exclusions.append(range)
                    links.append(
                        markdownLink(
                            kind: .embed, syntax: .markdown, destination: image.source ?? "",
                            display: image.plainText, range: range))
                }
                visitInlines(child)
            case is InlineCode:
                if let range = range(child) {
                    spans.append(InlineSpan(kind: .code, range: range))
                    exclusions.append(range)
                }
            case is InlineHTML:
                if let range = range(child) {
                    spans.append(InlineSpan(kind: .html, range: range))
                    exclusions.append(range)
                }
            case is Emphasis, is Strong, is Strikethrough:
                if let range = range(child) {
                    let kind: InlineSpan.Kind =
                        child is Emphasis ? .emphasis : child is Strong ? .strong : .strikethrough
                    spans.append(InlineSpan(kind: kind, range: range))
                }
                visitInlines(child)
            default:
                visitInlines(child)
            }
        }
    }

    /// swift-markdown reads `[[a]]` as `[` + a link + `]` when the note also defines
    /// `[a]: /x`; that link is part of a wikilink, not a Markdown link (design D3).
    func isInsideWikilink(_ range: NSRange) -> Bool {
        range.location > 0 && range.end < units.count && units[range.location - 1] == Unit.openBracket
            && units[range.end] == Unit.closeBracket
    }

    func markdownLink(kind: Link.Kind, syntax: Link.Syntax, destination: String, display: String, range: NSRange)
        -> Link
    {
        var anchor: Link.Anchor?
        var targetKey: String?
        if Link.scheme(of: destination) == nil {
            var path = destination
            if let hash = path.firstIndex(of: "#") {
                let fragment = String(path[path.index(after: hash)...]).removingPercentEncoding ?? ""
                if fragment.hasPrefix("^") {
                    anchor = .block(String(fragment.dropFirst()))
                } else if !fragment.isEmpty {
                    anchor = .heading(fragment)
                }
                path = String(path[..<hash])
            }
            let name = (path.removingPercentEncoding ?? path).split(separator: "/").last.map(String.init) ?? ""
            targetKey = HaloInline.noteKey(name)
        }
        return Link(
            kind: kind, syntax: syntax, target: destination, targetKey: targetKey, anchor: anchor,
            display: display.isEmpty ? nil : display, range: range,
            targetRange: destinationRange(in: range, syntax: syntax))
    }

    /// The destination inside `[text](destination)`, or the whole link for an
    /// autolink or a reference link.
    func destinationRange(in range: NSRange, syntax: Link.Syntax) -> NSRange {
        if syntax == .autolink { return NSRange(range.location + 1, max(range.location + 1, range.end - 1)) }
        var index = range.location
        if units[index] == Unit.bang { index += 1 }
        var depth = 0
        while index < range.end {
            let unit = units[index]
            if unit == Unit.backslash {
                index += 2
                continue
            }
            if unit == Unit.openBracket { depth += 1 }
            if unit == Unit.closeBracket {
                depth -= 1
                if depth == 0 { break }
            }
            index += 1
        }
        guard index + 1 < range.end, units[index + 1] == Unit.openParen else { return range }
        var start = index + 2
        while start < range.end, Unit.isWhitespace(units[start]) { start += 1 }
        if start < range.end, units[start] == Unit.lessThan {
            var end = start + 1
            while end < range.end, units[end] != Unit.greaterThan { end += 1 }
            return NSRange(start + 1, end)
        }
        var end = start
        var parens = 0
        while end < range.end {
            let unit = units[end]
            if Unit.isWhitespace(unit) { break }
            if unit == Unit.openParen { parens += 1 }
            if unit == Unit.closeParen {
                if parens == 0 { break }
                parens -= 1
            }
            end += 1
        }
        return NSRange(start, end)
    }

    // MARK: The Halo inline pass

    mutating func haloInlinePass() {
        let sortedExclusions = exclusions.sorted { $0.location < $1.location }
        var tokens: [HaloInline.Token] = []
        var exclusionIndex = 0
        for block in blocks where block.depth == 0 {
            switch block.kind {
            case .paragraph, .heading, .list, .blockQuote, .callout, .table, .footnoteDefinition:
                break
            default:
                continue
            }
            let region = block.range
            while exclusionIndex < sortedExclusions.count, sortedExclusions[exclusionIndex].end <= region.location {
                exclusionIndex += 1
            }
            var cursor = region.location
            var footnoteCode: [NSRange] = []
            if block.kind == .footnoteDefinition {
                footnoteCode = HaloInline.codeSpans(units, from: region.location, to: region.end)
                for span in footnoteCode where !spans.contains(where: { $0.range == span }) {
                    spans.append(InlineSpan(kind: .code, range: span))
                }
            }
            let blockExclusions =
                (Array(sortedExclusions[exclusionIndex...].prefix { $0.location < region.end })
                + footnoteCode).sorted { $0.location < $1.location }
            // Table cells read `\|` as a wikilink's display separator (add-notes-live-editing D2).
            let inTableRow = block.kind == .table
            for exclusion in blockExclusions {
                if cursor < exclusion.location {
                    HaloInline.scan(
                        units, from: cursor, to: min(exclusion.location, region.end), inTableRow: inTableRow,
                        into: &tokens)
                }
                cursor = max(cursor, exclusion.end)
            }
            if cursor < region.end {
                HaloInline.scan(units, from: cursor, to: region.end, inTableRow: inTableRow, into: &tokens)
            }
        }
        for token in tokens {
            switch token.kind {
            case .wikilink, .embed, .url:
                if let link = token.link { links.append(link) }
            case .tag:
                tags.append(Tag(path: token.text ?? "", range: token.range, source: .body))
            case .highlight:
                spans.append(InlineSpan(kind: .highlight, range: token.range))
            case .footnoteReference:
                footnoteReferences.append(FootnoteReference(label: token.text ?? "", range: token.range))
            }
        }
    }

    /// Front matter tag values: a leading `#` is dropped; a scalar may hold several
    /// tags separated by commas or spaces.
    func frontMatterTags(_ value: String, _ range: NSRange) -> [Tag] {
        var result: [Tag] = []
        var index = range.location
        let end = range.end
        while index < end {
            while index < end, Unit.isSpaceOrTab(units[index]) || units[index] == Unit.comma { index += 1 }
            var start = index
            while index < end, !Unit.isSpaceOrTab(units[index]), units[index] != Unit.comma { index += 1 }
            if start < index, units[start] == Unit.hash { start += 1 }
            var pathEnd = index
            while pathEnd > start, units[pathEnd - 1] == Unit.slash { pathEnd -= 1 }
            if start < pathEnd {
                result.append(
                    Tag(
                        path: units.string(NSRange(start, pathEnd)), range: NSRange(start, pathEnd),
                        source: .frontMatter))
            }
        }
        // A quoted value with escapes no longer matches its source; keep it whole.
        if result.isEmpty || units.string(range) != value {
            var path = value.trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("#") { path.removeFirst() }
            return path.isEmpty ? [] : [Tag(path: path, range: range, source: .frontMatter)]
        }
        return result
    }
}
