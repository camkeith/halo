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
    /// (a split in the middle; a nested empty item outdents instead). An edit that changes nothing is a refusal, as
    /// for Tab: code under the empty item would read differently. Nil elsewhere, where Return types a line break as
    /// today.
    public static func returnKey(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let document = Document(text)
        guard document.region(of: selection) == .body else { return nil }
        return document.returnKey(at: selection.location)
    }

    /// Tab in a list item: indents it and its nested lines by the earlier sibling's content offset, or to the column of the
    /// items already nested there.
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
    /// list or quote, the halves join again. Nil elsewhere, and where Return refuses, where Backspace deletes one
    /// character.
    public static func backspace(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let document = Document(text)
        guard document.region(of: selection) == .body else { return nil }
        if let rejoin = document.rejoin(at: selection.location) { return rejoin }
        let line = document.line(at: document.lineStart(containing: selection.location))
        let mark = document.marked(line)
        guard mark.item != nil, selection.location == line.end, document.units.isBlank(mark.contentStart, line.end)
        else { return nil }
        return document.returnKey(at: selection.location).flatMap { $0.change.isEmpty ? nil : $0 }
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
                let refused = BlockEdits.Edit(
                    change: TextChange(text: text, replacements: []), selection: NSRange(location: caret, length: 0))
                if quoteContainer(current) == nil, item.indentColumns > 0, parentItem(of: current) != nil {
                    if case .edit(let edit) = outdent(at: caret) { return edit }
                    return refused
                }
                return endItem(current, item) ?? refused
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
        // The lines nested in the item go on under the new one.
        let nested = widening(item, by: String(next).count - (item.numberRange?.length ?? 0))
        return ("\(next)\(delimiter) " + task, nested + renumber(list, from: next))
    }

    /// An empty item that ends its list, or splits it: `endBlock`, with the lines under it moved out, so they lead the
    /// list's second half. The first item of a numbered list is a removal, so the rest counts from its number. Nil
    /// where code or raw HTML under it would read differently.
    func endItem(_ current: BlockScanner.Line, _ item: ItemMarker) -> BlockEdits.Edit? {
        let quotes = containerPrefix(current).quotes
        var rest: [Piece] = []
        if quotes == 0, let number = item.number, let index = blockIndex(holding: current.start) {
            let list = siblings(ofItemAt: index)
            if list.before.count == 1 { rest = renumber(list, from: number - 1) }
        }
        let under = linesUnderEmptyItem(current, item, quotes: quotes)
        let next = current.next < units.count && current.next != current.start ? line(at: current.next) : nil
        let hasWordsBelow = next.map { !isBlank($0) && listItem($0) == nil } ?? false
        guard !under.isEmpty || hasWordsBelow else { return endBlock(current, with: rest) }
        // Each line that leads the ones under it goes to the line's start. Where that would change code, every line
        // moves by the item's content offset, as Body Text moves them.
        var least = Int.max
        let levels = under.map { line in
            least = min(least, line.columns)
            return least
        }
        let nested = quotes > 0 ? quotedIndent(current, quotes: quotes)?.columns ?? 0 : 0
        let offset = nested > 0 ? nested : contentWidth(of: item)
        let before = reading(Self.withWord(units, onLineAt: current.start))
        let first = units.lineBreaks(to: current.start) + 2
        var kept: BlockEdits.Edit?
        for way in [levels, under.map { _ in offset }] {
            for keepsTabs in [true, false] {
                let moved = zip(under, way).map { $0.moved($1, keepsTabs) }
                // An item that would be read as more of the words above it gets a blank line there.
                var apart: [Int] = []
                while true {
                    let blanks = apart.map { start in
                        let lead = quotedIndent(line(at: start), quotes: quotes)?.range.location ?? start
                        let text = units.string(NSRange(start, lead)) + lineEnding
                        return Piece(range: NSRange(location: start, length: 0), text: text, caret: nil)
                    }
                    let edit = endBlock(current, with: blanks + moved + rest)
                    let after = reading(edit.typed)
                    var added = Array(edit.change.text.utf16).lineBreaks(to: edit.change.text.utf16.count)
                    added -= units.lineBreaks(to: units.count) + blanks.count
                    var lost: Int?
                    var keepsCode = true
                    var number = first
                    var cursor = current
                    while cursor.next < units.count, cursor.next != cursor.start {
                        cursor = line(at: cursor.next)
                        if apart.contains(cursor.start) { added += 1 }
                        let (old, new) = (before[number] ?? [], after[number + added] ?? [])
                        if old.contains(.item), !new.contains(.item) { lost = lost ?? cursor.start }
                        if old.filter({ $0 != .item }) != new.filter({ $0 != .item }) { keepsCode = false }
                        number += 1
                    }
                    if keepsCode, lost == nil { return edit }
                    if keepsCode { kept = kept ?? edit }
                    guard let lost, !apart.contains(lost) else { break }
                    apart.append(lost)
                }
            }
        }
        return kept
    }

    /// The text with a word at the end of the line that starts at `start`, an empty item: `- ` right under words is a
    /// heading's underline until it holds one, and a blank line under an empty item ends it.
    static func withWord(_ units: [UInt16], onLineAt start: Int) -> String {
        let end = units.lineEnd(from: start)
        let word = end > start && Unit.isSpaceOrTab(units[end - 1]) ? "x" : " x"
        return units.string(NSRange(0, end)) + word + units.string(NSRange(end, units.count))
    }

    /// The list items, code and raw HTML that start on each line, by line number from 1.
    func reading(_ text: String) -> [Int: [HaloMarkdown.LineStart]] {
        HaloMarkdown.lineStarts(text).mapValues { $0.filter { $0 == .item || $0.isVerbatim } }
    }

    /// A line under an empty item that moves when the item ends: the columns it is indented, past the quote markers
    /// around the item, and the piece that takes some of them away.
    typealias LineUnderItem = (
        line: BlockScanner.Line, columns: Int, moved: (_ columns: Int, _ keepsTabs: Bool) -> Piece
    )

    /// The lines nested in an empty item, blank ones left out. Inside `quotes`, where a nested item does not outdent
    /// but ends the whole list, the later lines of the lists around it too.
    func linesUnderEmptyItem(_ current: BlockScanner.Line, _ item: ItemMarker, quotes: Int) -> [LineUnderItem] {
        guard current.next < units.count, current.next != current.start else { return [] }
        if quotes == 0 {
            return nestedLines(after: item, from: current.next).map { nested in
                (
                    nested, units.indentation(nested.start, nested.end).columns,
                    { movingIndent(nested, by: -$0, keepsTabs: $1) }
                )
            }
        }
        guard let own = quotedIndent(current, quotes: quotes) else { return [] }
        let least = own.columns > 0 ? 1 : contentWidth(of: item)
        var result: [LineUnderItem] = []
        var cursor = current
        while cursor.next < units.count, cursor.next != cursor.start {
            cursor = line(at: cursor.next)
            guard let indent = quotedIndent(cursor, quotes: quotes) else { break }
            if units.isBlank(indent.range.end, cursor.end) { continue }
            guard indent.columns >= least else { break }
            result.append(
                (
                    cursor, indent.columns,
                    { columns, keepsTabs in
                        // Spaces go from the front, so tabs after them stay; anything else is counted in columns.
                        let start = indent.range.location
                        let cut = NSRange(start, min(start + indent.lead + columns, indent.range.end))
                        if keepsTabs, cut.length == indent.lead + columns,
                            units[cut.location..<cut.end].allSatisfy({ $0 == Unit.space })
                        {
                            return Piece(range: NSRange(start + indent.lead, cut.end), text: "", caret: nil)
                        }
                        let spaces = String(repeating: " ", count: indent.lead + max(0, indent.columns - columns))
                        return Piece(range: indent.range, text: spaces, caret: nil)
                    }
                ))
        }
        return result
    }

    /// The whitespace after a line's first `quotes` quote markers and the one space each takes: its range, the columns
    /// it is wide, and the one column (`lead`) a tab there gives to the marker. Nil for a line with fewer markers.
    func quotedIndent(_ line: BlockScanner.Line, quotes: Int) -> (range: NSRange, columns: Int, lead: Int)? {
        var index = line.start
        var column = 0
        for _ in 0..<quotes {
            while index < line.end, units[index] == Unit.space { (index, column) = (index + 1, column + 1) }
            guard index < line.end, units[index] == Unit.greaterThan else { return nil }
            (index, column) = (index + 1, column + 1)
        }
        let start = index
        let from = column
        while index < line.end, Unit.isSpaceOrTab(units[index]) {
            column += units[index] == Unit.tab ? 4 - column % 4 : 1
            index += 1
        }
        guard index > start else { return (NSRange(start, start), 0, 0) }
        return (NSRange(start, index), column - from - 1, 1)
    }

    /// An empty item or quote line taken out of its block (design D3 isolation): the line becomes the caret's
    /// empty line, with a blank line above it and, when a line follows, a blank line below it.
    func endBlock(_ current: BlockScanner.Line, with others: [Piece] = []) -> BlockEdits.Edit {
        let above = previousLine(before: current.start).map { !isBlank($0) } ?? false
        let below = current.next < units.count && current.next != current.start && !isBlank(line(at: current.next))
        let lead = above ? lineEnding : ""
        let text = lead + (below ? lineEnding : "")
        let ended = Piece(range: NSRange(current.start, current.end), text: text, caret: (lead as NSString).length)
        return finish([ended] + others)
    }

    // MARK: Tab and Shift-Tab

    /// The nearest item above `line` with a smaller indent than it and than every block between them, with nothing at the
    /// line's start there but words that carry on an item.
    func parentItem(of line: BlockScanner.Line) -> ItemMarker? {
        guard let item = itemMarker(line) else { return nil }
        var bound = item.indentColumns
        var cursor = previousLine(before: line.start)
        while let current = cursor {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if let other = itemMarker(current), other.indentColumns < bound { return other }
                if columns == 0, !isLazyLine(current) { return nil }
                if startsBlock(current) { bound = min(bound, columns) }
            }
            cursor = previousLine(before: current.start)
        }
        return nil
    }

    /// The nearest earlier item at the same indent, of any list kind, or nil: another block at that indent comes between,
    /// with or without a blank line above it.
    func earlierSibling(of line: BlockScanner.Line) -> ItemMarker? {
        guard let item = itemMarker(line) else { return nil }
        var cursor = previousLine(before: line.start)
        while let current = cursor {
            if !isBlank(current) {
                let (columns, _) = units.indentation(current.start, current.end)
                if let other = itemMarker(current), !isThematicBreakLine(current) {
                    if other.indentColumns == item.indentColumns { return other }
                    if other.indentColumns < item.indentColumns { return nil }
                } else if columns <= item.indentColumns {
                    // Words that carry on the line above leave the list open; keep looking up.
                    let startsBlock = previousLine(before: current.start).map(isBlank) ?? true
                    if startsBlock || !isLazyLine(current) { return nil }
                }
            }
            cursor = previousLine(before: current.start)
        }
        return nil
    }

    /// The item that one at `columns` on the line at `start` comes after in the same item, or at the top level: read up
    /// past what is nested in it, blank lines and lazy words. Nil where that item or the top level holds none above, or
    /// words, code or another block come after its last one.
    func lastItem(at columns: Int, before start: Int) -> ItemMarker? {
        var last: ItemMarker?
        var bound: Int?
        var content = 0
        var cursor = previousLine(before: start)
        while let current = cursor {
            if !isBlank(current), !isLazyLine(current) {
                let own = units.indentation(current.start, current.end).columns
                if let item = itemMarker(current), !isThematicBreakLine(current),
                    contentWidth(of: item) <= bound ?? .max
                {
                    if contentWidth(of: item) <= columns {
                        content = contentWidth(of: item)
                        break
                    }
                    last = item
                }
                bound = min(bound ?? own, own)
                if bound == 0 { break }
            }
            cursor = previousLine(before: current.start)
        }
        // Four columns past the item's content, text that looks like an item is code.
        return last.flatMap { $0.indentColumns < content + 4 ? $0 : nil }
    }

    /// The numbers of the list that holds `item`, at its indent.
    func listNumbers(around item: ItemMarker) -> [Int] {
        // The scan reads a list that starts four columns deep under words as those words.
        guard let index = blockIndex(holding: item.line.start), blocks[index].range.location == item.line.start else {
            return [item].compactMap(\.number)
        }
        let list = siblings(ofItemAt: index)
        return (list.before + list.after).compactMap(\.number)
    }

    /// The items of the numbered list, if any, that comes next at `columns` below the block at `index`, with only blocks
    /// at `content` or past it between: a list with this `delimiter` above it is one with it.
    func list(at columns: Int, delimiter: UInt16?, below index: Int, past content: Int) -> [ItemMarker] {
        guard delimiter != nil else { return [] }
        for next in blocks.indices[(index + 1)...] {
            let start = line(at: blocks[next].range.location)
            let own = units.indentation(start.start, start.end).columns
            if own >= content { continue }
            guard own == columns, case .listItem = blocks[next].kind, let item = itemMarker(start),
                item.delimiter == delimiter
            else { return [] }
            return [item] + siblings(ofItemAt: next).after
        }
        return []
    }

    /// The number after `last` where the numbers `above`, which end with it, and `below` are one list, and the step to the
    /// one after that: none in a list that repeats one number. The first of the two with two items or more decides.
    static func numberAfter(_ last: Int, in above: [Int], with below: [Int]) -> (next: Int, step: Int) {
        let way = above.count > 1 ? above : below
        let number = above.isEmpty ? 1 : last
        return way.count > 1 && Set(way) == [number] ? (number, 0) : (last + 1, 1)
    }

    /// New numbers for `items`, a list that comes to follow the numbers `above`, which end with `last`: on from there,
    /// where it counted up by one or repeated one number.
    func joining(_ items: [ItemMarker], after last: Int, in above: [Int]) -> [Piece] {
        let numbers = items.compactMap(\.number)
        let step = numbers.count > 1 && numbers[0] == numbers[1] ? 0 : 1
        guard numbers.enumerated().allSatisfy({ $0.element == numbers[0] + step * $0.offset }) else { return [] }
        let new = Self.numberAfter(last, in: above, with: numbers)
        return items.enumerated().flatMap { renumbered($0.element, to: new.next + new.step * $0.offset) }
    }

    /// The number that goes on after `item` in its list, nil for a bullet.
    func numberAfter(_ item: ItemMarker) -> Int? {
        item.number.map { Self.nextNumber(in: listNumbers(around: item), last: $0) }
    }

    func indent(at caret: Int) -> BlockEdits.KeyResult {
        let current = line(at: lineStart(containing: caret))
        guard let item = itemMarker(current), quoteContainer(current) == nil else { return .notApplicable }
        guard let sibling = earlierSibling(of: current) else { return .refuse }
        // It goes beside the items already nested there, which sit further in than the sibling's content where tabs or four
        // spaces indent the list.
        let nested = lastItem(at: contentWidth(of: sibling), before: current.start)
        let delta = (nested?.indentColumns ?? contentWidth(of: sibling)) - item.indentColumns
        guard delta > 0 else { return .refuse }
        let moved = [current] + nestedLines(after: item, from: current.next)
        var numbers = blankUnderHTML(current, at: item.indentColumns + delta)
        var longer = 0
        // The item now nests under its sibling: a numbered item goes on from the last one nested there, or starts at 1;
        // the old list's later items close the gap.
        if let number = item.number, let range = item.numberRange, let index = blockIndex(holding: current.start) {
            let goesOn = nested.flatMap { $0.delimiter == item.delimiter ? numberAfter($0) : nil }
            let newNumber = goesOn ?? 1
            if newNumber != number { numbers.append(Piece(range: range, text: String(newNumber), caret: nil)) }
            longer = String(newNumber).count - range.length
            // The old list's later items, if they counted up from this one, close the gap it leaves.
            let list = siblings(ofItemAt: index)
            numbers += renumber(list, from: list.before.dropLast().last?.number ?? (number - 1))
        }
        // Two numbered lists it stood between are one now.
        if sibling.delimiter != item.delimiter, let last = sibling.number,
            let index = blockIndex(holding: current.start)
        {
            let next = list(
                at: item.indentColumns, delimiter: sibling.delimiter, below: index, past: contentWidth(of: item))
            numbers += joining(next, after: last, in: listNumbers(around: sibling))
        }
        return moving(moved, by: delta, longer: longer, with: numbers, caret: caret)
    }

    /// The blank line an item needs to stay one where it comes to sit at `column` right under raw HTML that moves by `shift`:
    /// in the same item, HTML goes on to the next blank line.
    func blankUnderHTML(_ line: BlockScanner.Line, at column: Int, by shift: Int = 0) -> [Piece] {
        guard let above = previousLine(before: line.start), let index = blockIndex(holding: above.start),
            itemMarker(line) != nil
        else { return [] }
        // The scan does not know raw HTML four columns in, nor a tag with words after it, so the parser says what it is.
        let first = self.line(at: blocks[index].range.location)
        var known: [Int: Int] = [:]
        guard units[units.indentation(first.start, first.end).firstNonSpace] == Unit.lessThan,
            enclosingColumn(of: marked(above), known: &known) + shift <= column,
            HaloMarkdown.verbatimBlocks(text).contains(where: {
                $0.isHTML && lineStart(containing: $0.range.location) <= above.start && above.start < $0.range.end
            })
        else { return [] }
        return [Piece(range: NSRange(location: line.start, length: 0), text: lineEnding, caret: nil)]
    }

    /// The key's edit: an item's lines `moved` by `delta` columns, those nested in it by `longer` more, which its new
    /// number adds, and each of the `later` lines that come to nest in it by its own shift, with the `numbers`. Where a
    /// tab sits in an indent, code and raw HTML must come out unchanged and one level from where they were, or the key
    /// beeps: their lines first take the spaces in front and keep their own tabs, and are counted in columns if that fails.
    func moving(
        _ moved: [BlockScanner.Line], by delta: Int, longer: Int, later: [(line: BlockScanner.Line, shift: Int)] = [],
        with numbers: [Piece], caret: Int
    ) -> BlockEdits.KeyResult {
        let lines = moved + later.map(\.line)
        func edit(keeping code: Set<Int>) -> BlockEdits.Edit {
            let indents =
                moved.enumerated().map { index, line in
                    movingIndent(line, by: index == 0 ? delta : delta + longer, keepsTabs: code.contains(line.start))
                } + later.map { movingIndent($0.line, by: $0.shift, keepsTabs: code.contains($0.line.start)) }
            return finish(merged(numbers + indents), mapping: NSRange(location: caret, length: 0))
        }
        guard lines.contains(where: hasTabbedPrefix) else { return .edit(edit(keeping: [])) }
        // An empty item is read with a word in it, before and after.
        let isEmpty = moved.first.flatMap(itemMarker).map { units.isBlank($0.contentStart, $0.line.end) } ?? false
        func verbatim(_ text: String, itemAt offset: Int) -> [HaloMarkdown.VerbatimBlock] {
            guard isEmpty else { return HaloMarkdown.verbatimBlocks(text) }
            let units = Array(text.utf16)
            let filled = Self.withWord(units, onLineAt: units.lineStart(containing: offset))
            let added = filled.utf16.count - units.count
            return HaloMarkdown.verbatimBlocks(filled).map { block in
                var block = block
                if block.range.location > offset { block.range.location -= added }
                return block
            }
        }
        let blocks = verbatim(text, itemAt: caret)
        let starts = lines.map(\.start)
        var code: Set<Int> = []
        let expected = blocks.map { block in
            let range = lineStart(containing: block.range.location)...block.range.end
            code.formUnion(starts.filter(range.contains))
            let isMoved = moved.contains { range.contains($0.start) }
            return (block.content, block.depth + (isMoved ? delta.signum() : 0))
        }
        for made in [edit(keeping: code), edit(keeping: [])] {
            let after = verbatim(made.change.text, itemAt: made.selection.location)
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
        // Its own lines go up to the first block that sits short of its words: that one is the parent's.
        let content = contentOnceTyped(item)
        let nestedInIt = nestedLines(after: item, from: current.next).prefix { line in
            units.indentation(line.start, line.end).columns >= content || !startsBlock(line)
        }
        let moved = [current] + nestedInIt
        let delta = parent.indentColumns - item.indentColumns
        var numbers: [Piece] = []
        var longer = 0
        if let number = item.number, let range = item.numberRange, let parentNumber = parent.number,
            parent.delimiter == item.delimiter, let parentIndex = blockIndex(holding: parent.line.start)
        {
            // The item follows its parent in the parent's list.
            let newNumber = numberAfter(parent) ?? parentNumber + 1
            if newNumber != number { numbers.append(Piece(range: range, text: String(newNumber), caret: nil)) }
            longer = String(newNumber).count - range.length
            numbers += renumber(siblings(ofItemAt: parentIndex), from: newNumber)
        } else if let number = item.number, let index = blockIndex(holding: current.start) {
            // It leads the numbered list that comes after its parent.
            let next = list(
                at: parent.indentColumns, delimiter: item.delimiter, below: index, past: contentWidth(of: parent))
            let own = listNumbers(around: item)
            numbers += joining(next, after: number, in: Set(own).count == 1 ? own : [number])
        }
        // The parent's later lines now follow the item, so they nest in it.
        var later: [(line: BlockScanner.Line, shift: Int)] = []
        if let last = moved.last, let next = nextLine(after: last, at: contentWidth(of: parent)) {
            let nested = lastItem(at: content, before: next.start)
            let under = linesComingUnder(item, of: parent, from: next, after: nested, by: delta + longer)
            later = under.moved
            numbers += numberingLaterItems(under.items, from: next, under: item, after: nested)
            let shift = later.first.map { $0.line.start == next.start ? $0.shift : 0 } ?? 0
            let column = units.indentation(next.start, next.end).columns + shift
            numbers += blankUnderHTML(next, at: column, by: delta + longer)
        }
        return moving(moved, by: delta, longer: longer, later: later, with: numbers, caret: caret)
    }

    /// The lines from `next` on that were nested in `parent` and come to nest in `item`, which goes `by` columns and whose
    /// last nested item is `nested`: those that move, with their shifts, and the items of the list they start with. An
    /// item goes beside the nested one. Any other line right in the parent stays at its column where it nests right in the
    /// item there, and else goes beside the item before it, or to the item's content. The lines nested in it go along.
    func linesComingUnder(
        _ item: ItemMarker, of parent: ItemMarker, from next: BlockScanner.Line, after nested: ItemMarker?, by: Int
    ) -> (moved: [(line: BlockScanner.Line, shift: Int)], items: [ItemMarker]) {
        let content = contentOnceTyped(item) + by
        var last = nested.map { (column: $0.indentColumns + by, content: contentWidth(of: $0) + by) }
        var moved: [(line: BlockScanner.Line, shift: Int)] = []
        var items: [ItemMarker] = []
        var isFirstList = true
        var shift = 0
        // The column the lines nested in the last item right in the parent sit at.
        var inner = Int.max
        for line in nestedLines(past: contentWidth(of: parent) - 1, from: next.start) {
            let columns = units.indentation(line.start, line.end).columns
            if columns < inner, line.start == next.start || !isInsideOpenRun(line.start) {
                let own = isThematicBreakLine(line) ? nil : itemMarker(line)
                // Four columns past the item's content, words and items would be code.
                let isCode = own == nil && columns >= contentWidth(of: parent) + 4
                let end = min(last?.content ?? .max, isCode ? .max : content + 4)
                let goesBeside = line.start == next.start && own != nil && last != nil
                if goesBeside || columns + shift < content || columns + shift >= end {
                    shift = (last?.column ?? content) - columns
                }
                last = own.map { (columns + shift, contentWidth(of: $0) + shift) }
                inner = own.map(contentWidth) ?? .max
                if let own, isFirstList,
                    items.first.map({ $0.bullet == own.bullet && $0.delimiter == own.delimiter }) ?? true
                {
                    items.append(own)
                } else {
                    isFirstList = false
                }
            }
            if shift != 0 { moved.append((line, shift)) }
        }
        return (moved, items)
    }

    /// The next line with words after `line`, words that only carry on the item left out, where it sits at `column` or
    /// past it.
    func nextLine(after line: BlockScanner.Line, at column: Int) -> BlockScanner.Line? {
        var cursor = line
        while cursor.next > cursor.start, let next = nextNonBlankLine(from: cursor.next) {
            if units.indentation(next.start, next.end).columns >= column { return next }
            guard isLazyLine(next) else { return nil }
            cursor = next
        }
        return nil
    }

    /// New numbers for the list of `items` that starts at `next` and comes to nest in `item`: on from `nested`, the item's
    /// own last nested one, or from one, because a list that starts at another number would be read as words of the item
    /// (design D3). Another list than the item's own changes only where it would be or where it goes on from `nested`, and a
    /// list that repeats 1 not at all.
    func numberingLaterItems(
        _ items: [ItemMarker], from next: BlockScanner.Line, under item: ItemMarker, after nested: ItemMarker?
    ) -> [Piece] {
        guard let first = items.first, let delimiter = first.delimiter else { return [] }
        let isOwn = delimiter == item.delimiter
        let joins = nested?.delimiter == delimiter
        guard isOwn || joins || previousLine(before: next.start).map(isBlank) == false else { return [] }
        var numbers = (isOwn ? [item] + items : items).compactMap(\.number)
        let repeatsOne = numbers.count > 1 && Set(numbers) == [1]
        guard let nested, nested.delimiter == delimiter, let last = nested.number else {
            return repeatsOne ? [] : items.enumerated().flatMap { renumbered($0.element, to: 1 + $0.offset) }
        }
        numbers = listNumbers(around: nested) + (repeatsOne ? numbers : [])
        let start = Self.nextNumber(in: numbers, last: last)
        return items.enumerated().flatMap { renumbered($0.element, to: start == last ? last : start + $0.offset) }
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
                    pieces += renumbered(item, to: value)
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
