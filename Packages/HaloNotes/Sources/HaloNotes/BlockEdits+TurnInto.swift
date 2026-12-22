import Foundation

// MARK: - Changing a block's kind (design D3)

extension BlockEdits {
    /// The selection's lines turned into `component`'s kind (Format and the context menu's Turn Into, design D3):
    /// only line markers, fences, the blank lines isolation needs and one level of indent of an item's nested
    /// lines change. Turning lines that are all already that kind into it again makes them body text, as Format's
    /// heading and checklist items toggle. Nil where `turnIntoRefusal` names a place, and for a component that is
    /// not a block kind.
    public static func turnInto(_ component: Component, in text: String, selection: NSRange) -> Edit? {
        switch component {
        case .bodyText, .heading, .bulletedList, .numberedList, .checklist, .quote, .callout, .codeBlock: break
        case .table, .divider, .embed: return nil
        }
        let document = Document(text)
        guard document.turnIntoRefusal(selection) == nil else { return nil }
        return document.turnInto(component, selection: selection)
    }

    /// Where Format's block items and Turn Into do not act (design D3).
    public enum TurnIntoRefusal: Sendable, Equatable {
        /// The note's properties (front matter).
        case frontMatter
        case table
        /// A raw HTML block: Halo keeps HTML as text and places no marker by its lines.
        case html
        /// A code block inside a quote, callout or list, which the change would rewrite: one of its lines is
        /// touched, or a callout's head line takes the whole callout with it. Indented code at the top level too,
        /// which the change would rewrite line by line.
        case nestedCode
        /// A line the change would move holds a tab in the whitespace before its content: a tab's width is its
        /// distance to the next tab stop, so moving the line would change it.
        case unevenIndent
        /// A list item that shares its line with the quote, callout or item it sits in, with lines nested in it:
        /// Halo reads only the line's first marker, so those lines would read differently.
        case innerItem
    }

    /// The place that stops Turn Into on `selection`, or nil where it acts.
    public static func turnIntoRefusal(in text: String, selection: NSRange) -> TurnIntoRefusal? {
        Document(text).turnIntoRefusal(selection)
    }
}

extension BlockEdits.Document {
    func turnIntoRefusal(_ selection: NSRange) -> BlockEdits.TurnIntoRefusal? {
        switch region(of: selection) {
        case .table: return .table
        case .frontMatter: return .frontMatter
        case .body, .codeBlock: break
        }
        let html = touchedLines(selection).contains { line in
            blockIndex(holding: line.start).map { blocks[$0].kind == .html } ?? false
        }
        if html { return .html }
        guard let scope = scope(selection) else { return nil }
        let moved = unevenlyMovedLines(scope)
        let verbatim = HaloMarkdown.verbatimBlocks(text)
        if let refusal = refusal(of: verbatim, on: [scope.first...scope.last] + moved.lines) { return refusal }
        if moved.tabbed { return .unevenIndent }
        if innerItemWithNestedLines(scope) { return .innerItem }
        return rereadRefusal(of: verbatim, outside: scope, selection)
    }

    /// The code or raw HTML outside `scope` that would read differently once those lines leave their list, with
    /// Heading 1 standing for every kind: a fence or HTML block that only the end of its item closes would take in
    /// the lines after it, and code under a line that ends its item would keep the item's indent. Nil, and no
    /// second parse, in a note with no nested code and no HTML.
    func rereadRefusal(
        of verbatim: [HaloMarkdown.VerbatimBlock], outside scope: Scope, _ selection: NSRange
    ) -> BlockEdits.TurnIntoRefusal? {
        guard verbatim.contains(where: { $0.isHTML || $0.depth > 0 }),
            let edit = turnInto(.heading(1), selection: selection)
        else { return nil }
        var after = HaloMarkdown.verbatimBlocks(edit.change.text)
        for block in verbatim
        where block.isHTML || block.depth > 0 || block.range.end < scope.first || block.range.location > scope.last {
            guard let index = after.firstIndex(where: { $0.isHTML == block.isHTML && $0.content == block.content })
            else { return block.isHTML ? .html : .nestedCode }
            after.remove(at: index)
        }
        return nil
    }

