import Foundation

/// The per-keystroke block scanner (design D3): a line scanner that approximates
/// CommonMark closely enough for styling. It classifies blocks, carries a small
/// state across block boundaries (inside front matter, inside a fence, inside a
/// table, inside a list or footnote), and tokenizes the inline syntax of one block.
/// It never changes text.
///
/// Blocks are runs of lines between blank lines, further split so that each
/// heading, list item, table row and thematic break is its own block. Fenced code
/// and front matter that contain blank lines become several blocks whose end
/// state says the fence or front matter is still open.
public enum BlockScanner {
    public struct Fence: Sendable, Hashable {
        /// The fence character, a backtick or a tilde.
        public var marker: Character
        public var length: Int
        /// The opening line's indent in columns: more than three only inside a list item.
        public var indent: Int

        public init(marker: Character, length: Int, indent: Int = 0) {
            self.marker = marker
            self.length = length
            self.indent = indent
        }
    }

    /// The context a blank line does not end: indented lines after it continue it.
    public enum Container: Sendable, Hashable {
        case list
        case footnote
    }

    /// The state at a block boundary. A rescan can stop once the state at a block
    /// end equals the stored one.
    public struct State: Sendable, Hashable {
        public var inFrontMatter = false
        public var fence: Fence?
        public var inTable = false
        public var container: Container?

        public init() {}

        public static let initial = State()
    }

    public struct ScannedBlock: Sendable, Equatable {
        public var kind: BlockKind
        /// From the first line's start to the last line's content end.
        public var range: NSRange
        /// The start of the line after the block.
        public var next: Int
        public var entryState: State
        public var endState: State
    }

    public struct InlineToken: Sendable, Equatable {
        public enum Kind: Sendable, Hashable {
            /// Syntax with no content of its own: heading hashes, list bullets, task
            /// boxes, quote markers, table pipes, footnote labels, setext underlines.
            case marker
            case codeSpan
            case emphasis
            case strong
            case strikethrough
            case highlight
            case wikilink
            case embed
            case link
            case image
            case autolink
            case url
            case tag
            case blockID
            case footnoteReference
        }

        public var kind: Kind
        public var range: NSRange
    }

    // MARK: Public entry points

    /// Every block of `text`, from the start.
    public static func scanAll(_ text: NSString) -> [ScannedBlock] {
        scanAll(NSStringUnits(text))
    }

    /// The block containing `offset`, scanning forward from `start` (a line start at
    /// which `state` holds). An offset in the blank lines before a block returns
    /// that block; nil when no block follows.
    public static func scanBlock(
        containing offset: Int, in text: NSString, from start: Int = 0, state: State = .initial
    ) -> ScannedBlock? {
        let units = NSStringUnits(text)
        var position = start
        var state = state
        while let block = nextBlock(units, at: position, state: state) {
            if offset < block.next || block.next >= units.count { return block }
            position = block.next
            state = block.endState
        }
        return nil
    }

    /// The inline tokens of one block, in source order. Tokens may nest (a tag
    /// inside emphasis); code spans and links are never entered.
    public static func tokens(of block: ScannedBlock, in text: NSString) -> [InlineToken] {
        tokens(of: block, in: NSStringUnits(text))
    }

    /// The wikilink or embed starting at `offset` (where a `.wikilink` or `.embed`
    /// token starts), with its target, anchor and display; nil when there is none.
    /// `inTableRow` says the offset is in a table row, where `\|` separates the display text.
    public static func wikilink(at offset: Int, in text: NSString, inTableRow: Bool) -> Link? {
        HaloInline.wikilink(NSStringUnits(text), at: offset, limit: text.length, inTableRow: inTableRow)
    }

    // MARK: Scanning

    static func scanAll<T: UTF16Text>(_ text: T) -> [ScannedBlock] {
        var blocks: [ScannedBlock] = []
        var position = 0
        var state = State.initial
        while let block = nextBlock(text, at: position, state: state) {
            blocks.append(block)
            position = block.next
            state = block.endState
        }
        return blocks
    }

    struct Line {
        var start: Int
        var end: Int
        var next: Int
    }

    static func line<T: UTF16Text>(_ text: T, at start: Int) -> Line {
        let end = text.lineEnd(from: start)
        return Line(start: start, end: end, next: text.nextLineStart(afterContentEnd: end))
    }

