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
        /// touched, or a callout's head line takes the whole callout with it.
        case nestedCode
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
        return verbatimRefusal(lines: [scope.first...scope.last] + unevenlyMovedLines(after: scope.last))
    }

    /// The nested lines an item leaving its list moves out by less than its content offset (a line indented with a
    /// tab, say), as one-line ranges. Code or HTML there would not keep its text; lines moved by the whole offset
    /// keep it. Counted whatever the kind, so a list kind is refused there too.
    func unevenlyMovedLines(after last: Int) -> [ClosedRange<Int>] {
        var current = line(at: last)
        while isBlank(current), let above = previousLine(before: current.start) { current = above }
        guard let item = marked(current).item, current.next < units.count, current.next != current.start else {
            return []
        }
        return outdentNested(after: item, from: current.next).short.map { $0...$0 }
    }

    /// Code and raw HTML at any depth that `lines` (ranges of line starts) reach. A top-level code block is not
    /// refused: Turn Into acts on the whole fence. swift-markdown runs only when a container or HTML block is among
    /// those lines.
    func verbatimRefusal(lines: [ClosedRange<Int>]) -> BlockEdits.TurnIntoRefusal? {
        func reached(_ start: Int, _ end: Int) -> Bool {
            lines.contains { $0.lowerBound <= end && $0.upperBound >= start }
        }
        let reachesContainer = blocks.contains { block in
            guard reached(block.range.location, lineStart(containing: block.range.end)) else { return false }
            switch block.kind {
            case .blockQuote, .callout, .listItem, .html, .footnoteDefinition: return true
            default: return block.entryState.container != nil
            }
        }
        guard reachesContainer else { return nil }
        var refusal: BlockEdits.TurnIntoRefusal?
        for block in HaloMarkdown.verbatimBlocks(text) where block.isHTML || block.depth > 0 {
            let start = lineStart(containing: block.range.location)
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
        return scope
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
        for change in changes {
            switch change {
            case .removed(let removed):
                pieces.append(Piece(range: removalRange(removed), text: "", caret: nil))
                previous = nil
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
                if verbatim {
                    previous = mark
                    continue
                }
                let prefix = prefix(for: target, mark, number: &number)
                pieces.append(minimal(NSRange(mark.line.start, mark.contentStart), prefix))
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
        let lastContent = changes.reversed().compactMap { if case .content(let mark) = $0 { mark } else { nil } }.first
        var after = lastLine.next < units.count && lastLine.next != lastLine.start ? lastLine.next : nil
        // An item that leaves its list takes its nested lines out of its depth.
        if let item = lastContent?.item, !target.isListKind, let next = after {
            let outdent = outdentNested(after: item, from: next)
            pieces += outdent.pieces
            if outdent.pieces.isEmpty == false { after = outdent.first }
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

    /// The marker a line takes for `target`.
    func prefix(for target: BlockEdits.Component, _ mark: MarkedLine, number: inout Int) -> String {
        let indent = mark.kind == .quote || mark.kind == .calloutHead ? "" : mark.indent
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
            let item = itemMarker(above), let number = item.number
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

    /// The nested lines of `item` from `start` on, each moved out by the item's content offset, and the line starts
    /// of those moved by less (`short`).
    func outdentNested(after item: ItemMarker, from start: Int) -> (pieces: [Piece], first: Int?, short: [Int]) {
        let width = item.contentStart - item.line.start - (item.hasTask ? 4 : 0)
        var pieces: [Piece] = []
        var first: Int?
        var short: [Int] = []
        var current = line(at: start)
        while current.start < units.count {
            if !isBlank(current) {
                let (columns, firstNonSpace) = units.indentation(current.start, current.end)
                guard columns > item.indentColumns else { break }
                var remove = 0
                while remove < width, current.start + remove < firstNonSpace,
                    units[current.start + remove] == Unit.space
                {
                    remove += 1
                }
                if remove > 0 {
                    pieces.append(Piece(range: NSRange(location: current.start, length: remove), text: "", caret: nil))
                    if first == nil { first = current.start }
                }
                if remove < width { short.append(current.start) }
            } else if let next = nextNonBlankLine(from: current.next), next.start > current.start {
                let (columns, _) = units.indentation(next.start, next.end)
                guard columns > item.indentColumns else { break }
            } else {
                break
            }
            if current.next >= units.count || current.next == current.start { break }
            current = line(at: current.next)
        }
        return (pieces, first, short)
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
        case .bodyText: return kind != .closed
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
