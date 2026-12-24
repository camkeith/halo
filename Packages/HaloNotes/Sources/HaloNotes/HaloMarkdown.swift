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
    /// The lines of the text swift-markdown read last: `masked`, or `masked` with empty lines above its tables.
    var readLines: LineTable
    /// With such empty lines, the line of `masked` for each line, from line 0.
    var maskedLines: [Int] = []
    /// Table headers right under the text of a paragraph: the line in `masked`, the byte where its text starts, and
    /// the indent and markers that a line in the same quotes and list items has.
    var headersUnderText: [(line: Int, text: Int, prefix: String)] = []
    /// How far the text of each such header is from its place in `masked`.
    var headerShifts: [Int: Int] = [:]
    /// The quotes and list items around the block being read.
    var containers: [LineContainer] = []
    /// Where the inline text being read is, when swift-markdown's own positions can be wrong.
    var inlineSource: InlineSource?

    var blocks: [Block] = []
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
            // Keep a blank between a lone CR and the next line's LF so they cannot become one CRLF.
            let inFrontMatter = removal.location < (frontMatter?.range.end ?? 0)
            masked.replaceCharacters(in: removal, with: inFrontMatter ? " " : "")
        }
        self.units = units
        self.lines = lines
        self.frontMatter = frontMatter
        self.footnoteCuts = footnoteCuts
        self.masked = masked as String
        self.shifts = shifts
        self.readLines = removals.isEmpty ? lines : LineTable(masked as String)
    }

    // MARK: Ranges

    func offset(_ location: SourceLocation) -> Int {
        let line = maskedLines.isEmpty ? location.line : maskedLines[min(location.line, maskedLines.count - 1)]
        var column = location.column + (headerShifts[line] ?? 0)
        if let shift = shifts[line], column - 1 >= shift.at { column += shift.bytes }
        return lines.utf16Offset(line: line, column: column)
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
        let blockExclusions = exclusions.count
        visitInlineText(document)
        if !headersUnderText.isEmpty {
            (links, spans) = ([], [])
            exclusions.removeLast(exclusions.count - blockExclusions)
            visitInlineText(Document(parsing: textWithEmptyLines(), options: [.disableSmartOpts]))
        }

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
                    guard let link = HaloInline.wikilink(units, at: range.location, limit: range.end),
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
            let fenced = units[range.location] == Unit.backtick || units[range.location] == Unit.tilde
            if depth == 0 { blocks.append(Block(kind: .codeBlock(fenced: fenced), range: range, depth: 0)) }
        case is Markdown.Table:
            if depth == 0 { blocks.append(Block(kind: .table, range: range, depth: 0)) }
        case is ThematicBreak:
            if depth == 0 { blocks.append(Block(kind: .thematicBreak, range: range, depth: 0)) }
        case is HTMLBlock:
            if let full = self.range(markup) { exclusions.append(full) }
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

    // MARK: Where inline text is

    /// Reads the inline text of every block, with the quotes and list items around it.
    mutating func visitInlineText(_ markup: Markup) {
        for child in markup.children {
            switch child {
            case is Paragraph, is Heading:
                inlineSource = paragraphSource(child)
                visitInlines(child)
                inlineSource = nil
            case is BlockQuote, is ListItem:
                guard let line = child.range?.lowerBound.line else { continue }
                var kind = LineContainer.Kind.quote
                if child is ListItem {
                    var prefix = LinePrefix(readLines.bytes(ofLine: line), line: line)
                    for container in containers { _ = prefix.enter(container) }
                    kind = .item(columns: prefix.itemColumns())
                }
                containers.append(LineContainer(kind: kind, firstLine: line))
                visitInlineText(child)
                containers.removeLast()
            case let table as Markdown.Table:
                visitTableText(table)
            default:
                visitInlineText(child)
            }
        }
    }

    /// Only a block of more than one line needs a source of its own: on its first line swift-markdown is right.
    func paragraphSource(_ block: Markup) -> InlineSource? {
        guard let range = block.range, range.upperBound.line > range.lowerBound.line else { return nil }
        var copy = textLines(from: range.lowerBound, through: range.upperBound.line)
        if copy.text.first == UInt8(ascii: "[") {
            copy.lines.removeFirst(min(ReferenceDefinitions.lineCount(in: copy.text), copy.lines.count - 1))
        }
        return InlineSource(
            lines: copy.lines, firstLine: range.lowerBound.line, firstColumn: range.lowerBound.column - 1)
    }

    /// cmark's copy of a paragraph's lines, without the indent and markers in front of them.
    func textLines(from start: SourceLocation, through last: Int) -> (lines: [InlineSource.Line], text: [UInt8]) {
        var result: [InlineSource.Line] = []
        var text: [UInt8] = []
        for number in start.line...last {
            let bytes = readLines.bytes(ofLine: number)
            var line = InlineSource.Line(number: number, offset: start.column - 1, start: text.count)
            if number > start.line {
                var prefix = LinePrefix(bytes, line: number)
                if containers.allSatisfy({ prefix.enter($0) }) {
                    line.offset = prefix.text.offset
                } else {
                    // A line that is not in every container continues the paragraph with its indent.
                    line.padding = prefix.tabRest
                    line.offset = prefix.offset + (prefix.tabRest > 0 ? 1 : 0)
                }
            }
            text += repeatElement(0x20, count: line.padding)
            text += bytes.dropFirst(line.offset)
            line.end = text.count
            line.endsWithBackslash = text.last == UInt8(ascii: "\\")
            text.append(0x0A)
            result.append(line)
        }
        return (result, text)
    }

    /// cmark counts the columns of every row from the table's first line, and takes the backslash out of `\|`.
    mutating func visitTableText(_ table: Markdown.Table) {
        guard let range = table.range else { return }
        let start = range.lowerBound
        // The header is above the delimiter row and the rows of the body, one line each. A row itself can have no
        // range: cmark counts its columns from the table's start, so a short row ends before it starts.
        let headerLine = range.upperBound.line - table.body.childCount - 1
        if headerLine > start.line {
            // cmark gives the text above the header no position, and the header the position of that text.
            var line = LinePrefix(readLines.bytes(ofLine: headerLine), line: headerLine)
            var prefix = ""
            for container in containers {
                _ = line.enter(container)
                switch container.kind {
                case .quote: prefix += "> "
                case .item(let columns): prefix += String(repeating: " ", count: columns)
                }
            }
            headersUnderText.append((headerLine, line.text.offset, prefix))
            return
        }
        visitCells(of: table.head, line: headerLine, tableStart: start, textStart: start.column - 1)
        for (index, row) in table.body.children.enumerated() {
            let line = headerLine + 2 + index
            var prefix = LinePrefix(readLines.bytes(ofLine: line), line: line)
            for container in containers { _ = prefix.enter(container) }
            visitCells(of: row, line: line, tableStart: start, textStart: prefix.text.offset)
        }
    }

    mutating func visitCells(of row: Markup, line number: Int, tableStart: SourceLocation, textStart: Int) {
        let bytes = Array(readLines.bytes(ofLine: number))
        for cell in row.children {
            guard let start = cell.range?.lowerBound else { continue }
            let cellStart = textStart + start.column - tableStart.column
            var line = InlineSource.Line(number: start.line, offset: cellStart, end: .max)
            while line.offset < bytes.count, bytes[line.offset] == 0x20 || bytes[line.offset] == 0x09 {
                line.offset += 1
            }
            let isAfterPipe = cellStart > 0 && cellStart <= bytes.count && bytes[cellStart - 1] == UInt8(ascii: "|")
            let skipped = isAfterPipe ? line.offset - cellStart : 0
            var index = line.offset
            while index < bytes.count, bytes[index] != UInt8(ascii: "|") {
                if bytes[index] == UInt8(ascii: "\\"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "|") {
                    line.takenOut.append(index - line.offset - line.takenOut.count)
                    index += 1
                }
                index += 1
            }
            inlineSource = InlineSource(lines: [line], firstLine: start.line, firstColumn: start.column - 1 + skipped)
            visitInlines(cell)
            inlineSource = nil
        }
    }

    /// `masked` with an empty line above each table header that is right under text, so that swift-markdown reads
    /// the text and the table as two blocks and gives both their positions.
    mutating func textWithEmptyLines() -> String {
        var text: [UInt8] = []
        var headers = headersUnderText[...]
        maskedLines = [0]
        for number in 1...readLines.lineCount {
            var line = readLines.bytes(ofLine: number)
            if let header = headers.first, header.line == number {
                headers.removeFirst()
                let prefix = Array(header.prefix.utf8)
                text += prefix + [0x0A] + prefix
                line = line.dropFirst(header.text)
                // The first pipe of a row can be left out. With it, the header starts no other block.
                let pipe: [UInt8] = line.first == UInt8(ascii: "|") ? [] : [UInt8(ascii: "|")]
                text += pipe
                headerShifts[number] = header.text - prefix.count - pipe.count
                maskedLines.append(number)
            }
            text += line + [0x0A]
            maskedLines.append(number)
        }
        let result = String(decoding: text, as: UTF8.self)
        readLines = LineTable(result)
        return result
    }

    /// The range of an inline child. A parent asks after its children, so that the lines are counted in order.
    mutating func inlineRange(_ child: Markup) -> NSRange? {
        guard let range = child.range else { return nil }
        let located = inlineSource?.locate(child, range) ?? range
        let start = offset(located.lowerBound)
        return NSRange(start, max(start, offset(located.upperBound)))
    }

    // MARK: Inlines from swift-markdown

    mutating func visitInlines(_ markup: Markup) {
        for child in markup.children {
            switch child {
            case is Markdown.Text:
                continue
            case let link as Markdown.Link:
                let inside = exclusions.count
                visitInlines(child)
                if let range = inlineRange(link), range.length > 0, !isInsideWikilink(range) {
                    let destination = link.destination ?? ""
                    let isAutolink = units[range.location] == Unit.lessThan
                    links.append(
                        markdownLink(
                            kind: .link, syntax: isAutolink ? .autolink : .markdown, destination: destination,
                            display: link.plainText, range: range, inside: exclusions[inside...]))
                    exclusions.append(range)
                }
            case let image as Image:
                let inside = exclusions.count
                visitInlines(child)
                if let range = inlineRange(image), range.length > 0 {
                    links.append(
                        markdownLink(
                            kind: .embed, syntax: .markdown, destination: image.source ?? "",
                            display: image.plainText, range: range, inside: exclusions[inside...]))
                    exclusions.append(range)
                }
            case is InlineCode:
                if let range = inlineRange(child) {
                    spans.append(InlineSpan(kind: .code, range: range))
                    exclusions.append(range)
                }
            case is InlineHTML:
                if let range = inlineRange(child) {
                    spans.append(InlineSpan(kind: .html, range: range))
                    exclusions.append(range)
                }
            case is Emphasis, is Strong, is Strikethrough:
                let place = spans.count
                visitInlines(child)
                if let range = inlineRange(child) {
                    let kind: InlineSpan.Kind =
                        child is Emphasis ? .emphasis : child is Strong ? .strong : .strikethrough
                    spans.insert(InlineSpan(kind: kind, range: range), at: place)
                }
            case is SoftBreak:
                inlineSource?.lineBreak(isHard: false)
            case is LineBreak:
                inlineSource?.lineBreak(isHard: true)
            default:
                visitInlines(child)
                _ = inlineRange(child)
            }
        }
    }

    /// swift-markdown reads `[[a]]` as `[` + a link + `]` when the note also defines
    /// `[a]: /x`; that link is part of a wikilink, not a Markdown link (design D3). An image or a link with a
    /// destination in brackets, `[![a](x)](y)` or `[[a](x)]`, is not.
    func isInsideWikilink(_ range: NSRange) -> Bool {
        range.location > 0 && range.end < units.count && units[range.location - 1] == Unit.openBracket
            && units[range.end] == Unit.closeBracket && units[range.location] == Unit.openBracket
            && units[range.end - 1] == Unit.closeBracket
    }

    func markdownLink(
        kind: Link.Kind, syntax: Link.Syntax, destination: String, display: String, range: NSRange,
        inside: ArraySlice<NSRange>
    ) -> Link {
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
            targetRange: destinationRange(in: range, syntax: syntax, inside: inside))
    }

    /// The destination inside `[text](destination)`, or the whole link for an
    /// autolink or a reference link. `inside` holds the code, HTML and links in its text.
    func destinationRange(in range: NSRange, syntax: Link.Syntax, inside: ArraySlice<NSRange>) -> NSRange {
        if syntax == .autolink { return NSRange(range.location + 1, max(range.location + 1, range.end - 1)) }
        var index = range.location
        if units[index] == Unit.bang { index += 1 }
        var depth = 0
        // A bracket in code, HTML or a link inside the text does not end it.
        var skipped = inside.sorted { ($0.location, $1.length) < ($1.location, $0.length) }[...]
        while index < range.end {
            while let next = skipped.first, next.location <= index {
                skipped.removeFirst()
                if next.location == index { index = next.end }
            }
            guard index < range.end else { break }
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
        while start < range.end, Unit.isWhitespace(units[start]) {
            start = Unit.isLineEnd(units[start]) ? textStart(afterLineEnd: start) : start + 1
        }
        if start < range.end, units[start] == Unit.lessThan {
            var end = start + 1
            while end < range.end, units[end] != Unit.greaterThan { end += units[end] == Unit.backslash ? 2 : 1 }
            return NSRange(start + 1, min(end, range.end))
        }
        var end = start
        var parens = 0
        while end < range.end {
            let unit = units[end]
            if unit == Unit.backslash, end + 1 < range.end, isASCIIPunctuation(units[end + 1]) {
                end += 2
                continue
            }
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

    /// Where the text of the line after `end` starts, past the markers of its quotes.
    func textStart(afterLineEnd end: Int) -> Int {
        let last = lines.line(containing: end)
        var place = end + 1
        for line in (inlineSource?.linesRead ?? []).reversed() {
            let start = offset(SourceLocation(line: line.number, column: line.offset + 1, source: nil))
            if lines.line(containing: start) <= last { break }
            place = start
        }
        return place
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
            for exclusion in blockExclusions {
                if cursor < exclusion.location {
                    HaloInline.scan(units, from: cursor, to: min(exclusion.location, region.end), into: &tokens)
                }
                cursor = max(cursor, exclusion.end)
            }
            if cursor < region.end { HaloInline.scan(units, from: cursor, to: region.end, into: &tokens) }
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