    /// The lines nested in the items a change rewrites that would not move evenly with them, as one-line ranges:
    /// lines with fewer leading spaces than the item's content offset, and lines holding a tab in the whitespace
    /// before their content (`tabbed`). Code or HTML there would not keep its text; lines moved by the whole
    /// difference keep it. Counted whatever the kind, so a list kind is refused there too.
    func unevenlyMovedLines(_ scope: Scope) -> (lines: [ClosedRange<Int>], tabbed: Bool) {
        var open: [ItemMarker] = []
        var lines: [Int] = []
        var tabbed = false
        var current = line(at: scope.first)
        while true {
            if blockIndex(holding: current.start).map({ blocks[$0].kind == .codeBlock(fenced: true) }) == true {
                open.removeAll()  // A fence's lines are code, whatever they look like.
            } else if !isBlank(current) {
                let mark = marked(current)
                while let item = open.last, mark.indentColumns < contentWidth(of: item) { open.removeLast() }
                if !open.isEmpty, hasTabbedPrefix(current) { tabbed = true }
                if let item = mark.item { open.append(item) }
            }
            if current.start >= scope.last || current.next >= units.count || current.next == current.start { break }
            current = line(at: current.next)
        }
        guard current.next < units.count, current.next != current.start else { return ([], tabbed) }
        for (nested, depth) in linesBelow(open, from: current.next) {
            let width = contentWidth(of: open[depth])
            // A tab after a nested item's marker sets where that item's own lines sit, so it counts too.
            let tabbedItem =
                marked(nested).item.map {
                    units[$0.markerStart..<$0.markerEnd].contains(Unit.tab)
                        && hasNestedLine(after: nested, quotes: 0, columns: $0.indentColumns + 1)
                } ?? false
            if tabbedItem || hasTabbedPrefix(nested) {
                tabbed = true
                lines.append(nested.start)
            } else if removableSpaces(nested, upTo: width) < width {
                lines.append(nested.start)
            }
        }
        return (lines.map { $0...$0 }, tabbed)
    }

    /// The lines from `start` on that sit in the items a change leaves open (outermost first), each with the index
    /// of the innermost item that holds it.
    func linesBelow(_ open: [ItemMarker], from start: Int) -> [(line: BlockScanner.Line, depth: Int)] {
        var result: [(line: BlockScanner.Line, depth: Int)] = []
        var start = start
        for depth in open.indices.reversed() {
            for nested in nestedLines(after: open[depth], from: start) {
                result.append((nested, depth))
                start = nested.next
            }
        }
        return result
    }

    /// Whether a line the change rewrites holds a list item after another marker (`> - a`, `- - a`, `- > - a`) with
    /// lines nested in it. Turn Into reads a line's first marker alone, so it would leave those lines at an indent
    /// where a reader gives them another parent (run audit round 4 B2).
    func innerItemWithNestedLines(_ scope: Scope) -> Bool {
        var current = line(at: scope.first)
        while true {
            let inner = itemColumns(current).filter { $0.quotes > 0 || $0.isInItem }
            if inner.contains(where: { hasNestedLine(after: current, quotes: $0.quotes, columns: $0.column) }) {
                return true
            }
            if current.start >= scope.last || current.next >= units.count || current.next == current.start {
                return false
            }
            current = line(at: current.next)
        }
    }

    /// Every list item that starts on `line`, outermost first: the column its content starts at, the quote markers
    /// before it, and whether another item on the line holds it.
    func itemColumns(_ line: BlockScanner.Line) -> [(column: Int, quotes: Int, isInItem: Bool)] {
        var result: [(column: Int, quotes: Int, isInItem: Bool)] = []
        var prefix = containerPrefix(line)
        while let markerEnd = BlockScanner.listMarkerEnd(units, prefix.end, line.end),
            !BlockScanner.isThematicBreak(units, prefix.end, line.end)
        {
            // An item with nothing after its marker nests one column after it, whatever spaces follow.
            var content = markerEnd
            var column = prefix.columns + markerEnd - prefix.end
            while !units.isBlank(markerEnd, line.end), Unit.isSpaceOrTab(units[content]) {
                column += units[content] == Unit.tab ? 4 - column % 4 : 1
                content += 1
            }
            result.append((column, prefix.quotes, !result.isEmpty))
            let rest = containerPrefix(line, from: content, columns: column)
            prefix = (rest.columns, rest.end, prefix.quotes + rest.quotes)
        }
        return result
    }

    /// Whether a line of the same quote below `item` is indented to `columns` or more, the quote's own empty lines
    /// and the lazy lines straight under the item's words skipped.
    func hasNestedLine(after item: BlockScanner.Line, quotes: Int, columns: Int) -> Bool {
        var current = item
        var afterBlank = false
        while current.next < units.count, current.next != current.start {
            current = line(at: current.next)
            let prefix = containerPrefix(current)
            if units.isBlank(prefix.end, current.end) {
                if prefix.quotes < quotes { return false }
                afterBlank = true
                continue
            }
            if prefix.quotes >= quotes, prefix.columns >= columns { return true }
            if afterBlank || BlockScanner.listMarkerEnd(units, prefix.end, current.end) != nil { return false }
        }
        return false
    }

    /// A line's container prefix from its start, or from `start` at `columns`: the spaces, tabs and quote markers
    /// there in columns (a tab advances to the next multiple of four, a `>` counts as one), where they end, and how
    /// many quote markers they hold.
    func containerPrefix(
        _ line: BlockScanner.Line, from start: Int? = nil, columns: Int = 0
    ) -> (columns: Int, end: Int, quotes: Int) {
        var columns = columns
        var quotes = 0
        var index = start ?? line.start
        while index < line.end {
            let unit = units[index]
            if unit == Unit.space || unit == Unit.greaterThan {
                columns += 1
                if unit == Unit.greaterThan { quotes += 1 }
            } else if unit == Unit.tab {
                columns += 4 - columns % 4
            } else {
                break
            }
            index += 1
        }
        return (columns, index, quotes)
    }

