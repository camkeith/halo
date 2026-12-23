import Foundation

// MARK: - Changing a block's kind (design D3)

extension BlockEdits {
    /// The selection's lines turned into `component`'s kind (Format and the context menu's Turn Into, design D3):
    /// only line markers, fences, the blank lines isolation needs and one level of indent of an item's nested
    /// lines change. Turning lines that are all already that kind into it again makes them body text, as Format's
    /// heading and checklist items toggle. Nil where `TurnIntoCheck` refuses the kind, and for a component that is
    /// not a block kind.
    public static func turnInto(_ component: Component, in text: String, selection: NSRange) -> Edit? {
        TurnIntoCheck(in: text, selection: selection).result(component).edit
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
        /// An indented line below would read as something else after this change, mostly because the kind is written
        /// at the line's start and so ends the list around it. Another kind may still act.
        case linesBelow
    }

    /// The place that stops Turn Into on `selection` before the kind matters, or nil. `TurnIntoCheck` answers for
    /// one kind.
    public static func turnIntoRefusal(in text: String, selection: NSRange) -> TurnIntoRefusal? {
        Document(text).turnIntoRefusal(selection)
    }

    /// Where Turn Into acts for one text and selection. A menu asks for ten kinds, and this scans the note once.
    public struct TurnIntoCheck {
        let document: Document
        let selection: NSRange
        /// What stops the change before its kind matters.
        let refusal: TurnIntoRefusal?
        /// What starts on each line now, read only where an indented line could come to read differently.
        let lineStarts: [Int: [HaloMarkdown.LineStart]]?
        /// The note's code and raw HTML, read only for an empty line.
        let code: [String]

        public init(in text: String, selection: NSRange) {
            let document = Document(text, caret: selection.length == 0 ? selection.location : nil)
            self.document = document
            self.selection = selection
            refusal = document.turnIntoRefusal(selection)
            let indented = refusal == nil && document.scope(selection).map(document.hasIndentedLine(around:)) == true
            lineStarts = indented ? HaloMarkdown.lineStarts(text) : nil
            code = refusal == nil && document.isEmptyLine(selection) ? Document.verbatim(text) : []
        }

        /// Why `component` is off here, or nil where it acts (design D3).
        public func refusal(for component: Component) -> TurnIntoRefusal? { result(component).refusal }

        /// The edit for `component` with `mapping` (the selection when nil) carried through it, or why there is none.
        func result(
            _ component: Component, mapping: NSRange? = nil, toggles: Bool = true
        ) -> (edit: Edit?, refusal: TurnIntoRefusal?) {
            switch component {
            case .bodyText, .heading, .bulletedList, .numberedList, .checklist, .quote, .callout, .codeBlock: break
            case .table, .divider, .embed: return (nil, nil)
            }
            if let refusal {
                // The lines under an item matter only where they move, and a box after a bullet moves nothing.
                guard component == .checklist, document.checklistMovesNothing(selection) else { return (nil, refusal) }
            }
            if document.isEmptyLine(selection) {
                return document.turnEmptyLine(selection, into: component, mapping, code)
            }
            var made: Edit?
            if component.isCodeKind || component.isHeading || component.isListKind,
                let plain = document.unwrappingQuotes(selection, for: component, mapping: mapping)
            {
                // Body Text first, then the kind on the paragraphs and lists that gives (design D3).
                let rest = TurnIntoCheck(in: plain.edit.change.text, selection: plain.lines)
                    .result(component, mapping: plain.edit.selection, toggles: false)
                guard let edit = rest.edit else { return rest }
                made = Edit(
                    change: plain.edit.change.followed(by: edit.change, original: document.text),
                    selection: edit.selection)
            } else {
                made = document.turnInto(component, selection: selection, mapping: mapping, toggles: toggles)
            }
            guard let made else { return (nil, nil) }
            if let lineStarts, let scope = document.scope(selection, requested: component),
                let refusal = document.misreading(of: component, on: scope, lineStarts, after: made)
            {
                return (nil, refusal)
            }
            return (made, nil)
        }
    }
}