    static func nextBlock<T: UTF16Text>(_ text: T, at start: Int, state entry: State) -> ScannedBlock? {
        var state = entry
        var current = line(text, at: start)
        while current.start < text.count, text.isBlank(current.start, current.end) {
            if state.fence == nil, !state.inFrontMatter { state.inTable = false }
            current = line(text, at: current.next)
        }
        guard current.start < text.count else { return nil }
        let entryState = state
        let first = current
        var last = current
        var kind: BlockKind

        func block(_ kind: BlockKind, through last: Line, _ state: State) -> ScannedBlock {
            ScannedBlock(
                kind: kind, range: NSRange(first.start, last.end), next: last.next, entryState: entryState,
                endState: state)
        }

        // Inside front matter or a fence: lines up to a blank line or the closing line.
        if state.inFrontMatter || state.fence != nil {
            let (last, end) = insideRun(text, from: first, state: state)
            return block(state.inFrontMatter ? .frontMatter : .codeBlock(fenced: true), through: last, end)
        }

        let classified = classify(text, first, state: state, atDocumentStart: first.start == 0)
        let indent = text.indentation(first.start, first.end).columns
        // A block indented into an item leaves the list open. Fences do so at any indent.
        let isNested = state.container == .list && indent >= 2
        switch classified {
        case .frontMatterOpen, .fenceOpen:
            if case .fenceOpen(let fence) = classified {
                state.fence = fence
                kind = .codeBlock(fenced: true)
            } else {
                state.inFrontMatter = true
                kind = .frontMatter
            }
            state.inTable = false
            if state.container != .list { state.container = nil }
            let rest = line(text, at: first.next)
            if rest.start >= text.count || text.isBlank(rest.start, rest.end) {
                return block(kind, through: first, state)
            }
            let (last, end) = insideRun(text, from: rest, state: state)
            return block(kind, through: last, end)
        case .heading(let level):
            if !isNested { state.container = nil }
            state.inTable = false
            return block(.heading(level: level), through: first, state)
        case .thematicBreak:
            if !isNested { state.container = nil }
            state.inTable = false
            return block(.thematicBreak, through: first, state)
        case .tableRow:
            if !isNested { state.container = nil }
            state.inTable = true
            return block(.tableRow, through: first, state)
        case .listItem(let ordered):
            state.container = .list
            state.inTable = false
            kind = .listItem(ordered: ordered)
            last = continueLazily(text, after: first, state: state, allowQuote: false)
            return block(kind, through: last, state)
        case .quote(let calloutType):
            if !isNested { state.container = nil }
            state.inTable = false
            kind = calloutType.map { .callout(type: $0) } ?? .blockQuote
            last = continueLazily(text, after: first, state: state, allowQuote: true)
            return block(kind, through: last, state)
        case .footnoteDefinition:
            state.container = .footnote
            state.inTable = false
            last = continueLazily(text, after: first, state: state, allowQuote: false)
            return block(.footnoteDefinition, through: last, state)
        case .html:
            if !isNested { state.container = nil }
            state.inTable = false
            last = continueUntilBlank(text, after: first, indent: indent, state: state)
            return block(.html, through: last, state)
        case .indented:
            state.inTable = false
            if state.container == .list {
                last = continueLazily(text, after: first, state: state, allowQuote: false)
                return block(.paragraph, through: last, state)
            }
            if state.container == .footnote {
                last = continueLazily(text, after: first, state: state, allowQuote: false)
                return block(.footnoteDefinition, through: last, state)
            }
            last = continueIndentedCode(text, after: first)
            return block(.codeBlock(fenced: false), through: last, state)
        case .text:
            state.inTable = false
            if !isNested { state.container = nil }
            var line = first
            while true {
                let following = self.line(text, at: line.next)
                if following.start >= text.count || text.isBlank(following.start, following.end) { break }
                if startsOuterItem(text, following, indent: indent, state: state) { break }
                let isInItem = !isNested || text.indentation(following.start, following.end).columns >= indent
                if isInItem, let level = setextLevel(text, following) {
                    return block(.heading(level: level), through: following, state)
                }
                if interruptsParagraph(text, following, indent: indent, state: state) { break }
                line = following
            }
            return block(.paragraph, through: line, state)
        }
    }