    /// Whether the whitespace before a line's content, its quote markers included, holds a tab.
    func hasTabbedPrefix(_ line: BlockScanner.Line) -> Bool {
        var index = line.start
        while index < line.end {
            let unit = units[index]
            if unit == Unit.tab { return true }
            guard unit == Unit.space || unit == Unit.greaterThan else { return false }
            index += 1
        }
        return false
    }

    /// Why the note's code and raw HTML at any depth, as swift-markdown reads them, stop a change of `lines` (ranges
    /// of line starts), or nil where those lines reach none. The scanner can take a list or a second HTML block
    /// straight after an HTML block for something else, so its reading never decides this. A top-level fence is not
    /// refused: Turn Into acts on the whole of it. Indented code there is, because it would be rewritten line by line
    /// (run audit round 4 N1).
    func refusal(
        of verbatim: [HaloMarkdown.VerbatimBlock], on lines: [ClosedRange<Int>]
    ) -> BlockEdits.TurnIntoRefusal? {
        func reached(_ start: Int, _ end: Int) -> Bool {
            lines.contains { $0.lowerBound <= end && $0.upperBound >= start }
        }
        var refusal: BlockEdits.TurnIntoRefusal?
        for block in verbatim {
            let first = line(at: lineStart(containing: block.range.location))
            let start = first.start
            if !block.isHTML, block.depth == 0, units.indentation(start, first.end).columns < 4 { continue }
            var end = lineStart(containing: max(block.range.location, block.range.end - 1))
            if let count = block.lineCount {
                var current = line(at: start)
                var remaining = count - 1
                while remaining > 0, current.next < units.count, current.next != current.start {
                    current = line(at: current.next)
                    remaining -= 1
                }
                end = max(end, current.start)
            }
            guard reached(start, end) else { continue }
            if block.isHTML { return .html }
            refusal = .nestedCode
        }
        return refusal
    }
}

extension BlockEdits.Document {
    /// What a line's own marker says it is.
    enum LineKind: Equatable {
        case plain
        case heading(Int)
        case bullet
        case numbered
        case checklist
        case quote
        case calloutHead
    }

    /// A line read for its marker: the range before its content, what that marker is, and for list items the
    /// item's own marker parts.
    struct MarkedLine {
        var line: BlockScanner.Line
        var kind: LineKind
        /// The leading spaces and tabs.
        var indent: String
        var indentColumns: Int
        /// Where the words start, after the indent and the marker.
        var contentStart: Int
        var item: ItemMarker?
    }

    func marked(_ line: BlockScanner.Line) -> MarkedLine {
        let (columns, first) = units.indentation(line.start, line.end)
        var result = MarkedLine(
            line: line, kind: .plain, indent: units.string(NSRange(line.start, first)), indentColumns: columns,
            contentStart: first, item: nil)
        guard first < line.end else { return result }
        if units[first] == Unit.greaterThan {
            var index = first + 1
            if index < line.end, Unit.isSpaceOrTab(units[index]) { index += 1 }
            result.kind = .quote
            if let index = blockIndex(holding: line.start), blocks[index].range.location == line.start,
                case .callout = blocks[index].kind, BlockScanner.calloutType(units, first, line.end) != nil
            {
                var close = first
                while close < line.end, units[close] != Unit.closeBracket { close += 1 }
                var after = close + 1
                if after < line.end, units[after] == Unit.plus || units[after] == Unit.hyphen { after += 1 }
                while after < line.end, Unit.isSpaceOrTab(units[after]) { after += 1 }
                result.kind = .calloutHead
                result.contentStart = after
                return result
            }
            result.contentStart = index
            return result
        }
        if let level = BlockScanner.atxLevel(units, first, line.end) {
            var index = first + level
            while index < line.end, Unit.isSpaceOrTab(units[index]) { index += 1 }
            result.kind = .heading(level)
            result.contentStart = index
            return result
        }
        if let item = itemMarker(line), !isThematicBreakLine(line) {
            result.item = item
            result.kind = item.hasTask ? .checklist : (item.number != nil ? .numbered : .bullet)
            result.contentStart = item.contentStart
        }
        return result
    }

    func isThematicBreakLine(_ line: BlockScanner.Line) -> Bool {
        let (columns, first) = units.indentation(line.start, line.end)
        return columns < 4 && BlockScanner.isThematicBreak(units, first, line.end)
    }

    /// One line of the lines being changed.
    enum Change {
        /// Words with a marker before them (the marker range is `line.start..<contentStart`).
        case content(MarkedLine)
        /// A blank line, or a quote line holding only `>`, between paragraphs.
        case separator(BlockScanner.Line)
        /// A line that goes: a code block's fence, a setext underline, a callout head with no title.
        case removed(BlockScanner.Line)
    }

