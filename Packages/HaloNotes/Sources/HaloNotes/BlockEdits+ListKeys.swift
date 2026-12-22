import Foundation

// MARK: - List and quote keys (design D4)

extension BlockEdits {
    /// What a key does in a list item.
    public enum KeyResult: Sendable, Equatable {
        /// Make this edit, one Undo.
        case edit(Edit)
        /// Nothing to do: the system beep, no change and no Undo (Tab on a first item, Shift-Tab at the top).
        case refuse
        /// Not a list key here: the key does what it does today.
        case notApplicable
    }

    /// Return with a bare caret in a list item, quote or callout body line (design D4): the next item or quote
    /// line, or on an empty one the end of the list or quote with a blank line before the caret's empty line
    /// (a split in the middle; a nested empty item outdents instead). Nil elsewhere, where Return types a line
    /// break as today.
    public static func returnKey(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let document = Document(text)
        guard document.region(of: selection) == .body else { return nil }
        return document.returnKey(at: selection.location)
    }

    /// Tab in a list item: indents it and its nested lines by the earlier sibling's content offset.
    public static func indent(in text: String, selection: NSRange) -> KeyResult {
        let document = Document(text)
        guard document.region(of: selection) == .body else { return .notApplicable }
        return document.indent(at: selection.location)
    }

    /// Shift-Tab in a list item: outdents it and its nested lines to its parent's indent.
    public static func outdent(in text: String, selection: NSRange) -> KeyResult {
        let document = Document(text)
        guard document.region(of: selection) == .body else { return .notApplicable }
        return document.outdent(at: selection.location)
    }

    /// Backspace in Source (design D4): on an empty list or checklist item with the caret at its end, the item
    /// ends as Return on it does (a nested one outdents); on an empty line between the two halves of one split
    /// list or quote, the halves join again. Nil elsewhere, where Backspace deletes one character.
    public static func backspace(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let document = Document(text)
        guard document.region(of: selection) == .body else { return nil }
        if let rejoin = document.rejoin(at: selection.location) { return rejoin }
        let line = document.line(at: document.lineStart(containing: selection.location))
        let mark = document.marked(line)
        guard mark.item != nil, selection.location == line.end, document.units.isBlank(mark.contentStart, line.end)
        else { return nil }
        return document.returnKey(at: selection.location)
    }

    /// Backspace at a line's content start in Live Preview (design D4): outdents a nested item, turns a top-level
    /// item, a heading or a quote's first line into body text with isolation, and joins a later quote or callout
    /// body line to the line before. Nil elsewhere.
    public static func backspaceAtContentStart(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let document = Document(text)
        guard document.region(of: selection) == .body else { return nil }
        if let rejoin = document.rejoin(at: selection.location) { return rejoin }
        return document.backspaceAtContentStart(selection.location)
    }
}

extension BlockEdits.Document {
    /// A line's quote prefix (`> `, `> > `): how many `>` it has and where the text after it starts.
    struct Container {
        var depth: Int
        var contentStart: Int
    }

    func quoteContainer(_ line: BlockScanner.Line) -> Container? {
        let (_, first) = units.indentation(line.start, line.end)
        guard first < line.end, units[first] == Unit.greaterThan else { return nil }
        var index = first
        var depth = 0
        var end = first
        while index < line.end, units[index] == Unit.greaterThan || Unit.isSpaceOrTab(units[index]) {
            if units[index] == Unit.greaterThan { depth += 1 }
            index += 1
            end = index
        }
        return Container(depth: depth, contentStart: end)
    }

    /// The list item on a line, inside a quote prefix when there is one, with the text before its marker.
    func listItem(_ line: BlockScanner.Line) -> (lead: String, item: ItemMarker)? {
        if let quote = quoteContainer(line) {
            let inner = BlockScanner.Line(start: quote.contentStart, end: line.end, next: line.next)
            guard let item = itemMarker(inner), !isThematicBreakLine(inner) else { return nil }
            return (units.string(NSRange(line.start, quote.contentStart)), item)
        }
        guard let item = itemMarker(line), !isThematicBreakLine(line) else { return nil }
        return (item.indent, item)
    }

    // MARK: Return