    /// Lines inside front matter or a fence from `first`, up to a blank line or the
    /// closing line, with the state after them.
    static func insideRun<T: UTF16Text>(_ text: T, from first: Line, state: State) -> (Line, State) {
        var state = state
        var current = first
        while true {
            if state.inFrontMatter, isFrontMatterClose(text, current) {
                state.inFrontMatter = false
                return (current, state)
            }
            if let fence = state.fence, isFenceClose(text, current, fence) {
                state.fence = nil
                return (current, state)
            }
            let following = line(text, at: current.next)
            if following.start >= text.count || text.isBlank(following.start, following.end) {
                return (current, state)
            }
            current = following
        }
    }

    /// Lines that continue a list item, quote or footnote: text, indented lines and
    /// (for quotes) more `>` lines, up to a blank line or another block's start.
    static func continueLazily<T: UTF16Text>(_ text: T, after first: Line, state: State, allowQuote: Bool) -> Line {
        var last = first
        while true {
            let following = line(text, at: last.next)
            if following.start >= text.count || text.isBlank(following.start, following.end) { return last }
            switch classify(text, following, state: state, atDocumentStart: false) {
            case .text, .indented:
                break
            case .quote where allowQuote:
                break
            default:
                return last
            }
            last = following
        }
    }

    /// Lines of an indented code block from `first`: the following lines indented four columns or more. CommonMark
    /// ends indented code at the first line that is not indented, so a raw HTML line or a paragraph straight after
    /// it is not code (run audit round 4 B3).
    static func continueIndentedCode<T: UTF16Text>(_ text: T, after first: Line) -> Line {
        var last = first
        while true {
            let following = line(text, at: last.next)
            if following.start >= text.count || following.start <= last.start { return last }
            if text.isBlank(following.start, following.end) { return last }
            if text.indentation(following.start, following.end).columns < 4 { return last }
            last = following
        }
    }

    static func continueUntilBlank<T: UTF16Text>(_ text: T, after first: Line, indent: Int, state: State) -> Line {
        var last = first
        while true {
            let following = line(text, at: last.next)
            if following.start >= text.count || text.isBlank(following.start, following.end) { return last }
            if startsOuterItem(text, following, indent: indent, state: state) { return last }
            last = following
        }
    }

    /// Whether `line`, right under a block `indent` columns deep in a list, is a list item further out: it ends the item
    /// that holds the block, and so the block, whatever its number.
    static func startsOuterItem<T: UTF16Text>(_ text: T, _ line: Line, indent: Int, state: State) -> Bool {
        guard state.container == .list, text.indentation(line.start, line.end).columns < indent,
            case .listItem = classify(text, line, state: state, atDocumentStart: false)
        else { return false }
        return true
    }

    /// Whether `line` ends the paragraph right above it, which sits `indent` columns deep.
    static func interruptsParagraph<T: UTF16Text>(_ text: T, _ line: Line, indent: Int, state: State) -> Bool {
        // Four columns past the paragraph nothing starts a block, in a list either.
        let isDeep = text.indentation(line.start, line.end).columns >= indent + 4
        switch classify(text, line, state: isDeep ? State() : state, atDocumentStart: false) {
        case .heading, .fenceOpen, .thematicBreak, .quote, .html:
            return true
        case .listItem(let ordered):
            // An ordered item interrupts a paragraph only when it starts at 1.
            guard ordered else { return !isEmptyListItem(text, line) }
            let (_, first) = text.indentation(line.start, line.end)
            return text[first] == 0x31 && !Unit.isASCIIDigit(text[first + 1]) && !isEmptyListItem(text, line)
        default:
            return false
        }
    }

    // MARK: Line classification

    enum LineClass: Equatable {
        case frontMatterOpen
        case fenceOpen(Fence)
        case heading(Int)
        case thematicBreak
        case tableRow
        case listItem(ordered: Bool)
        case quote(calloutType: String?)
        case footnoteDefinition
        case html
        case indented
        case text
    }

    static func firstContentOffset<T: UTF16Text>(_ text: T) -> Int {
        text.count > 0 && text[0] == Unit.byteOrderMark ? 1 : 0
    }