extension BlockEdits.Document {
    func turnIntoRefusal(_ selection: NSRange) -> BlockEdits.TurnIntoRefusal? {
        switch region(of: selection) {
        case .table: return .table
        case .frontMatter: return .frontMatter
        case .body, .codeBlock: break
        }
        if touchesHTML(selection) { return .html }
        guard let scope = scope(selection) else { return nil }
        let moved = unevenlyMovedLines(scope)
        let verbatim = HaloMarkdown.verbatimBlocks(text)
        if let refusal = refusal(of: verbatim, on: [scope.first...scope.last] + moved.lines) { return refusal }
        if moved.tabbed { return .unevenIndent }
        if innerItemWithNestedLines(scope) { return .innerItem }
        return rereadRefusal(of: verbatim, outside: scope, selection)
    }

    func touchesHTML(_ selection: NSRange) -> Bool {
        touchedLines(selection).contains { line in
            blockIndex(holding: line.start).map { blocks[$0].kind == .html } ?? false
        }
    }

    /// Whether `selection` touches only empty lines outside every block.
    func isEmptyLine(_ selection: NSRange) -> Bool {
        touchedLines(selection).allSatisfy { isBlank($0) && blockIndex(holding: $0.start) == nil }
    }

    /// The kind's empty block on an empty line, as Insert writes it: there are no words to change. Refused where the new
    /// block, empty or once it holds a word, would make code or raw HTML (`code`) read differently.
    func turnEmptyLine(
        _ selection: NSRange, into component: BlockEdits.Component, _ mapping: NSRange?, _ code: [String]
    ) -> (edit: BlockEdits.Edit?, refusal: BlockEdits.TurnIntoRefusal?) {
        let edit = insert(component, atLine: caretLine(for: mapping ?? selection))
        guard !code.isEmpty else { return (edit, nil) }
        for made in [edit.change.text, edit.typed] {
            var after = Self.verbatim(made)
            // The new code block itself is the first one that was not there.
            let new = after.indices.first { $0 >= code.count || after[$0] != code[$0] }
            if component.isCodeKind, let new { after.remove(at: new) }
            if after != code { return (nil, .linesBelow) }
        }
        return (edit, nil)
    }

    /// The note's code and raw HTML in order, each with which of the two it is.
    static func verbatim(_ text: String) -> [String] {
        HaloMarkdown.verbatimBlocks(text).map { ($0.isHTML ? "html " : "code ") + $0.content }
    }