    func returnKey(at caret: Int) -> BlockEdits.Edit? {
        let current = line(at: lineStart(containing: caret))
        if let (lead, item) = listItem(current) {
            guard caret >= item.contentStart else { return nil }
            let lead = quoteContainer(current) != nil ? lead : item.indent
            if units.isBlank(item.contentStart, current.end) {
                if quoteContainer(current) == nil, item.indentColumns > 0, parentItem(of: current) != nil,
                    case .edit(let edit) = outdent(at: caret)
                {
                    return edit
                }
                return endBlock(current)
            }
            let marker = nextMarker(after: item, on: current)
            let inserted = lineEnding + lead + marker.text
            var pieces = [
                Piece(
                    range: NSRange(location: caret, length: 0), text: inserted,
                    caret: (inserted as NSString).length)
            ]
            pieces += marker.renumbering
            return finish(pieces)
        }
        if let quote = quoteContainer(current) {
            // On a callout's head line the new line is its first body line, after the type marker.
            let head = marked(current).kind == .calloutHead
            if !head, units.isBlank(quote.contentStart, current.end) { return endBlock(current) }
            if !head, caret < quote.contentStart { return nil }
            let prefix = String(repeating: "> ", count: max(1, quote.depth))
            let at = head ? max(caret, marked(current).contentStart) : caret
            let inserted = lineEnding + prefix
            return finish([
                Piece(
                    range: NSRange(location: at, length: 0), text: inserted,
                    caret: (inserted as NSString).length)
            ])
        }
        return nil
    }

    /// The marker Return writes after `item`, and the later items' new numbers.
    func nextMarker(after item: ItemMarker, on line: BlockScanner.Line) -> (text: String, renumbering: [Piece]) {
        if let bullet = item.bullet {
            return (bulletString(bullet) + (item.hasTask ? " [ ] " : " "), [])
        }
        guard let number = item.number, let index = blockIndex(holding: line.start) else { return ("1. ", []) }
        let list: (before: [ItemMarker], after: [ItemMarker]) =
            quoteContainer(line) == nil ? siblings(ofItemAt: index) : ([item], [])
        let next = Self.nextNumber(in: list.before.compactMap(\.number) + list.after.compactMap(\.number), last: number)
        let delimiter = item.delimiter == Unit.closeParen ? ")" : "."
        let task = item.hasTask ? "[ ] " : ""
        return ("\(next)\(delimiter) " + task, renumber(list, from: next))
    }

    /// An empty item or quote line taken out of its block (design D3 isolation): the line becomes the caret's
    /// empty line, with a blank line above it and, when a line follows, a blank line below it.
    func endBlock(_ current: BlockScanner.Line) -> BlockEdits.Edit {
        let above = previousLine(before: current.start).map { !isBlank($0) } ?? false
        let below = current.next < units.count && current.next != current.start && !isBlank(line(at: current.next))
        let lead = above ? lineEnding : ""
        let text = lead + (below ? lineEnding : "")
        return finish([Piece(range: NSRange(current.start, current.end), text: text, caret: (lead as NSString).length)])
    }

    // MARK: Tab and Shift-Tab