    static func classify<T: UTF16Text>(_ text: T, _ line: Line, state: State, atDocumentStart: Bool) -> LineClass {
        let (indent, first) = text.indentation(line.start, line.end)
        if atDocumentStart, state == .initial, isFrontMatterOpen(text, line), hasFrontMatterClose(text, after: line) {
            return .frontMatterOpen
        }
        let nested = state.container == .list
        if indent >= 4 {
            if nested, listMarkerEnd(text, first, line.end) != nil { return .listItem(ordered: isOrdered(text, first)) }
            if nested, var fence = fence(text, first, line.end) {
                fence.indent = indent
                return .fenceOpen(fence)
            }
            return .indented
        }
        guard first < line.end else { return .text }
        let unit = text[first]
        if let level = atxLevel(text, first, line.end) { return .heading(level) }
        if let fence = fence(text, first, line.end) { return .fenceOpen(fence) }
        if isThematicBreak(text, first, line.end) { return .thematicBreak }
        if state.inTable, unit != Unit.greaterThan, listMarkerEnd(text, first, line.end) == nil { return .tableRow }
        if listMarkerEnd(text, first, line.end) != nil { return .listItem(ordered: isOrdered(text, first)) }
        if unit == Unit.greaterThan { return .quote(calloutType: calloutType(text, first, line.end)) }
        if isFootnoteDefinitionStart(text, first, line.end) { return .footnoteDefinition }
        if isHTMLStart(text, first, line.end) { return .html }
        if isTableHeader(text, line) { return .tableRow }
        return .text
    }

    static func isFrontMatterOpen<T: UTF16Text>(_ text: T, _ line: Line) -> Bool {
        let start = line.start == 0 ? firstContentOffset(text) : line.start
        return text.matches("---", at: start) && text.isBlank(start + 3, line.end)
    }

    static func isFrontMatterClose<T: UTF16Text>(_ text: T, _ line: Line) -> Bool {
        (text.matches("---", at: line.start) || text.matches("...", at: line.start))
            && line.end >= line.start + 3 && text.isBlank(line.start + 3, line.end)
    }

    static func hasFrontMatterClose<T: UTF16Text>(_ text: T, after opener: Line) -> Bool {
        var current = line(text, at: opener.next)
        while current.start < text.count {
            if isFrontMatterClose(text, current) { return true }
            current = line(text, at: current.next)
        }
        return false
    }

    static func atxLevel<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Int? {
        var index = first
        while index < end, text[index] == Unit.hash { index += 1 }
        let level = index - first
        guard (1...6).contains(level), index == end || Unit.isSpaceOrTab(text[index]) else { return nil }
        return level
    }

    static func fence<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Fence? {
        guard first < end else { return nil }
        let unit = text[first]
        guard unit == Unit.backtick || unit == Unit.tilde else { return nil }
        var index = first
        while index < end, text[index] == unit { index += 1 }
        let length = index - first
        guard length >= 3 else { return nil }
        if unit == Unit.backtick {
            for rest in index..<end where text[rest] == Unit.backtick { return nil }
        }
        return Fence(marker: unit == Unit.backtick ? "`" : "~", length: length)
    }

    static func isFenceClose<T: UTF16Text>(_ text: T, _ line: Line, _ fence: Fence) -> Bool {
        let (indent, first) = text.indentation(line.start, line.end)
        // A closing fence sits at most three columns past its block's edge, which the opening line's indent stands
        // for inside a list item.
        guard indent < fence.indent + 4 else { return false }
        let unit: UInt16 = fence.marker == "`" ? Unit.backtick : Unit.tilde
        var index = first
        while index < line.end, text[index] == unit { index += 1 }
        return index - first >= fence.length && text.isBlank(index, line.end)
    }

    static func isThematicBreak<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Bool {
        guard first < end else { return false }
        let unit = text[first]
        guard unit == Unit.hyphen || unit == Unit.star || unit == Unit.underscore else { return false }
        var count = 0
        for index in first..<end {
            let current = text[index]
            if current == unit {
                count += 1
            } else if !Unit.isSpaceOrTab(current) {
                return false
            }
        }
        return count >= 3
    }

    static func setextLevel<T: UTF16Text>(_ text: T, _ line: Line) -> Int? {
        let (indent, first) = text.indentation(line.start, line.end)
        guard indent < 4, first < line.end else { return nil }
        let unit = text[first]
        guard unit == Unit.equals || unit == Unit.hyphen else { return nil }
        var index = first
        while index < line.end, text[index] == unit { index += 1 }
        guard text.isBlank(index, line.end) else { return nil }
        return unit == Unit.equals ? 1 : 2
    }