    /// The lines a Turn Into changes: every line the selection touches, widened to a whole code block, a whole
    /// setext heading and a whole callout when its head line is touched.
    struct Scope {
        var first: Int
        var last: Int
        var unwrapsCode = false
        /// Callout on lines of one callout: only its type changes.
        var calloutTypeChange: (range: NSRange, type: String)?
    }

    func scope(_ selection: NSRange, requested: BlockEdits.Component? = nil) -> Scope? {
        let touched = touchedLines(selection)
        guard let first = touched.first?.start, let last = touched.last?.start else { return nil }
        var scope = Scope(first: first, last: last)
        for current in touched {
            guard let index = blockIndex(holding: current.start) else { continue }
            let block = blocks[index]
            let lastLine = lineStart(containing: block.range.end)
            switch block.kind {
            case .codeBlock(fenced: true):
                scope.unwrapsCode = true
                scope.first = min(scope.first, block.range.location)
                scope.last = max(scope.last, lastLine)
            case .heading where lastLine != block.range.location:
                scope.first = min(scope.first, block.range.location)
                scope.last = max(scope.last, lastLine)
            case .callout:
                // Callout on lines of one callout changes its type, so its body never splits off.
                let withinIt = touched.allSatisfy { blockIndex(holding: $0.start) == index }
                if case .callout(let type)? = requested, withinIt {
                    scope.calloutTypeChange = (calloutTypeRange(line(at: block.range.location)), type)
                }
                if current.start == block.range.location {
                    scope.first = min(scope.first, block.range.location)
                    scope.last = max(scope.last, lastLine)
                }
            default:
                break
            }
        }
        switch requested {
        case .heading?, .codeBlock?: scope.last = lastHangingLine(after: scope)
        default: break
        }
        return scope
    }

    /// The last line Heading and Code Block take with `scope`: a line that only continues the paragraph there,
    /// indented four columns or more past where the change leaves it, would read as indented code under a heading or
    /// a fence, so it goes along (design D3).
    func lastHangingLine(after scope: Scope) -> Int {
        var current = line(at: scope.last)
        let item = marked(current).item
        while current.next < units.count, current.next != current.start {
            let next = line(at: current.next)
            guard !isBlank(next), isLazyLine(next),
                marked(next).indentColumns - (item.map(contentWidth(of:)) ?? 0) >= 4,
                current.start != scope.last
                    || refusal(of: HaloMarkdown.verbatimBlocks(text), on: [next.start...next.start]) == nil
            else { break }
            current = next
        }
        return current.start
    }

    func turnInto(_ requested: BlockEdits.Component, selection: NSRange) -> BlockEdits.Edit? {
        guard let scope = scope(selection, requested: requested) else { return nil }
        let (first, last, unwrapsCode) = (scope.first, scope.last, scope.unwrapsCode)
        if let change = scope.calloutTypeChange {
            return finish([Piece(range: change.range, text: change.type, caret: nil)], mapping: selection)
        }
        var changes: [Change] = []
        var current = line(at: first)
        let fencedLines = unwrapsCode ? fenceLines(from: first, to: last) : []
        while true {
            if fencedLines.contains(current.start) {
                changes.append(.removed(current))
            } else if isBlank(current) {
                changes.append(.separator(current))
            } else {
                let mark = marked(current)
                if let index = blockIndex(holding: current.start), case .heading = blocks[index].kind,
                    current.start != blocks[index].range.location, BlockScanner.setextLevel(units, current) != nil
                {
                    changes.append(.removed(current))
                } else if mark.kind == .quote, units.isBlank(mark.contentStart, current.end) {
                    changes.append(.separator(current))
                } else if mark.kind == .calloutHead, units.isBlank(mark.contentStart, current.end) {
                    changes.append(.removed(current))
                } else {
                    changes.append(.content(mark))
                }
            }
            if current.start >= last || current.next >= units.count || current.next == current.start { break }
            current = line(at: current.next)
        }
        // Leading and trailing blank lines of the selection are not part of the change.
        while case .separator = changes.first { changes.removeFirst() }
        while case .separator = changes.last { changes.removeLast() }
        let contents = changes.compactMap { if case .content(let mark) = $0 { mark } else { nil } }
        guard !contents.isEmpty || unwrapsCode else { return nil }

        var target = requested
        if unwrapsCode, case .codeBlock = requested { target = .bodyText("") }
        if !unwrapsCode, isAlready(target, contents) { target = .bodyText("") }
        return apply(target, changes: changes, unwrapsCode: unwrapsCode, selection: selection)
    }

    func calloutTypeRange(_ head: BlockScanner.Line) -> NSRange {
        var open = head.start
        while open < head.end, units[open] != Unit.openBracket { open += 1 }
        var close = open
        while close < head.end, units[close] != Unit.closeBracket { close += 1 }
        return NSRange(min(open + 2, close), close)
    }