    /// The nearest item above `line` with a smaller indent, with nothing at a smaller indent between them.
    func parentItem(of line: BlockScanner.Line) -> ItemMarker? {
        guard let item = itemMarker(line) else { return nil }
        var cursor = previousLine(before: line.start)
        while let current = cursor {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if let other = itemMarker(current), other.indentColumns < item.indentColumns { return other }
                if columns < item.indentColumns, itemMarker(current) == nil, columns == 0 { return nil }
            }
            cursor = previousLine(before: current.start)
        }
        return nil
    }

    /// The nearest earlier item at the same indent in the same list, or nil.
    func earlierSibling(of line: BlockScanner.Line) -> ItemMarker? {
        guard let item = itemMarker(line) else { return nil }
        var cursor = previousLine(before: line.start)
        while let current = cursor {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if let other = itemMarker(current) {
                    if other.indentColumns == item.indentColumns {
                        return other.bullet == item.bullet && other.delimiter == item.delimiter ? other : nil
                    }
                    if other.indentColumns < item.indentColumns { return nil }
                } else if columns <= item.indentColumns {
                    // A continuation or lazy line of an earlier item; keep looking up.
                    if columns == 0, previousLine(before: current.start).map(isBlank) ?? true { return nil }
                }
            }
            cursor = previousLine(before: current.start)
        }
        return nil
    }

    /// The item's line and its nested lines: the lines after it indented past it, with the blank lines among
    /// them.
    func itemLines(_ line: BlockScanner.Line, indent: Int) -> [BlockScanner.Line] {
        var result = [line]
        var cursor = line
        while cursor.next < units.count, cursor.next != cursor.start {
            let next = self.line(at: cursor.next)
            if isBlank(next) {
                guard let after = nextNonBlankLine(from: next.next), next.next < units.count,
                    units.indentation(after.start, after.end).columns > indent
                else { break }
            } else if units.indentation(next.start, next.end).columns <= indent {
                break
            }
            result.append(next)
            cursor = next
        }
        return result
    }

    func indent(at caret: Int) -> BlockEdits.KeyResult {
        let current = line(at: lineStart(containing: caret))
        guard let item = itemMarker(current), quoteContainer(current) == nil else { return .notApplicable }
        guard let sibling = earlierSibling(of: current) else { return .refuse }
        let target = contentWidth(of: sibling)
        let delta = target - item.indentColumns
        guard delta > 0 else { return .refuse }
        let moved = itemLines(current, indent: item.indentColumns).filter { !isBlank($0) }
        var numbers: [Piece] = []
        // The item now nests under its sibling: a numbered item continues a nested list directly above it at
        // its new indent, or starts at 1; the old list's later items close the gap.
        if let number = item.number, let range = item.numberRange, let index = blockIndex(holding: current.start) {
            var newNumber = 1
            if let above = previousLine(before: current.start), let other = itemMarker(above),
                other.indentColumns == target, let value = other.number
            {
                newNumber = value + 1
            }
            if newNumber != number { numbers.append(Piece(range: range, text: String(newNumber), caret: nil)) }
            // The old list's later items, if they counted up from this one, close the gap it leaves.
            let list = siblings(ofItemAt: index)
            numbers += renumber(list, from: list.before.dropLast().last?.number ?? (number - 1))
        }
        return moving(moved, by: delta, with: numbers, caret: caret)
    }

    /// The key's edit: an item's lines `moved` by `delta` columns, with its `numbers`. Where a tab sits in an indent,
    /// code and raw HTML must come out unchanged and one level from where they were, or the key beeps: their lines
    /// first take the spaces in front and keep their own tabs, and are counted in columns if that fails.
    func moving(
        _ moved: [BlockScanner.Line], by delta: Int, with numbers: [Piece], caret: Int
    ) -> BlockEdits.KeyResult {
        func edit(keeping code: Set<Int>) -> BlockEdits.Edit {
            let indents = moved.map { movingIndent($0, by: delta, keepsTabs: code.contains($0.start)) }
            return finish(merged(indents + numbers), mapping: NSRange(location: caret, length: 0))
        }
        guard moved.contains(where: hasTabbedPrefix) else { return .edit(edit(keeping: [])) }
        let blocks = HaloMarkdown.verbatimBlocks(text)
        var code: Set<Int> = []
        let expected = blocks.map { block in
            let lines = moved.filter {
                $0.start <= block.range.end && $0.start >= lineStart(containing: block.range.location)
            }
            code.formUnion(lines.map(\.start))
            return (block.content, block.depth + (lines.isEmpty ? 0 : delta.signum()))
        }
        for made in [edit(keeping: code), edit(keeping: [])] {
            let after = HaloMarkdown.verbatimBlocks(made.change.text)
            if after.count == expected.count, zip(after, expected).allSatisfy({ ($0.content, $0.depth) == $1 }) {
                return .edit(made)
            }
        }
        return .refuse
    }

    /// `line`'s indent moved by `delta` columns: spaces come in front, or spaces and whole tabs go from there, where
    /// the rest of the indent then ends at the right column (or `keepsTabs` asks for its tabs as they are). Otherwise
    /// the indent is written again as spaces, because a tab left in it would run to another stop.
    func movingIndent(_ line: BlockScanner.Line, by delta: Int, keepsTabs: Bool) -> Piece {
        let (columns, first) = units.indentation(line.start, line.end)
        let target = max(0, columns + delta)
        var kept = line.start
        while kept < first, units.columns(line.start, kept) < -delta { kept += 1 }
        let spaces = String(repeating: " ", count: max(0, delta))
        let indent = Array(spaces.utf16) + units[kept..<first]
        if units.columns(line.start, kept) == max(0, -delta),
            keepsTabs || indent.columns(0, indent.count) == target
        {
            return Piece(range: NSRange(line.start, kept), text: spaces, caret: nil)
        }
        return Piece(range: NSRange(line.start, first), text: String(repeating: " ", count: target), caret: nil)
    }

    func outdent(at caret: Int) -> BlockEdits.KeyResult {
        let current = line(at: lineStart(containing: caret))
        guard let item = itemMarker(current), quoteContainer(current) == nil else { return .notApplicable }
        guard item.indentColumns > 0, let parent = parentItem(of: current) else { return .refuse }
        let moved = itemLines(current, indent: item.indentColumns).filter { !isBlank($0) }
        var numbers: [Piece] = []
        if let number = item.number, let range = item.numberRange, let index = blockIndex(holding: current.start) {
            // The old list's later items close the gap; the item follows its parent in the parent's list.
            let list = siblings(ofItemAt: index)
            numbers += renumber(list, from: list.before.dropLast().last?.number ?? (number - 1))
            if let parentNumber = parent.number, parent.delimiter == item.delimiter,
                let parentIndex = blockIndex(holding: parent.line.start)
            {
                let newNumber = parentNumber + 1
                if newNumber != number { numbers.append(Piece(range: range, text: String(newNumber), caret: nil)) }
                let parentList = siblings(ofItemAt: parentIndex)
                numbers += renumber(parentList, from: newNumber)
            }
        }
        return moving(moved, by: parent.indentColumns - item.indentColumns, with: numbers, caret: caret)
    }

    // MARK: Backspace

    /// Backspace on an empty line with one blank line on each side between two parts of one list (same indent,
    /// same bullet or delimiter) or of quotes at the same depth: the line and those blank lines go (design D3).
    func rejoin(at caret: Int) -> BlockEdits.Edit? {
        let current = line(at: lineStart(containing: caret))
        guard current.start == current.end, let blankAbove = previousLine(before: current.start), isBlank(blankAbove),
            let above = previousLine(before: blankAbove.start), !isBlank(above),
            current.next < units.count, current.next != current.start
        else { return nil }
        let blankBelow = line(at: current.next)
        guard isBlank(blankBelow), blankBelow.next < units.count, blankBelow.next != blankBelow.start else {
            return nil
        }
        let below = line(at: blankBelow.next)
        guard !isBlank(below) else { return nil }
        let range = NSRange(above.end, below.start)
        if let top = quoteContainer(above), let bottom = quoteContainer(below) {
            guard top.depth == bottom.depth else { return nil }
            return finish([Piece(range: range, text: lineEnding, caret: (lineEnding as NSString).length)])
                .withCaret(above.end)
        }
        guard quoteContainer(above) == nil, quoteContainer(below) == nil,
            let top = itemMarker(above), let bottom = itemMarker(below),
            top.indentColumns == bottom.indentColumns, top.bullet == bottom.bullet, top.delimiter == bottom.delimiter,
            let topIndex = blockIndex(holding: above.start), let bottomIndex = blockIndex(holding: below.start)
        else { return nil }
        var pieces = [Piece(range: range, text: lineEnding, caret: nil)]
        if top.number != nil {
            let first = siblings(ofItemAt: topIndex).before
            let second = [bottom] + siblings(ofItemAt: bottomIndex).after
            let numbers = (first + second).compactMap(\.number)
            if let last = first.last?.number, !(numbers.count >= 2 && Set(numbers).count == 1),
                let start = second.first?.number,
                second.enumerated().allSatisfy({ $0.element.number == start + $0.offset })
            {
                var value = last + 1
                for item in second {
                    if let numberRange = item.numberRange, item.number != value {
                        pieces.append(Piece(range: numberRange, text: String(value), caret: nil))
                    }
                    value += 1
                }
            }
        }
        return finish(pieces).withCaret(above.end)
    }

    func backspaceAtContentStart(_ caret: Int) -> BlockEdits.Edit? {
        let current = line(at: lineStart(containing: caret))
        let mark = marked(current)
        guard caret == mark.contentStart, mark.kind != .plain else { return nil }
        switch mark.kind {
        case .bullet, .numbered, .checklist:
            if mark.indentColumns > 0, parentItem(of: current) != nil, case .edit(let edit) = outdent(at: caret) {
                return edit
            }
            return turnInto(.bodyText(""), selection: NSRange(location: caret, length: 0))
        case .heading:
            return turnInto(.bodyText(""), selection: NSRange(location: caret, length: 0))
        case .quote:
            guard let index = blockIndex(holding: current.start) else { return nil }
            if blocks[index].range.location == current.start {
                if case .callout = blocks[index].kind { return nil }
                return turnInto(.bodyText(""), selection: NSRange(location: caret, length: 0))
            }
            guard let above = previousLine(before: current.start) else { return nil }
            return finish([Piece(range: NSRange(above.end, mark.contentStart), text: "", caret: 0)])
        case .calloutHead, .plain:
            return nil
        }
    }
}

extension BlockEdits.Edit {
    func withCaret(_ offset: Int) -> BlockEdits.Edit {
        var edit = self
        edit.selection = NSRange(location: offset, length: 0)
        return edit
    }
}