    /// The offset after a list marker and its following space, or nil.
    static func listMarkerEnd<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Int? {
        guard first < end else { return nil }
        let unit = text[first]
        var index = first
        if unit == Unit.hyphen || unit == Unit.plus || unit == Unit.star {
            index += 1
        } else {
            while index < end, index - first < 9, Unit.isASCIIDigit(text[index]) { index += 1 }
            guard index > first, index < end, text[index] == Unit.period || text[index] == Unit.closeParen else {
                return nil
            }
            index += 1
        }
        if index == end { return index }
        guard Unit.isSpaceOrTab(text[index]) else { return nil }
        return index + 1
    }

    static func isOrdered<T: UTF16Text>(_ text: T, _ first: Int) -> Bool { Unit.isASCIIDigit(text[first]) }

    static func isEmptyListItem<T: UTF16Text>(_ text: T, _ line: Line) -> Bool {
        let (_, first) = text.indentation(line.start, line.end)
        guard let markerEnd = listMarkerEnd(text, first, line.end) else { return false }
        return text.isBlank(markerEnd, line.end)
    }

    static func calloutType<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> String? {
        var index = first + 1
        while index < end, Unit.isSpaceOrTab(text[index]) { index += 1 }
        guard text.matches("[!", at: index) else { return nil }
        var close = index + 2
        while close < end, text[close] != Unit.closeBracket {
            let unit = text[close]
            guard Unit.isASCIIAlphanumeric(unit) || unit == Unit.hyphen || unit == Unit.underscore else { return nil }
            close += 1
        }
        guard close < end, close > index + 2 else { return nil }
        return text.string(NSRange(index + 2, close)).lowercased()
    }

    /// `[^label]:` at `first`, returning the offset after the colon.
    static func footnoteMarkerEnd<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Int? {
        guard text.matches("[^", at: first) else { return nil }
        var index = first + 2
        while index < end, text[index] != Unit.closeBracket {
            if Unit.isWhitespace(text[index]) || text[index] == Unit.openBracket { return nil }
            index += 1
        }
        guard index > first + 2, index + 1 < end, text[index + 1] == Unit.colon else { return nil }
        return index + 2
    }

    static func isFootnoteDefinitionStart<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Bool {
        footnoteMarkerEnd(text, first, end) != nil
    }

    static func isHTMLStart<T: UTF16Text>(_ text: T, _ first: Int, _ end: Int) -> Bool {
        guard first + 1 < end, text[first] == Unit.lessThan else { return false }
        let next = text[first + 1]
        if next == Unit.bang || next == Unit.question { return true }
        var index = first + 1
        if next == Unit.slash { index += 1 }
        guard index < end, Unit.isASCIILetter(text[index]) else { return false }
        while index < end, Unit.isASCIIAlphanumeric(text[index]) || text[index] == Unit.hyphen { index += 1 }
        return index == end || Unit.isSpaceOrTab(text[index]) || text[index] == Unit.greaterThan
            || text[index] == Unit.slash
    }

    static func isTableHeader<T: UTF16Text>(_ text: T, _ line: Line) -> Bool {
        guard containsPipe(text, line.start, line.end), line.next < text.count else { return false }
        let delimiter = self.line(text, at: line.next)
        guard let columns = delimiterColumns(text, delimiter) else { return false }
        return cellCount(text, line.start, line.end) == columns
    }