    /// The fence lines of the fenced code blocks between two line starts.
    func fenceLines(from first: Int, to last: Int) -> Set<Int> {
        var result: Set<Int> = []
        for block in blocks where block.range.location <= last && block.range.end >= first {
            guard case .codeBlock(fenced: true) = block.kind else { continue }
            result.insert(block.range.location)
            let closing = line(at: lineStart(containing: block.range.end))
            if closing.start != block.range.location, block.endState.fence == nil {
                result.insert(closing.start)
            }
        }
        return result
    }

    func isAlready(_ target: BlockEdits.Component, _ lines: [MarkedLine]) -> Bool {
        let marked = lines.filter { $0.kind != .plain }
        guard !marked.isEmpty, marked.count == lines.count || target == .quote else { return false }
        return marked.allSatisfy { line in
            switch (target, line.kind) {
            case (.heading(let a), .heading(let b)): a == b
            case (.bulletedList, .bullet), (.numberedList, .numbered), (.checklist, .checklist), (.quote, .quote): true
            default: false
            }
        }
    }

    // MARK: Applying a kind

    func apply(
        _ target: BlockEdits.Component, changes: [Change], unwrapsCode: Bool, selection: NSRange
    ) -> BlockEdits.Edit? {
        guard let firstLine = firstLine(of: changes), let lastLine = lastLine(of: changes) else { return nil }
        var pieces: [Piece] = []
        let newline = lineEnding
        // Insertions at the first line's start go first, in this order: the isolation blank line, then a
        // callout's head or a code block's opening fence, then the line's own marker.
        if let above = previousLine(before: firstLine.start), !isBlank(above),
            needsBlankAbove(above, target: target)
        {
            pieces.append(Piece(range: NSRange(location: firstLine.start, length: 0), text: newline, caret: nil))
        }
        if case .callout(let type) = target {
            pieces.append(
                Piece(range: NSRange(location: firstLine.start, length: 0), text: "> [!\(type)]" + newline, caret: nil))
        }
        if case .codeBlock(let language) = target {
            pieces.append(
                Piece(
                    range: NSRange(location: firstLine.start, length: 0), text: "```" + language + newline, caret: nil))
            pieces.append(Piece(range: NSRange(location: lastLine.end, length: 0), text: newline + "```", caret: nil))
        }
        // A code block keeps its lines byte for byte, wrapped or unwrapped into body text.
        let verbatim = target.isCodeKind || (unwrapsCode && target == .bodyText(""))
        let quoted: Bool = {
            switch target {
            case .quote, .callout: true
            default: false
            }
        }()
        var number = startingNumber(before: changes)
        var previous: MarkedLine?
        // A list marker of another width moves the lines nested in its item with it, and an item that leaves its
        // list takes them one level out, so the outline keeps its depth (design D3). Innermost item last; each
        // delta is the shift the lines nested in that item take, and each number the next number a nested item
        // there takes, so every level counts from one of its own.
        var nesting: [(item: ItemMarker, delta: Int, number: Int)] = []
        for change in changes {
            switch change {
            case .removed(let removed):
                pieces.append(Piece(range: removalRange(removed), text: "", caret: nil))
                previous = nil
                nesting.removeAll()  // No line below a fence sits in an item inside it.
            case .separator(let separator):
                let text = quoted ? ">" : ""
                pieces.append(minimal(NSRange(separator.start, separator.end), text))
                previous = nil
            case .content(let mark):
                // A callout's title becomes a paragraph of its own: a separator follows it.
                let isTitle = mark.kind == .calloutHead
                if case .heading = target, let before = previous, joinsParagraph(mark, after: before) {
                    // One heading per paragraph: this line's words join the line above with one space, and the
                    // hard break markup at that line's end goes with the line break.
                    let end = hardBreakStart(before.line)
                    pieces.append(Piece(range: NSRange(end, mark.contentStart), text: " ", caret: nil))
                    previous = mark
                    continue
                }
                while let last = nesting.last, mark.indentColumns < contentWidth(of: last.item) {
                    nesting.removeLast()
                }
                if verbatim {
                    if target.isCodeKind, let item = mark.item { nesting.append((item, -contentWidth(of: item), 1)) }
                    previous = mark
                    continue
                }
                var counter = nesting.last?.number ?? number
                let shift = nesting.last?.delta ?? 0
                let prefix = prefix(for: target, mark, number: &counter, shift: shift)
                if nesting.isEmpty { number = counter } else { nesting[nesting.count - 1].number = counter }
                pieces.append(minimal(NSRange(mark.line.start, mark.contentStart), prefix))
                if let item = mark.item {
                    // Where the lines nested in the item go: past the new marker without its task box, to the
                    // content of the item around a body paragraph, and to the line's start under any other kind.
                    let width = contentWidth(of: item)
                    let marker = Array(prefix.utf16)
                    let column: Int
                    switch target {
                    case .bulletedList, .numberedList: column = marker.columns(0, marker.count)
                    case .checklist: column = marker.columns(0, marker.count) - 4
                    case .bodyText: column = enclosingColumn(of: mark) + shift
                    default: column = 0
                    }
                    nesting.append((item, column - width, 1))
                }
                if isTitle {
                    pieces.append(
                        Piece(
                            range: NSRange(location: mark.line.end, length: 0),
                            text: newline + (quoted ? ">" : ""), caret: nil))
                    previous = nil
                    continue
                }
                previous = mark
            }
        }
        let after = lastLine.next < units.count && lastLine.next != lastLine.start ? lastLine.next : nil
        // The lines below that sit in an item the change rewrote move with it.
        for (nested, depth) in after.map({ linesBelow(nesting.map(\.item), from: $0) }) ?? [] {
            let delta = nesting[depth].delta
            pieces.append(
                Piece(
                    range: NSRange(location: nested.start, length: removableSpaces(nested, upTo: max(0, -delta))),
                    text: String(repeating: " ", count: max(0, delta)), caret: nil))
        }
        // Isolation (design D3): a blank line above when the line above would absorb the result, and one below
        // when the line below would be absorbed by it or change it.
        if let next = after.map({ line(at: $0) }), !isBlank(next), needsBlankBelow(next, last: lastLine, target: target)
        {
            pieces.append(Piece(range: NSRange(location: lastLine.end, length: 0), text: newline, caret: nil))
        }
        // Numbered items left at the list's start: a removal renumbers the rest.
        pieces += renumberAfterRemoval(changes: changes, target: target)
        return finish(merged(pieces), mapping: selection)
    }