    /// Whether a line is a quote line or a callout's head with no words after its markers.
    func isEmptyQuoteLine(_ mark: MarkedLine) -> Bool {
        (mark.kind == .quote || mark.kind == .calloutHead) && units.isBlank(mark.contentStart, mark.line.end)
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

    /// Whether a line could come to read differently: one in `scope` sits deep in a list or quote, or behind a tab,
    /// which grows wider when the quote markers before it go, or an indented line of that list or quote, or a lazy
    /// one, follows.
    func hasIndentedLine(around scope: Scope) -> Bool {
        var current = line(at: scope.first)
        while true {
            if !isBlank(current) {
                let prefix = containerPrefix(current)
                let depth = prefix.columns - 2 * prefix.quotes
                if depth >= (current.start > scope.last ? 1 : 4) || hasTabbedPrefix(current) { return true }
                if current.start > scope.last, prefix.quotes == 0 { return isLazyLine(current) }
            }
            if current.next >= units.count || current.next == current.start { return false }
            current = line(at: current.next)
        }
    }

    /// Why `edit` would make a line read as something it is not, or nil (design D3). `before` holds what starts on
    /// each line now. Below `scope` every line keeps its reading, except that one that only carried on the block
    /// above may start a block of its own, but not code. The changed lines give code to Code Block alone.
    func misreading(
        of component: BlockEdits.Component, on scope: Scope, _ before: [Int: [HaloMarkdown.LineStart]],
        after edit: BlockEdits.Edit
    ) -> BlockEdits.TurnIntoRefusal? {
        let after = HaloMarkdown.lineStarts(edit.change.text)
        let last = line(at: scope.last)
        let count = units.lineBreaks(to: units.count)
        let made = Array(edit.change.text.utf16)
        let shift = made.lineBreaks(to: made.count) - count
        let first = units.lineBreaks(to: scope.first) + 1
        let below = last.next > last.end ? units.lineBreaks(to: last.next) + 1 : count + 2
        for number in below..<count + 2 {
            let old = before[number] ?? []
            let new = after[number + shift] ?? []
            // Words indented to a new list item's own join it.
            let joins = number == below && component.isListKind && marked(line(at: last.next)).kind == .plain
            if joins, old == [.paragraph], new.isEmpty { continue }
            if old.isEmpty ? new.contains(where: \.isCode) : new != old { return .linesBelow }
        }
        if component.isCodeKind || scope.unwrapsCode { return nil }
        let madeCode = (first..<max(first, below + shift)).contains {
            after[$0]?.contains(where: \.isCode) == true
        }
        return madeCode ? .innerItem : nil
    }

    /// Whether Checklist leaves every line under the changed items as it is: each is a bullet with one space after it,
    /// where the box goes, and keeps its indent, not all have one yet, and none holds code or raw HTML on its own line.
    func checklistMovesNothing(_ selection: NSRange) -> Bool {
        guard region(of: selection) == .body, !touchesHTML(selection), let scope = scope(selection) else {
            return false
        }
        let marks = touchedLines(selection).filter { !isBlank($0) }.map(marked)
        var enclosing: [Int: Int] = [:]
        return marks.contains { $0.kind == .bullet }
            && marks.allSatisfy { mark in
                mark.item.map { $0.bullet != nil && contentWidth(of: $0) == $0.indentColumns + 2 } ?? false
                    && indent(of: mark, shift: 0, known: &enclosing) == mark.indent
            }
            && refusal(of: HaloMarkdown.verbatimBlocks(text), on: [scope.first...scope.last]) == nil
            && !innerItemWithNestedLines(scope)
    }

    /// Body Text on every callout `selection` changes from its head line, on quote lines with no words among them and,
    /// except for Code Block, which keeps a quote's lines byte for byte, on each run of quote lines it touches where
    /// one holds a block of its own: one edit with `mapping` carried through it, and the range that holds the changed
    /// lines after it. Nil where there is nothing of the kind.
    func unwrappingQuotes(
        _ selection: NSRange, for component: BlockEdits.Component, mapping: NSRange?
    ) -> (edit: BlockEdits.Edit, lines: NSRange)? {
        guard let scope = scope(selection) else { return nil }
        var runs: [(range: NSRange, unwraps: Bool)] = []
        var isRun = false
        let lines = touchedLines(NSRange(scope.first, line(at: scope.last).end))
        let isEmpty = lines.allSatisfy { isBlank($0) || isEmptyQuoteLine(marked($0)) }
        for current in lines {
            let mark = marked(current)
            let isHead = mark.kind == .calloutHead
            guard isHead || mark.kind == .quote else {
                isRun = false
                continue
            }
            if isHead || !isRun { runs.append((NSRange(current.start, current.end), false)) }
            isRun = true
            runs[runs.count - 1].range = NSRange(runs[runs.count - 1].range.location, current.end)
            if isHead || isEmpty || (!component.isCodeKind && startsWithMarker(mark)) {
                runs[runs.count - 1].unwraps = true
            }
        }
        var made: BlockEdits.Edit?
        for run in runs.reversed() where run.unwraps {
            let document = made.map { BlockEdits.Document($0.change.text) } ?? self
            guard
                let edit = document.turnInto(
                    .bodyText(""), selection: run.range, mapping: made?.selection ?? mapping ?? selection)
            else { continue }
            let change = made?.change.followed(by: edit.change, original: text) ?? edit.change
            made = BlockEdits.Edit(change: change, selection: edit.selection)
        }
        guard let made else { return nil }
        let tail = units.count - line(at: scope.last).end
        return (made, NSRange(scope.first, (made.change.text as NSString).length - tail))
    }

    /// Whether a quote line's words start with a marker of their own: a list item, a heading or a quote.
    func startsWithMarker(_ mark: MarkedLine) -> Bool {
        let words = BlockScanner.Line(start: mark.contentStart, end: mark.line.end, next: mark.line.next)
        switch marked(words).kind {
        case .plain, .calloutHead: return false
        case .heading, .bullet, .numbered, .checklist, .quote: return true
        }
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

    /// The edit for `requested` with `mapping` (the selection when nil) carried through it. `toggles`: lines that are
    /// all that kind already become body text.
    func turnInto(
        _ requested: BlockEdits.Component, selection: NSRange, mapping: NSRange? = nil, toggles: Bool = true
    ) -> BlockEdits.Edit? {
        guard let scope = scope(selection, requested: requested) else { return nil }
        let (first, last, unwrapsCode) = (scope.first, scope.last, scope.unwrapsCode)
        let mapping = mapping ?? selection
        if let change = scope.calloutTypeChange {
            return finish([Piece(range: change.range, text: change.type, caret: nil)], mapping: mapping)
        }
        var changes: [Change] = []
        // A callout is not that kind already: Quote on one whose head goes keeps its lines quoted.
        var leavesCallout = false
        var current = line(at: first)
        var emptyQuotes: [MarkedLine] = []
        let fencedLines = unwrapsCode ? fenceLines(from: first, to: last) : []
        while true {
            if fencedLines.contains(current.start) {
                changes.append(.removed(current))
            } else if isBlank(current) {
                changes.append(.separator(current))
            } else {
                let mark = marked(current)
                if mark.kind == .calloutHead { leavesCallout = true }
                if isEmptyQuoteLine(mark) { emptyQuotes.append(mark) }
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
        var contents = changes.compactMap { if case .content(let mark) = $0 { mark } else { nil } }
        if contents.isEmpty, !unwrapsCode, var empty = emptyQuotes.first {
            // A quote or callout with no words yet: its first line takes the kind and its other lines go.
            empty.kind = .quote
            empty.contentStart = empty.line.end
            contents = [empty]
            changes = [.content(empty)] + emptyQuotes.dropFirst().map { .removed($0.line) }
        }
        guard !contents.isEmpty || unwrapsCode else { return nil }

        var target = requested
        if unwrapsCode, case .codeBlock = requested { target = .bodyText("") }
        if toggles, !unwrapsCode, !leavesCallout, isAlready(target, contents) { target = .bodyText("") }
        return apply(target, changes: changes, unwrapsCode: unwrapsCode, selection: mapping)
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
            // After the last line of words: a removed underline takes its line break along, and a closing fence there
            // would run into the line below.
            let end = changes.reversed().lazy.compactMap {
                if case .content(let mark) = $0 { mark.line.end } else { nil }
            }
            pieces.append(
                Piece(
                    range: NSRange(location: end.first ?? lastLine.end, length: 0), text: newline + "```", caret: nil,
                    trails: true))
        }
        // A code block keeps its lines byte for byte, wrapped or unwrapped into body text.
        let verbatim = target.isCodeKind || (unwrapsCode && target == .bodyText(""))
        let quoted: Bool = {
            switch target {
            case .quote, .callout: true
            default: false
            }
        }()
        // The numbers above, the next one and the step to the one after it, for items right in the item whose content is
        // at `outer`.
        var count: NumbersGoingOn = ([], nil, 1, 1)
        var outer = Int.max
        // The numbered lists written so far that a list below could go on in, innermost last: their items' column, the
        // column past which lines are in the last one, and their numbers.
        var lists: [(columns: Int, content: Int, delimiter: UInt16, numbers: [Int])] = []
        let below = target == .numberedList ? blockBelow(lastLine) : nil
        var previous: MarkedLine?
        // The line of words directly above, a removed underline or fence between them left out.
        var above: MarkedLine?
        // The column the last new list item's own lines sit at.
        var innerColumn = 0
        // A list marker of another width moves the lines nested in its item with it, and an item that leaves its
        // list takes them one level out, so the outline keeps its depth (design D3). Innermost item last; each
        // delta is the shift the lines nested in that item take.
        var nesting: [(item: ItemMarker, delta: Int)] = []
        // The numbered items written so far that can hold the next line, innermost last: the column their content
        // starts at and the next number there, so every level counts from one of its own.
        var numbering: [(column: Int, next: Int)] = []
        var enclosing: [Int: Int] = [:]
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
                above = nil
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
                // A heading's words stay a paragraph of their own beside the lines changed with them.
                if !verbatim, quoted || target == .bodyText(""), let above, separatesHeading(mark, from: above) {
                    let start = NSRange(location: mark.line.start, length: 0)
                    pieces.append(Piece(range: start, text: (quoted ? ">" : "") + newline, caret: nil))
                }
                above = mark
                while let last = nesting.last, mark.indentColumns < contentWidth(of: last.item) {
                    nesting.removeLast()
                }
                if verbatim {
                    if target.isCodeKind, let item = mark.item { nesting.append((item, -contentWidth(of: item))) }
                    previous = mark
                    continue
                }
                let shift = nesting.last?.delta ?? 0
                let indent = indent(of: mark, shift: shift, known: &enclosing)
                let columns = Array(indent.utf16).columns(0, indent.utf16.count)
                while let last = numbering.last, columns < last.column { numbering.removeLast() }
                if target == .numberedList, numbering.isEmpty {
                    let around = enclosingColumn(of: mark, known: &enclosing)
                    if around < outer { count = numbersGoingOn(to: mark, before: changes, below: below) }
                    outer = min(outer, around)
                }
                let isOutermost = numbering.isEmpty
                let number = numbering.last?.next ?? count.next
                let delimiter = (isOutermost ? count.delimiter : nil) ?? mark.item?.delimiter ?? Unit.period
                let prefix = prefix(for: target, mark, indent: indent, number: number, delimiter: delimiter)
                if isOutermost { count.next += count.step } else { numbering[numbering.count - 1].next += 1 }
                var words = mark.contentStart
                if mark.kind == .checklist, target != .checklist {
                    // Left there, the spaces after a task box would widen the new marker past the item's nested lines.
                    while words < mark.line.end, Unit.isSpaceOrTab(units[words]) { words += 1 }
                }
                pieces.append(minimal(NSRange(mark.line.start, words), prefix))
                let marker = Array(prefix.utf16)
                // Past the new marker, without its task box.
                innerColumn = marker.columns(0, marker.count) - (target == .checklist ? 4 : 0)
                numbering.append((innerColumn, 1))
                if target == .numberedList {
                    while let last = lists.last, last.columns > mark.indentColumns { lists.removeLast() }
                    if lists.last?.columns != mark.indentColumns {
                        lists.append((mark.indentColumns, 0, delimiter, isOutermost ? count.above : []))
                    }
                    lists[lists.count - 1].content = mark.item.map(contentWidth) ?? innerColumn
                    lists[lists.count - 1].numbers.append(number)
                }
                if let item = mark.item {
                    // Where the lines nested in the item go: past the new marker, to the content of the item around
                    // a body paragraph, and to the line's start under any other kind.
                    let width = contentWidth(of: item)
                    let column: Int
                    switch target {
                    case .bulletedList, .numberedList, .checklist: column = innerColumn
                    case .bodyText: column = enclosingColumn(of: mark, known: &enclosing) + shift
                    default: column = 0
                    }
                    nesting.append((item, column - width))
                }
                if isTitle {
                    pieces.append(
                        Piece(
                            range: NSRange(location: mark.line.end, length: 0),
                            text: newline + (quoted ? ">" : ""), caret: nil, trails: true))
                    previous = nil
                    above = nil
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
        if let next = after.map({ line(at: $0) }), !isBlank(next),
            needsBlankBelow(next, last: lastLine, target: target, innerColumn: innerColumn)
        {
            pieces.append(
                Piece(range: NSRange(location: lastLine.end, length: 0), text: newline, caret: nil, trails: true))
        }
        // A numbered list right below goes on from the new items.
        for list in lists {
            guard let below, let last = list.numbers.last else { break }
            let items = self.list(at: list.columns, delimiter: list.delimiter, below: below, past: list.content)
            pieces += joining(items, after: last, in: list.numbers)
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

    /// Whether `mark` and `above` are lines of two blocks and either is a heading.
    func separatesHeading(_ mark: MarkedLine, from above: MarkedLine) -> Bool {
        guard let index = blockIndex(holding: mark.line.start), let other = blockIndex(holding: above.line.start),
            index != other
        else { return false }
        return [index, other].contains { if case .heading = blocks[$0].kind { true } else { false } }
    }

    /// Where a line's hard break markup starts: before its trailing spaces and tabs, and before a trailing `\`.
    func hardBreakStart(_ line: BlockScanner.Line) -> Int {
        var end = units.trimmedEnd(line.start, line.end)
        var backslashes = 0
        while end - backslashes > line.start, units[end - backslashes - 1] == Unit.backslash { backslashes += 1 }
        if backslashes % 2 == 1 { end -= 1 }
        return units.trimmedEnd(line.start, end)
    }

    /// The indent a line takes. It moves by `shift` columns when the item it sits in moves its nested lines (spaces,
    /// because a tab there is refused), and a line indented too deep to start a block, which only continued a
    /// paragraph, takes the indent of the item around it.
    func indent(of mark: MarkedLine, shift: Int, known: inout [Int: Int]) -> String {
        guard mark.kind != .quote, mark.kind != .calloutHead else { return "" }
        let enclosing = mark.indentColumns < 4 ? 0 : enclosingColumn(of: mark, known: &known)
        let columns = mark.indentColumns - enclosing < 4 ? mark.indentColumns : enclosing
        return columns + shift == mark.indentColumns
            ? mark.indent : String(repeating: " ", count: max(0, columns + shift))
    }

    /// The marker a line takes for `target`, after `indent` where the kind keeps it.
    func prefix(
        for target: BlockEdits.Component, _ mark: MarkedLine, indent: String, number: Int, delimiter: UInt16
    ) -> String {
        switch target {
        case .heading(let level): return String(repeating: "#", count: min(6, max(1, level))) + " "
        case .bulletedList:
            if let item = mark.item, let bullet = item.bullet { return indent + bulletString(bullet) + " " }
            return indent + "- "
        case .checklist:
            if let item = mark.item, let bullet = item.bullet { return indent + bulletString(bullet) + " [ ] " }
            return indent + "- [ ] "
        case .numberedList: return indent + "\(number)\(delimiter == Unit.closeParen ? ")" : ".") "
        case .quote, .callout: return "> "
        case .bodyText, .codeBlock, .table, .divider, .embed: return indent
        }
    }

    func bulletString(_ unit: UInt16) -> String { UnicodeScalar(unit).map { String(Character($0)) } ?? "-" }

    /// The numbers and the delimiter of the list above the changed lines, if any, then the next number and the step to the
    /// one after it.
    typealias NumbersGoingOn = (above: [Int], delimiter: UInt16?, next: Int, step: Int)

    /// How a new numbered item at `mark` counts: on from the last item of the list above the changed lines that it joins,
    /// with its delimiter, else from 1. A list that repeats one number, here or below, goes on repeating it.
    func numbersGoingOn(to mark: MarkedLine, before changes: [Change], below: Int?) -> NumbersGoingOn {
        let last = firstLine(of: changes).flatMap { lastItem(at: mark.indentColumns, before: $0.start) }
        let above = last.map(listNumbers) ?? []
        let delimiter = last?.delimiter
        let items = below.map {
            list(
                at: mark.indentColumns, delimiter: delimiter ?? mark.item?.delimiter ?? Unit.period, below: $0,
                past: mark.item.map(contentWidth) ?? mark.indentColumns + 3)
        }
        let new = Self.numberAfter(last?.number ?? 0, in: above, with: items?.compactMap(\.number) ?? [])
        return (above, delimiter, new.next, new.step)
    }

    /// The index of the block that ends with `line`, words that only carry it on left out; nil where more of a quote
    /// follows, which stays between the changed lines and what is below.
    func blockBelow(_ line: BlockScanner.Line) -> Int? {
        guard let index = blockIndex(holding: line.start) else { return nil }
        if line.next < blocks[index].range.end, marked(self.line(at: line.next)).kind != .plain { return nil }
        return index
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
        item.markerEnd == item.line.end ? markerColumn(of: item) + 1 : contentOnceTyped(item)
    }

    /// The same for an empty item once it holds a word at its line's end: the spaces there stay after its marker.
    func contentOnceTyped(_ item: ItemMarker) -> Int {
        let marker = markerColumn(of: item)
        let content = units.columns(item.line.start, item.markerEnd)
        return (1...4).contains(content - marker) ? content : marker + 1
    }

    /// The column right after `item`'s marker.
    func markerColumn(of item: ItemMarker) -> Int {
        item.indentColumns + (item.numberRange.map { $0.length + 1 } ?? 1)
    }

    /// The column the content of the innermost item around `mark`'s line starts at, or 0 outside a list. `known` holds
    /// the answers by line start, so a run of siblings walks up to their parent once.
    func enclosingColumn(of mark: MarkedLine, known: inout [Int: Int]) -> Int {
        if let column = known[mark.line.start] { return column }
        var result = 0
        var bound = mark.indentColumns
        var cursor = previousLine(before: mark.line.start)
        while bound > 0, let current = cursor {
            if !isBlank(current), !isLazyLine(current) {
                let above = marked(current)
                if let item = above.item, contentWidth(of: item) <= bound {
                    // An item later on the same line (`- - a`) holds what its own content column allows.
                    let inner = itemColumns(current).filter { $0.quotes == 0 && $0.column <= bound }.map(\.column)
                    result = max(contentWidth(of: item), inner.max() ?? 0)
                    break
                }
                if above.indentColumns <= bound {
                    bound = above.indentColumns
                    if let column = known[current.start] {
                        result = column
                        break
                    }
                }
            }
            cursor = previousLine(before: current.start)
        }
        known[mark.line.start] = result
        return result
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
        nestedLines(past: item.indentColumns, from: start)
    }

    /// The same for the lines indented past `indent` columns.
    func nestedLines(past indent: Int, from start: Int) -> [BlockScanner.Line] {
        var result: [BlockScanner.Line] = []
        var current = line(at: start)
        while current.start < units.count {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if columns > indent {
                    result.append(current)
                } else if !isLazyLine(current) {
                    break
                }
            } else if let next = nextNonBlankLine(from: current.next), next.start > current.start {
                let (columns, _) = units.indentation(next.start, next.end)
                guard columns > indent else { break }
            } else {
                break
            }
            if current.next >= units.count || current.next == current.start { break }
            current = line(at: current.next)
        }
        return result
    }

    /// Whether a scanned block starts on `line`.
    func startsBlock(_ line: BlockScanner.Line) -> Bool {
        blockIndex(holding: line.start).map { blocks[$0].range.location } == line.start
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

    func needsBlankBelow(
        _ below: BlockScanner.Line, last: BlockScanner.Line, target: BlockEdits.Component, innerColumn: Int
    ) -> Bool {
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
            // Words indented to the new item's own join it; any others would only be read into it.
            return mark.kind == .plain && !sameBlock && mark.indentColumns < innerColumn
        case .quote, .callout:
            return (mark.kind == .plain && !sameBlock) || mark.kind == .quote || mark.kind == .calloutHead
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
    /// are one replacement. A line break added after the words stays its own, so the caret there can stay before it.
    func merged(_ pieces: [Piece]) -> [Piece] {
        let sorted = pieces.enumerated().sorted {
            ($0.element.range.location, $0.element.range.length, $0.offset)
                < ($1.element.range.location, $1.element.range.length, $1.offset)
        }.map(\.element)
        var result: [Piece] = []
        for piece in sorted {
            if var last = result.last, piece.range.location <= last.range.end,
                !(piece.trails && piece.range.location == last.range.end)
            {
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
                if piece.trails, piece.range.location == offset { continue }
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

    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }

    var isCodeKind: Bool {
        if case .codeBlock = self { return true }
        return false
    }
}