    static func containsPipe<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int) -> Bool {
        var index = start
        while index < end {
            if text[index] == Unit.backslash {
                index += 2
                continue
            }
            if text[index] == Unit.pipe { return true }
            index += 1
        }
        return false
    }

    /// The number of columns of a GFM delimiter row, or nil when the line is not one.
    static func delimiterColumns<T: UTF16Text>(_ text: T, _ line: Line) -> Int? {
        let (indent, first) = text.indentation(line.start, line.end)
        guard indent < 4, containsPipe(text, first, line.end) else { return nil }
        var columns = 0
        var sawDash = false
        var index = first
        var end = text.trimmedEnd(first, line.end)
        if index < end, text[index] == Unit.pipe { index += 1 }
        if end > index, text[end - 1] == Unit.pipe { end -= 1 }
        while index <= end {
            let unit = index < end ? text[index] : Unit.pipe
            if unit == Unit.pipe {
                guard sawDash else { return nil }
                columns += 1
                sawDash = false
            } else if unit == Unit.hyphen {
                sawDash = true
            } else if unit != Unit.colon, !Unit.isSpaceOrTab(unit) {
                return nil
            }
            index += 1
        }
        return columns
    }

    static func cellCount<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int) -> Int {
        let (_, first) = text.indentation(start, end)
        var index = first
        var last = text.trimmedEnd(first, end)
        if index < last, text[index] == Unit.pipe { index += 1 }
        if last > index, text[last - 1] == Unit.pipe, text[max(last - 2, 0)] != Unit.backslash { last -= 1 }
        var cells = 1
        while index < last {
            if text[index] == Unit.backslash {
                index += 2
                continue
            }
            if text[index] == Unit.pipe { cells += 1 }
            index += 1
        }
        return cells
    }

    // MARK: Inline tokens

    static func tokens<T: UTF16Text>(of block: ScannedBlock, in text: T) -> [InlineToken] {
        var tokens: [InlineToken] = []
        let start = block.range.location
        let end = block.range.end
        let firstLine = line(text, at: start)
        let (_, first) = text.indentation(firstLine.start, firstLine.end)
        var inlineStart = first
        var inlineEnd = end
        switch block.kind {
        case .frontMatter, .codeBlock, .html, .thematicBreak, .list, .table:
            return []
        case .heading:
            if let level = atxLevel(text, first, firstLine.end) {
                tokens.append(InlineToken(kind: .marker, range: NSRange(first, first + level)))
                inlineStart = first + level
            } else {
                // A setext heading: the underline is a marker.
                let lastLineStart = text.lineStart(containing: end)
                tokens.append(InlineToken(kind: .marker, range: NSRange(lastLineStart, end)))
                inlineEnd = max(start, lastLineStart - 1)
                while inlineEnd > start, Unit.isLineEnd(text[inlineEnd - 1]) { inlineEnd -= 1 }
            }
        case .listItem:
            if let markerEnd = listMarkerEnd(text, first, firstLine.end) {
                let bulletEnd = text.trimmedEnd(first, markerEnd)
                tokens.append(InlineToken(kind: .marker, range: NSRange(first, bulletEnd)))
                inlineStart = markerEnd
                if markerEnd + 2 < firstLine.end, text[markerEnd] == Unit.openBracket,
                    text[markerEnd + 2] == Unit.closeBracket,
                    markerEnd + 3 == firstLine.end || Unit.isSpaceOrTab(text[markerEnd + 3])
                {
                    tokens.append(InlineToken(kind: .marker, range: NSRange(markerEnd, markerEnd + 3)))
                    inlineStart = markerEnd + 3
                }
            }
        case .blockQuote, .callout:
            var current = firstLine
            while current.start < end {
                let (_, lineFirst) = text.indentation(current.start, current.end)
                if lineFirst < current.end, text[lineFirst] == Unit.greaterThan {
                    tokens.append(InlineToken(kind: .marker, range: NSRange(lineFirst, lineFirst + 1)))
                }
                current = line(text, at: current.next)
            }
            inlineStart = first + 1
        case .footnoteDefinition:
            if let markerEnd = footnoteMarkerEnd(text, first, firstLine.end) {
                tokens.append(InlineToken(kind: .marker, range: NSRange(first, markerEnd)))
                inlineStart = markerEnd
            }
        case .tableRow:
            if delimiterColumns(text, firstLine) != nil {
                return [InlineToken(kind: .marker, range: NSRange(first, text.trimmedEnd(first, firstLine.end)))]
            }
            var index = first
            while index < firstLine.end {
                if text[index] == Unit.backslash {
                    index += 2
                    continue
                }
                if text[index] == Unit.pipe {
                    tokens.append(InlineToken(kind: .marker, range: NSRange(index, index + 1)))
                }
                index += 1
            }
        case .paragraph:
            break
        }
        if inlineStart < inlineEnd {
            inline(text, from: inlineStart, to: inlineEnd, inTableRow: block.kind == .tableRow, into: &tokens)
        }
        if canCarryBlockID(block.kind), let id = HaloInline.blockID(text, from: inlineStart, to: inlineEnd),
            !tokens.contains(where: { NSIntersectionRange($0.range, id).length > 0 && $0.kind != .marker })
        {
            tokens.append(InlineToken(kind: .blockID, range: id))
        }
        return tokens.sorted { ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length) }
    }

    static func canCarryBlockID(_ kind: BlockKind) -> Bool {
        switch kind {
        case .paragraph, .heading, .listItem, .blockQuote, .callout, .footnoteDefinition: true
        default: false
        }
    }

    /// Tokenizes `[start, end)`: code spans first, then links, autolinks, inline
    /// HTML and the Halo syntax outside them, then emphasis outside all of those.
    static func inline<T: UTF16Text>(
        _ text: T, from start: Int, to end: Int, inTableRow: Bool, into tokens: inout [InlineToken]
    ) {
        let codeSpans = HaloInline.codeSpans(text, from: start, to: end)
        var opaque: [NSRange] = codeSpans
        for span in codeSpans { tokens.append(InlineToken(kind: .codeSpan, range: span)) }

        var segments: [NSRange] = []
        var cursor = start
        for span in codeSpans {
            if cursor < span.location { segments.append(NSRange(cursor, span.location)) }
            cursor = span.end
        }
        if cursor < end { segments.append(NSRange(cursor, end)) }

        var haloTokens: [HaloInline.Token] = []
        for segment in segments {
            var index = segment.location
            var plainStart = index
            while index < segment.end {
                let unit = text[index]
                var consumed: (InlineToken.Kind?, NSRange)?
                if unit == Unit.backslash {
                    index += 2
                    continue
                }
                if unit == Unit.lessThan {
                    if let range = autolink(text, at: index, limit: segment.end) {
                        consumed = (.autolink, range)
                    } else if let range = inlineHTML(text, at: index, limit: segment.end) {
                        consumed = (nil, range)
                    }
                } else if unit == Unit.openBracket || unit == Unit.bang {
                    if HaloInline.wikilink(text, at: index, limit: segment.end, inTableRow: inTableRow) == nil,
                        !(unit == Unit.openBracket && index + 1 < segment.end && text[index + 1] == Unit.caret),
                        let range = markdownLink(text, at: index, limit: segment.end)
                    {
                        consumed = (unit == Unit.bang ? .image : .link, range)
                    }
                }
                if let (kind, range) = consumed {
                    HaloInline.scan(text, from: plainStart, to: index, inTableRow: inTableRow, into: &haloTokens)
                    if let kind { tokens.append(InlineToken(kind: kind, range: range)) }
                    opaque.append(range)
                    index = range.end
                    plainStart = index
                } else {
                    index += 1
                }
            }
            HaloInline.scan(
                text, from: plainStart, to: min(index, segment.end), inTableRow: inTableRow, into: &haloTokens)
        }
        for token in haloTokens {
            let kind: InlineToken.Kind
            switch token.kind {
            case .wikilink: kind = .wikilink
            case .embed: kind = .embed
            case .url: kind = .url
            case .tag: kind = .tag
            case .highlight: kind = .highlight
            case .footnoteReference: kind = .footnoteReference
            }
            tokens.append(InlineToken(kind: kind, range: token.range))
            if kind != .highlight { opaque.append(token.range) }
        }
        emphasis(text, from: start, to: end, opaque: opaque.sorted { $0.location < $1.location }, into: &tokens)
    }

    /// `<scheme:...>` with no spaces or angle brackets inside.
    static func autolink<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> NSRange? {
        var index = offset + 1
        var sawColon = false
        var schemeLength = 0
        while index < limit {
            let unit = text[index]
            if unit == Unit.greaterThan { break }
            if Unit.isWhitespace(unit) || unit == Unit.lessThan { return nil }
            if !sawColon {
                if unit == Unit.colon {
                    sawColon = true
                } else if Unit.isASCIIAlphanumeric(unit) || unit == Unit.plus || unit == Unit.period
                    || unit == Unit.hyphen
                {
                    schemeLength += 1
                } else {
                    // An email autolink is `<local@domain>`.
                    return emailAutolink(text, at: offset, limit: limit)
                }
            }
            index += 1
        }
        guard index < limit, sawColon, schemeLength >= 2, schemeLength <= 32 else { return nil }
        return NSRange(offset, index + 1)
    }

    static func emailAutolink<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> NSRange? {
        var index = offset + 1
        var sawAt = false
        while index < limit {
            let unit = text[index]
            if unit == Unit.greaterThan { return sawAt ? NSRange(offset, index + 1) : nil }
            if Unit.isWhitespace(unit) || unit == Unit.lessThan { return nil }
            if unit == 0x40 { sawAt = true }
            index += 1
        }
        return nil
    }

    /// An inline HTML tag, comment or processing instruction on one line.
    static func inlineHTML<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> NSRange? {
        guard isHTMLStart(text, offset, limit) else { return nil }
        var index = offset + 1
        while index < limit {
            let unit = text[index]
            if Unit.isLineEnd(unit) { return nil }
            if unit == Unit.greaterThan { return NSRange(offset, index + 1) }
            index += 1
        }
        return nil
    }

    /// An inline `[text](destination "title")` or `![alt](source)`.
    static func markdownLink<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> NSRange? {
        var index = offset
        if text[index] == Unit.bang {
            index += 1
            guard index < limit, text[index] == Unit.openBracket else { return nil }
        }
        if offset > 0, text[offset - 1] == Unit.backslash { return nil }
        var depth = 0
        var close = index
        while close < limit {
            let unit = text[close]
            if unit == Unit.backslash {
                close += 2
                continue
            }
            if unit == Unit.openBracket { depth += 1 }
            if unit == Unit.closeBracket {
                depth -= 1
                if depth == 0 { break }
            }
            close += 1
        }
        guard close + 1 < limit, text[close] == Unit.closeBracket, text[close + 1] == Unit.openParen else {
            return nil
        }
        var parens = 0
        var cursor = close + 1
        var inAngle = false
        while cursor < limit {
            let unit = text[cursor]
            if unit == Unit.backslash {
                cursor += 2
                continue
            }
            if unit == Unit.lessThan, cursor == close + 2 { inAngle = true }
            if unit == Unit.greaterThan { inAngle = false }
            if unit == Unit.openParen, !inAngle { parens += 1 }
            if unit == Unit.closeParen, !inAngle {
                parens -= 1
                if parens == 0 { return NSRange(offset, cursor + 1) }
            }
            cursor += 1
        }
        return nil
    }

    /// Paired `**`, `__`, `~~`, `*` and `_` delimiters outside `opaque` ranges.
    static func emphasis<T: UTF16Text>(
        _ text: T, from start: Int, to end: Int, opaque: [NSRange], into tokens: inout [InlineToken]
    ) {
        var opaqueIndex = 0
        func isOpaque(_ offset: Int) -> Bool {
            while opaqueIndex < opaque.count, opaque[opaqueIndex].end <= offset { opaqueIndex += 1 }
            var probe = opaqueIndex
            while probe < opaque.count, opaque[probe].location <= offset {
                if NSLocationInRange(offset, opaque[probe]) { return true }
                probe += 1
            }
            return false
        }
        func isOpaqueAnywhere(_ offset: Int) -> Bool {
            opaque.contains { NSLocationInRange(offset, $0) }
        }
        var consumed = Set<Int>()
        var index = start
        while index < end {
            let unit = text[index]
            guard unit == Unit.star || unit == Unit.underscore || unit == Unit.tilde, !consumed.contains(index),
                !isOpaque(index)
            else {
                index += 1
                continue
            }
            if index > start, text[index - 1] == Unit.backslash {
                index += 1
                continue
            }
            var run = index
            while run < end, text[run] == unit { run += 1 }
            let runLength = run - index
            let width = unit == Unit.tilde ? 2 : min(runLength, 2)
            guard unit != Unit.tilde || runLength == 2 else {
                index = run
                continue
            }
            let contentStart = index + width
            guard contentStart < end, !Unit.isWhitespace(text[contentStart]) else {
                index = run
                continue
            }
            if unit == Unit.underscore, index > start, Unit.isASCIIAlphanumeric(text[index - 1]) {
                index = run
                continue
            }
            var search = contentStart + (runLength > width ? runLength - width : 0)
            var found: Int?
            while search + width <= end {
                if text[search] == unit, !isOpaqueAnywhere(search), !consumed.contains(search) {
                    var closeRun = search
                    while closeRun < end, text[closeRun] == unit { closeRun += 1 }
                    let closeLength = closeRun - search
                    let closeAt = closeRun - width
                    if closeLength >= width, !Unit.isWhitespace(text[search - 1]),
                        unit != Unit.underscore || closeRun == end || !Unit.isASCIIAlphanumeric(text[closeRun])
                    {
                        found = closeAt
                        break
                    }
                    search = closeRun
                    continue
                }
                if Unit.isLineEnd(text[search]), search + 1 < end, Unit.isLineEnd(text[search + 1]) { break }
                search += 1
            }
            if let close = found, close > contentStart {
                let kind: InlineToken.Kind = unit == Unit.tilde ? .strikethrough : (width == 2 ? .strong : .emphasis)
                tokens.append(InlineToken(kind: kind, range: NSRange(index + (runLength - width), close + width)))
                for offset in close..<close + width { consumed.insert(offset) }
                index = run
            } else {
                index = run
            }
        }
    }
}