    func firstLine(of changes: [Change]) -> BlockScanner.Line? {
        switch changes.first {
        case .content(let mark): mark.line
        case .separator(let line), .removed(let line): line
        case nil: nil
        }
    }

    func lastLine(of changes: [Change]) -> BlockScanner.Line? {
        switch changes.last {
        case .content(let mark): mark.line
        case .separator(let line), .removed(let line): line
        case nil: nil
        }
    }

    /// A removed line's range with its line break, or with the break before it when it is the note's last line.
    func removalRange(_ removed: BlockScanner.Line) -> NSRange {
        if removed.next > removed.end { return NSRange(removed.start, removed.next) }
        if let previous = previousLine(before: removed.start) { return NSRange(previous.end, removed.end) }
        return NSRange(removed.start, removed.end)
    }

    /// Whether `mark` continues the paragraph of `previous` (a lazy or continuation line, or the next line of
    /// the same quote paragraph), so Heading joins them.
    func joinsParagraph(_ mark: MarkedLine, after previous: MarkedLine) -> Bool {
        switch (previous.kind, mark.kind) {
        case (.quote, .quote): true
        case (.plain, .plain), (.bullet, .plain), (.numbered, .plain), (.checklist, .plain): true
        default: false
        }
    }

    /// Where a line's hard break markup starts: before its trailing spaces and tabs, and before a trailing `\`.
    func hardBreakStart(_ line: BlockScanner.Line) -> Int {
        var end = units.trimmedEnd(line.start, line.end)
        var backslashes = 0
        while end - backslashes > line.start, units[end - backslashes - 1] == Unit.backslash { backslashes += 1 }
        if backslashes % 2 == 1 { end -= 1 }
        return units.trimmedEnd(line.start, end)
    }

    /// The marker a line takes for `target`. Its indent moves by `shift` columns when the item it sits in moves its
    /// nested lines (spaces, because a tab there is refused), and a line indented too deep to start a block, which
    /// only continued a paragraph, takes the indent of the item around it.
    func prefix(for target: BlockEdits.Component, _ mark: MarkedLine, number: inout Int, shift: Int = 0) -> String {
        var indent = ""
        if mark.kind != .quote, mark.kind != .calloutHead {
            let enclosing = mark.indentColumns < 4 ? 0 : enclosingColumn(of: mark)
            let columns = mark.indentColumns - enclosing < 4 ? mark.indentColumns : enclosing
            indent =
                columns + shift == mark.indentColumns
                ? mark.indent : String(repeating: " ", count: max(0, columns + shift))
        }
        switch target {
        case .heading(let level): return String(repeating: "#", count: min(6, max(1, level))) + " "
        case .bulletedList:
            if let item = mark.item, let bullet = item.bullet { return indent + bulletString(bullet) + " " }
            return indent + "- "
        case .checklist:
            if let item = mark.item, let bullet = item.bullet { return indent + bulletString(bullet) + " [ ] " }
            return indent + "- [ ] "
        case .numberedList:
            defer { number += 1 }
            let delimiter = mark.item?.delimiter == Unit.closeParen ? ")" : "."
            return indent + "\(number)\(delimiter) "
        case .quote, .callout: return "> "
        case .bodyText, .codeBlock, .table, .divider, .embed: return indent
        }
    }

    func bulletString(_ unit: UInt16) -> String { UnicodeScalar(unit).map { String(Character($0)) } ?? "-" }

    /// The number a numbered conversion starts at: one more than a numbered item at the same indent directly
    /// above, else 1.
    func startingNumber(before changes: [Change]) -> Int {
        guard let firstLine = firstLine(of: changes), let above = previousLine(before: firstLine.start),
            let item = itemMarker(above), let number = item.number,
            item.indentColumns == marked(firstLine).indentColumns
        else { return 1 }
        return number + 1
    }

    /// The replacement of `range` by `text` trimmed to the units that differ, so unchanged marker characters
    /// keep their bytes and provenance.
    func minimal(_ range: NSRange, _ text: String) -> Piece {
        let old = Array(units[range.location..<range.end])
        let new = Array(text.utf16)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
            old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
        {
            suffix += 1
        }
        let replaced = NSRange(location: range.location + prefix, length: old.count - prefix - suffix)
        let inserted = String(
            utf16CodeUnits: Array(new[prefix..<(new.count - suffix)]), count: new.count - prefix - suffix)
        return Piece(range: replaced, text: inserted, caret: nil)
    }

    /// The column a line nests under an item at, as CommonMark counts it: its marker and the whitespace after it, a
    /// tab counted to its stop, without a task box. An item with nothing after its marker, or with more than four
    /// columns there (its content is code), takes one column after the marker.
    func contentWidth(of item: ItemMarker) -> Int {
        let marker = item.indentColumns + (item.numberRange.map { $0.length + 1 } ?? 1)
        let content = units.columns(item.line.start, item.markerEnd)
        return item.markerEnd == item.line.end || content - marker > 4 ? marker + 1 : content
    }

    /// The column the content of the innermost item around `mark`'s line starts at, or 0 outside a list.
    func enclosingColumn(of mark: MarkedLine) -> Int {
        var bound = mark.indentColumns
        var cursor = previousLine(before: mark.line.start)
        while bound > 0, let current = cursor {
            if !isBlank(current), !isLazyLine(current) {
                let above = marked(current)
                if let item = above.item, contentWidth(of: item) <= bound {
                    // An item later on the same line (`- - a`) holds what its own content column allows.
                    let inner = itemColumns(current).filter { $0.quotes == 0 && $0.column <= bound }.map(\.column)
                    return max(contentWidth(of: item), inner.max() ?? 0)
                }
                bound = min(bound, above.indentColumns)
            }
            cursor = previousLine(before: current.start)
        }
        return 0
    }

    /// The leading spaces of `line` that a move of `width` columns can take away.
    func removableSpaces(_ line: BlockScanner.Line, upTo width: Int) -> Int {
        let (_, firstNonSpace) = units.indentation(line.start, line.end)
        var remove = 0
        while remove < width, line.start + remove < firstNonSpace, units[line.start + remove] == Unit.space {
            remove += 1
        }
        return remove
    }

    /// The non-blank lines nested inside `item` from `start` on: lines indented past the item, with the blank lines
    /// between them and the lazy lines that continue its paragraphs without an indent passed over.
    func nestedLines(after item: ItemMarker, from start: Int) -> [BlockScanner.Line] {
        var result: [BlockScanner.Line] = []
        var current = line(at: start)
        while current.start < units.count {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if columns > item.indentColumns {
                    result.append(current)
                } else if !isLazyLine(current) {
                    break
                }
            } else if let next = nextNonBlankLine(from: current.next), next.start > current.start {
                let (columns, _) = units.indentation(next.start, next.end)
                guard columns > item.indentColumns else { break }
            } else {
                break
            }
            if current.next >= units.count || current.next == current.start { break }
            current = line(at: current.next)
        }
        return result
    }

    /// Whether an unmarked line continues the words of the line above it, in the same paragraph, item or quote.
    func isLazyLine(_ line: BlockScanner.Line) -> Bool {
        guard marked(line).kind == .plain, let index = blockIndex(holding: line.start),
            blocks[index].range.location < line.start
        else { return false }
        switch blocks[index].kind {
        case .listItem, .paragraph, .blockQuote, .callout: return true
        default: return false
        }
    }

    // MARK: Isolation

    /// What the scanner reads the line at `start` as, for isolation.
    enum Neighbor {
        case closed, paragraph, list, quote, table, html
    }

    func neighbor(_ line: BlockScanner.Line) -> Neighbor {
        guard let index = blockIndex(holding: line.start) else { return .closed }
        let block = blocks[index]
        switch block.kind {
        case .heading, .thematicBreak, .codeBlock, .frontMatter: return .closed
        case .paragraph: return .paragraph
        case .listItem, .list, .footnoteDefinition: return .list
        case .blockQuote, .callout: return .quote
        case .table, .tableRow: return .table
        case .html: return .html
        }
    }

    func needsBlankAbove(_ above: BlockScanner.Line, target: BlockEdits.Component) -> Bool {
        let kind = neighbor(above)
        switch target {
        // Words under an empty item are its first paragraph, and a blank line there would end the item.
        case .bodyText: return kind != .closed && !BlockScanner.isEmptyListItem(units, above)
        case .heading, .codeBlock, .table, .divider, .embed: return false
        case .quote, .callout: return kind == .quote
        case .bulletedList, .checklist, .numberedList: return false
        }
    }

    func needsBlankBelow(_ below: BlockScanner.Line, last: BlockScanner.Line, target: BlockEdits.Component) -> Bool {
        let mark = marked(below)
        let sameBlock = blockIndex(holding: below.start).map { blocks[$0].range.location <= last.start } ?? false
        switch target {
        case .bodyText:
            if case .heading = mark.kind { return false }
            if let index = blockIndex(holding: below.start), case .codeBlock(fenced: true) = blocks[index].kind,
                blocks[index].range.location == below.start
            {
                return false
            }
            return !(sameBlock && mark.kind == .plain)
        case .heading, .codeBlock, .table, .divider, .embed:
            return false
        case .bulletedList, .numberedList, .checklist:
            return mark.kind == .plain && !sameBlock && mark.indentColumns == 0
        case .quote, .callout:
            return (mark.kind == .plain && !sameBlock) || mark.kind == .quote
        }
    }

    /// When the change removes a numbered list's first items, the rest of that list is renumbered from the
    /// first removed item's number if it counted up by one (design D3).
    func renumberAfterRemoval(changes: [Change], target: BlockEdits.Component) -> [Piece] {
        guard !target.isListKind else { return [] }
        let items = changes.compactMap { change -> MarkedLine? in
            if case .content(let mark) = change, mark.kind == .numbered { mark } else { nil }
        }
        guard let first = items.first?.item, let number = first.number,
            let index = blockIndex(holding: first.line.start)
        else { return [] }
        let list = siblings(ofItemAt: index)
        // Only a removal at the list's start renumbers; a split keeps its later numbers.
        guard list.before.count == 1, let lastRemoved = items.last,
            let lastIndex = blockIndex(holding: lastRemoved.line.start)
        else { return [] }
        let rest = siblings(ofItemAt: lastIndex).after
        guard let firstRest = rest.first?.number, let lastRemovedNumber = lastRemoved.item?.number,
            firstRest == lastRemovedNumber + 1
        else { return [] }
        var expected = firstRest
        for item in rest {
            guard item.number == expected else { return [] }
            expected += 1
        }
        var value = number
        return rest.compactMap { item in
            defer { value += 1 }
            return item.numberRange.map { Piece(range: $0, text: String(value), caret: nil) }
        }
    }

    // MARK: Pieces

    /// Pieces at one location joined in order, so an insertion at a line start and that line's marker change
    /// are one replacement.
    func merged(_ pieces: [Piece]) -> [Piece] {
        let sorted = pieces.enumerated().sorted {
            ($0.element.range.location, $0.element.range.length, $0.offset)
                < ($1.element.range.location, $1.element.range.length, $1.offset)
        }.map(\.element)
        var result: [Piece] = []
        for piece in sorted {
            if var last = result.last, piece.range.location <= last.range.end {
                let gap =
                    piece.range.location > last.range.end
                    ? units.string(NSRange(last.range.end, piece.range.location)) : ""
                last.text += gap + piece.text
                last.range = NSRange(last.range.location, max(last.range.end, piece.range.end))
                result[result.count - 1] = last
            } else {
                result.append(piece)
            }
        }
        return result.filter { $0.range.length > 0 || !$0.text.isEmpty }
    }

    /// The edit with the selection carried through it.
    func finish(_ pieces: [Piece], mapping selection: NSRange) -> BlockEdits.Edit {
        let sorted = pieces.sorted { $0.range.location < $1.range.location }
        func map(_ offset: Int) -> Int {
            var delta = 0
            for piece in sorted {
                let length = (piece.text as NSString).length
                if piece.range.end < offset || (piece.range.end == offset && piece.range.length > 0)
                    || (piece.range.length == 0 && piece.range.location == offset)
                {
                    delta += length - piece.range.length
                } else if piece.range.location < offset {
                    return piece.range.location + delta + length
                } else {
                    break
                }
            }
            return offset + delta
        }
        let change = TextChange.applying(sorted.map { ($0.range, $0.text) }, to: text)
        let start = map(selection.location)
        let end = map(selection.location + selection.length)
        return BlockEdits.Edit(change: change, selection: NSRange(location: start, length: max(0, end - start)))
    }
}

extension BlockEdits.Component {
    var isListKind: Bool {
        switch self {
        case .bulletedList, .numberedList, .checklist: true
        default: false
        }
    }

    var isCodeKind: Bool {
        if case .codeBlock = self { return true }
        return false
    }
}
