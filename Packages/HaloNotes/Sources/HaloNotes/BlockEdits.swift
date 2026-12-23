import Foundation

/// Pure block edits for adding and changing components without Markdown (add-notes-live-editing D2 to D4).
/// Every function returns the edit as small replacements of the original text, so the words a person did not
/// touch keep their bytes and their provenance, and a caret or selection in the new text. Nothing here reads
/// more than one `BlockScanner.scanAll` pass of the note, except the narrow local checks named where they run.
public enum BlockEdits {
    /// A component a surface inserts (design D2's table).
    public enum Component: Sendable, Equatable {
        /// An empty paragraph line, or one holding `text` (an inline item placed on a line of its own).
        case bodyText(String)
        case heading(Int)
        case bulletedList
        case numberedList
        case checklist
        case quote
        /// `> [!type]` then `> `.
        case callout(type: String)
        /// A fence with `language` as its info string (empty for plain text).
        case codeBlock(language: String)
        /// A GFM table with `columns` header cells and `rows` body rows.
        case table(columns: Int, rows: Int)
        case divider
        /// An embed alone on its line, such as `![[chart.png]]`: a unit, like a divider.
        case embed(String)

        /// Whether a line is left after the component for the caret (a unit has no caret position).
        var isUnit: Bool {
            switch self {
            case .divider, .embed: true
            default: false
            }
        }

        /// Whether the component needs a blank line and an empty last line after it at the note's end.
        var needsLineAfterAtEnd: Bool {
            switch self {
            case .codeBlock, .table, .quote, .callout: true
            default: false
            }
        }

        var listKind: ListKind? {
            switch self {
            case .bulletedList: .bullet
            case .numberedList: .numbered
            case .checklist: .checklist
            default: nil
            }
        }
    }

    enum ListKind {
        case bullet, numbered, checklist
    }

    /// An edit to make with one `replace`: the change against the original text and the selection after it.
    public struct Edit: Sendable, Equatable {
        public var change: TextChange
        /// The selection in `change.text`.
        public var selection: NSRange

        /// The replacements against the original text, as `HaloTextView.replace` takes them.
        public var replacements: [(range: NSRange, text: String)] {
            let new = change.text as NSString
            return change.replacements.map { ($0.original, new.substring(with: $0.updated)) }
        }

        /// The text once a word is typed over the selection. An empty block reads differently until it holds one: two
        /// halves of a split list are still one loose list, and a blank line under an empty item ends it.
        var typed: String { (change.text as NSString).replacingCharacters(in: selection, with: "x") }
    }

    /// Where a selection sits, for "Where a block can go" (design D2): the strictest region any touched line is in.
    public enum Region: Sendable, Equatable {
        case body
        case frontMatter
        case codeBlock
        case table
    }

    // MARK: Inserting

    /// A block component from a caret surface (the Insert menu, the context menu, the plus picker): after the
    /// placement block of the last line the selection touches, or in place of that line when it is an empty
    /// block the caret rule takes (design D2). The selected text is kept and the selection collapses to the
    /// component's caret.
    public static func insert(_ component: Component, in text: String, selection: NSRange) -> Edit {
        let document = Document(text)
        let line = document.caretLine(for: selection)
        return document.insert(component, atLine: line)
    }

    /// A block component from "/" (design D2): decided on the note with the `/query` characters removed, at the
    /// query's start. The query's line is taken when removing the query leaves an empty block the caret rule
    /// takes; otherwise only the query's characters are removed. A list marker left directly under a paragraph
    /// line gains the blank line above it that keeps it a list item, in the same edit.
    public static func insert(_ component: Component, in text: String, replacingQuery query: NSRange) -> Edit {
        let removed = (text as NSString).replacingCharacters(in: query, with: "")
        let blank = Document(removed).blankLineAboveMarker(at: query.location)
        var working = removed
        var caret = query.location
        if let blank {
            working = (removed as NSString).replacingCharacters(
                in: NSRange(location: blank.at, length: 0), with: blank.text)
            caret += (blank.text as NSString).length
        }
        let document = Document(working)
        let placed = document.insert(component, atLine: document.lineStart(containing: caret))
        return compose(original: text, query: query, blank: blank, placed: placed)
    }

    /// The region of the selection's lines (design D2 "Where a block can go").
    public static func region(in text: String, selection: NSRange) -> Region {
        Document(text).region(of: selection)
    }

    /// Whether `selection` touches a fenced code block, its blank lines included: Format › Code Block there makes
    /// the code body text again rather than ask for a language (design D3).
    public static func touchesFencedCode(in text: String, selection: NSRange) -> Bool {
        let document = Document(text)
        return document.touchedLines(selection).contains { line in
            guard let index = document.blockIndex(holding: line.start) else { return false }
            if case .codeBlock(fenced: true) = document.blocks[index].kind { return true }
            return false
        }
    }

    /// The block the "+" stands beside for the line at `offset` (design D2): the scanned block that holds the
    /// line, a paragraph's lines between two boundaries of the caret rule, or the line itself when it is blank.
    public static func plusBlock(in text: String, at offset: Int) -> NSRange {
        Document(text).plusBlock(atLine: Document(text).lineStart(containing: offset))
    }

    /// Whether `language` can be a fence's info string word (design D2): letters, digits, `+`, `#`, `-`, `.`.
    public static func isValidCodeLanguage(_ language: String) -> Bool {
        !language.isEmpty
            && language.unicodeScalars.allSatisfy {
                ($0.properties.isAlphabetic || $0.properties.numericType != nil) && $0.isASCII
                    || "+#-.".unicodeScalars.contains($0)
            }
    }

    /// `text` as words in one table cell (design D2, D9): each line break (CRLF, LF, CR, U+2028, U+2029) becomes one
    /// space, so the row stays one line, and each `|` is written as `\|`, so the row keeps its cells.
    public static func tableCellText(_ text: String) -> String {
        var joined = ""
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n" where previousWasCR: break
            case "\n", "\r", "\u{2028}", "\u{2029}": joined.append(" ")
            default: joined.unicodeScalars.append(scalar)
            }
            previousWasCR = scalar == "\r"
        }
        return escapingPipes(joined)
    }

    /// `text` with each `|` written as `\|`, for an inline item in a table row (design D2, D9).
    public static func escapingPipes(_ text: String) -> String {
        var result = ""
        var backslashes = 0
        for character in text {
            if character == "|", backslashes % 2 == 0 { result.append("\\") }
            backslashes = character == "\\" ? backslashes + 1 : 0
            result.append(character)
        }
        return result
    }

    // MARK: Composing the "/" stages

    /// The "/" edit against the original text: the query removed at `query`, an optional blank line inserted at
    /// `blank.at` (a line start at or before the query), then `placed`, made on the text those two gave. A placed
    /// replacement that touches a stage's text takes it in; the others stay separate small replacements.
    static func compose(original: String, query: NSRange, blank: (at: Int, text: String)?, placed: Edit) -> Edit {
        let source = original as NSString
        let blankText = (blank?.text ?? "") as NSString
        let blankAt = blank?.at ?? -1
        let blankEnd = blankAt + blankText.length
        let queryAt = query.location + blankText.length
        // A working-text position mapped to the original, with the stage text kept beside a replacement.
        func start(_ position: Int) -> (Int, String) {
            if blank != nil, position >= blankAt, position <= blankEnd {
                return (blankAt, blankText.substring(to: position - blankAt))
            }
            let removed = position > blankEnd && blank != nil ? position - blankText.length : position
            return (removed, "")
        }
        func end(_ position: Int) -> (Int, String) {
            if blank != nil, position >= blankAt, position <= blankEnd {
                return (blankAt, blankText.substring(from: position - blankAt))
            }
            let removed = position > blankEnd && blank != nil ? position - blankText.length : position
            return (removed >= query.location ? removed + query.length : removed, "")
        }
        func restored(_ removed: Int) -> Int { removed > query.location ? removed + query.length : removed }
        let new = placed.change.text as NSString
        var edits: [(range: NSRange, replacement: String)] = []
        var takesBlank = false
        var takesQuery = false
        for replacement in placed.change.replacements {
            let workingStart = replacement.original.location
            let workingEnd = replacement.original.end
            var (from, prefix) = start(workingStart)
            if prefix.isEmpty, !(blank != nil && workingStart >= blankAt && workingStart <= blankEnd) {
                from = restored(from)
            }
            let (to, suffix) = end(workingEnd)
            if blank != nil, workingStart <= blankEnd, workingEnd >= blankAt { takesBlank = true }
            if workingStart <= queryAt, workingEnd >= queryAt { takesQuery = true }
            let text = prefix + new.substring(with: replacement.updated) + suffix
            edits.append((NSRange(location: from, length: max(0, to - from)), text))
        }
        if !takesQuery { edits.append((query, "")) }
        if let blank, !takesBlank { edits.append((NSRange(location: blank.at, length: 0), blank.text)) }
        edits.sort { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }
        // Touching edits become one replacement, so their order is never left to chance.
        var merged: [(range: NSRange, replacement: String)] = []
        for edit in edits {
            if var last = merged.last, edit.range.location <= last.range.end {
                let gap = source.substring(
                    with: NSRange(location: last.range.end, length: max(0, edit.range.location - last.range.end)))
                last.replacement += gap + edit.replacement
                last.range = NSRange(
                    location: last.range.location, length: max(last.range.end, edit.range.end) - last.range.location)
                merged[merged.count - 1] = last
            } else {
                merged.append(edit)
            }
        }
        var change = TextChange.applying(merged, to: original)
        if change.text != placed.change.text {
            assertionFailure("staged slash edits did not compose")
            let whole = TextChange.difference(from: original, to: placed.change.text)
            change = TextChange.applying(whole.map { [($0.range, $0.replacement)] } ?? [], to: original)
        }
        return Edit(change: change, selection: placed.selection)
    }
}

// MARK: - The note as lines and scanned blocks

extension BlockEdits {
    typealias Line = BlockScanner.Line

    /// One `scanAll` pass of the note and the boundaries of the caret rule (design D2).
    struct Document {
        let text: String
        let units: [UInt16]
        let lineEnding: String
        let blocks: [BlockScanner.ScannedBlock]
        /// Line starts where a block written with a blank line on each side changes no other line's reading,
        /// in order. The note's end is a boundary too and is not listed.
        let boundaries: [Int]

        /// `caret`: where Turn Into reads `- ` right under words as an empty item (`splittingUnderline`).
        init(_ text: String, caret: Int? = nil) {
            self.text = text
            let units = Array(text.utf16)
            self.units = units
            lineEnding = units.lineEnding
            var blocks = Self.joiningRawHTML(units, Self.joiningFences(units, BlockScanner.scanAll(units)))
            if let caret { blocks = Self.splittingUnderline(units, blocks, at: caret) }
            self.blocks = blocks
            boundaries = Self.boundaries(units, blocks)
        }

        /// The scan reads a fenced code block with a blank line in it as one block per run of lines; every edit here
        /// treats the whole fence, blank lines included, as one block. A fence that never closes runs to the note's
        /// end, its empty last lines included.
        static func joiningFences(
            _ units: [UInt16], _ scanned: [BlockScanner.ScannedBlock]
        ) -> [BlockScanner.ScannedBlock] {
            var result: [BlockScanner.ScannedBlock] = []
            result.reserveCapacity(scanned.count)
            for block in scanned {
                if case .codeBlock(fenced: true) = block.kind, block.entryState.fence != nil,
                    let previous = result.last,
                    case .codeBlock(fenced: true) = previous.kind
                {
                    result[result.count - 1].range = NSRange(previous.range.location, block.range.end)
                    result[result.count - 1].next = block.next
                    result[result.count - 1].endState = block.endState
                } else {
                    result.append(block)
                }
            }
            if let last = result.last, case .codeBlock(fenced: true) = last.kind, last.endState.fence != nil {
                result[result.count - 1].range = NSRange(last.range.location, units.count)
            }
            return result
        }

        /// `- ` right under words is a heading's underline until it holds a word. With `caret` on it, it is the empty item
        /// the person just typed, as the list keys read it, so the heading becomes the words and that item.
        static func splittingUnderline(
            _ units: [UInt16], _ blocks: [BlockScanner.ScannedBlock], at caret: Int
        ) -> [BlockScanner.ScannedBlock] {
            let line = BlockScanner.line(units, at: units.lineStart(containing: min(max(0, caret), units.count)))
            let first = units.indentation(line.start, line.end).firstNonSpace
            guard first + 1 < line.end, units[first] == Unit.hyphen, units.isBlank(first + 1, line.end),
                let index = blocks.firstIndex(where: {
                    $0.range.location < line.start && line.start <= $0.range.end
                }), case .heading = blocks[index].kind
            else { return blocks }
            var result = blocks
            var words = blocks[index]
            words.kind = .paragraph
            words.range = NSRange(
                words.range.location, units.lineEnd(from: units.lineStart(containing: line.start - 1)))
            words.next = line.start
            result[index].kind = .listItem(ordered: false)
            result[index].range = NSRange(line.start, line.end)
            result.insert(words, at: index)
            return result
        }

        // MARK: Boundaries

        static func boundaries(_ units: [UInt16], _ blocks: [BlockScanner.ScannedBlock]) -> [Int] {
            var result: [Int] = []
            var runKind: BlockKind?
            for block in blocks {
                let first = block.range.location
                var boundary = true
                if block.entryState.inFrontMatter || block.entryState.fence != nil {
                    boundary = false
                } else if block.entryState.inTable, block.kind == .tableRow {
                    boundary = false
                } else if let runKind, isContainerRun(runKind), first < units.count, Unit.isSpaceOrTab(units[first]) {
                    boundary = false
                }
                guard boundary else { continue }
                result.append(first)
                runKind = block.kind
                if block.kind == .paragraph { result.append(contentsOf: paragraphCuts(units, block)) }
            }
            return result
        }

        static func isContainerRun(_ kind: BlockKind) -> Bool {
            switch kind {
            case .listItem, .footnoteDefinition, .codeBlock(fenced: false): true
            default: false
            }
        }

        /// The lines of a top-level paragraph that start a placement block of their own: a line typed with
        /// Return that begins with a letter, reads as text after a blank line, follows no `\` hard break, and
        /// is crossed by no inline token, in a paragraph without a block ID.
        static func paragraphCuts(_ units: [UInt16], _ block: BlockScanner.ScannedBlock) -> [Int] {
            var line = BlockScanner.line(units, at: block.range.location)
            guard line.next < block.range.end else { return [] }
            let tokens = BlockScanner.tokens(of: block, in: units)
            guard !tokens.contains(where: { $0.kind == .blockID }) else { return [] }
            var cuts: [Int] = []
            while line.next <= block.range.end, line.next < units.count {
                let next = BlockScanner.line(units, at: line.next)
                if beginsWithLetter(units, next),
                    BlockScanner.classify(units, next, state: .initial, atDocumentStart: false) == .text,
                    !(line.end > line.start && units[line.end - 1] == Unit.backslash),
                    !tokens.contains(where: { $0.range.location < next.start && $0.range.end > line.end })
                {
                    cuts.append(next.start)
                }
                line = next
            }
            return cuts
        }

        /// Whether the line's first grapheme is a letter (`Character.isLetter`, decoded whole).
        static func beginsWithLetter(_ units: [UInt16], _ line: Line) -> Bool {
            guard line.start < line.end else { return false }
            let prefix = units.string(NSRange(line.start, min(line.end, line.start + 32)))
            return prefix.first?.isLetter ?? false
        }

        // MARK: Lines

        func line(at start: Int) -> Line { BlockScanner.line(units, at: start) }

        func lineStart(containing offset: Int) -> Int { units.lineStart(containing: min(max(0, offset), units.count)) }

        func isBlank(_ line: Line) -> Bool { units.isBlank(line.start, line.end) }

        /// The line before the one starting at `start`, or nil for the first line.
        func previousLine(before start: Int) -> Line? {
            guard start > 0 else { return nil }
            var end = start - 1
            if units[end] == Unit.newline, end > 0, units[end - 1] == Unit.carriageReturn { end -= 1 }
            return line(at: units.lineStart(containing: end))
        }

        /// The line a block component is placed from: the selection's end, or the line before when a non-empty
        /// selection ends exactly at a line start (design D2).
        func caretLine(for selection: NSRange) -> Int {
            let end = min(selection.location + selection.length, units.count)
            let start = lineStart(containing: end)
            if selection.length > 0, end == start, end > selection.location, let previous = previousLine(before: start)
            {
                return previous.start
            }
            return start
        }

        /// The first line start of every line `selection` touches, in order.
        func touchedLines(_ selection: NSRange) -> [Line] {
            var result: [Line] = []
            var current = line(at: lineStart(containing: selection.location))
            let last = caretLine(for: selection)
            while true {
                result.append(current)
                if current.start >= last || current.next >= units.count || current.next == current.start { break }
                current = line(at: current.next)
            }
            return result
        }

        // MARK: Blocks

        /// The index of the scanned block whose lines hold the line starting at `start`.
        func blockIndex(holding start: Int) -> Int? {
            var low = 0
            var high = blocks.count - 1
            var found: Int?
            while low <= high {
                let middle = (low + high) / 2
                if blocks[middle].range.location <= start {
                    found = middle
                    low = middle + 1
                } else {
                    high = middle - 1
                }
            }
            guard let found, start <= blocks[found].range.end else { return nil }
            return found
        }

        /// The first scanned block that starts after `offset`.
        func blockIndex(after offset: Int) -> Int? {
            var low = 0
            var high = blocks.count - 1
            var found: Int?
            while low <= high {
                let middle = (low + high) / 2
                if blocks[middle].range.location > offset {
                    found = middle
                    high = middle - 1
                } else {
                    low = middle + 1
                }
            }
            return found
        }

        /// Whether front matter or a fence is open at the line starting at `start`.
        func isInsideOpenRun(_ start: Int) -> Bool {
            if let index = blockIndex(holding: start) {
                let state = blocks[index].entryState
                if state.inFrontMatter || state.fence != nil { return true }
                if case .codeBlock(fenced: true) = blocks[index].kind { return true }
                return blocks[index].kind == .frontMatter
            }
            if let next = blockIndex(after: start) {
                let state = blocks[next].entryState
                return state.inFrontMatter || state.fence != nil
            }
            return blocks.last.map { $0.endState.fence != nil || $0.endState.inFrontMatter } ?? false
        }

        func isBoundary(_ start: Int) -> Bool {
            var low = 0
            var high = boundaries.count - 1
            while low <= high {
                let middle = (low + high) / 2
                if boundaries[middle] == start { return true }
                if boundaries[middle] < start { low = middle + 1 } else { high = middle - 1 }
            }
            return false
        }

        /// The last boundary at or before `start`, and the first after it (nil: the note's end).
        func placementRange(holding start: Int) -> (start: Int, end: Int?) {
            var low = 0
            var high = boundaries.count - 1
            var at: Int?
            while low <= high {
                let middle = (low + high) / 2
                if boundaries[middle] <= start {
                    at = middle
                    low = middle + 1
                } else {
                    high = middle - 1
                }
            }
            let begin = at.map { boundaries[$0] } ?? 0
            let nextIndex = (at ?? -1) + 1
            return (begin, nextIndex < boundaries.count ? boundaries[nextIndex] : nil)
        }

        /// The content end of the last non-blank line before `boundary` (or the note's end).
        func lastContentEnd(before boundary: Int?) -> Int {
            var start = boundary ?? units.count
            if boundary == nil {
                let last = line(at: lineStart(containing: units.count))
                if !isBlank(last) { return last.end }
                start = last.start
            }
            while let previous = previousLine(before: start) {
                if !isBlank(previous) { return previous.end }
                start = previous.start
            }
            return 0
        }

        /// The next non-blank line's start at or after `offset`, or nil at the note's end.
        func nextNonBlankLine(from offset: Int) -> Line? {
            guard offset < units.count else { return nil }
            var current = line(at: lineStart(containing: offset))
            while true {
                if !isBlank(current) { return current }
                if current.next >= units.count || current.next == current.start { return nil }
                current = line(at: current.next)
            }
        }

        /// Whether the line is an empty block the caret rule takes (design D2): blank, or a whole scanned list
        /// item, quote or heading holding only its marker; no front matter or fence open at it; and the next
        /// non-blank line below starts a placement block, or there is none.
        func isTakeable(_ line: Line) -> Bool {
            if isBlank(line) {
                guard !isInsideOpenRun(line.start) else { return false }
            } else {
                guard let index = blockIndex(holding: line.start), blocks[index].range.location == line.start,
                    blocks[index].range.end == line.end, !isInsideOpenRun(line.start),
                    isMarkerOnly(line, kind: blocks[index].kind)
                else { return false }
            }
            guard let next = nextNonBlankLine(from: line.next), line.next < units.count, line.next != line.start
            else { return true }
            return isBoundary(next.start)
        }

        func isMarkerOnly(_ line: Line, kind: BlockKind) -> Bool {
            let (_, first) = units.indentation(line.start, line.end)
            switch kind {
            case .listItem:
                guard var end = BlockScanner.listMarkerEnd(units, first, line.end) else { return false }
                while end < line.end, Unit.isSpaceOrTab(units[end]) { end += 1 }
                if end + 2 < line.end + 0, units[end] == Unit.openBracket, units[end + 2] == Unit.closeBracket {
                    end += 3
                } else if end + 3 == line.end, units[end] == Unit.openBracket, units[end + 2] == Unit.closeBracket {
                    end += 3
                }
                return units.isBlank(min(end, line.end), line.end)
            case .blockQuote:
                return first < line.end && units[first] == Unit.greaterThan && units.isBlank(first + 1, line.end)
            case .heading:
                guard let level = BlockScanner.atxLevel(units, first, line.end) else { return false }
                return units.isBlank(first + level, line.end)
            default:
                return false
            }
        }

        // MARK: The "+" block and regions

        func plusBlock(atLine start: Int) -> NSRange {
            let current = line(at: start)
            // A blank line inside a block (a fence, the properties) belongs to it; any other blank line is its own row.
            guard let index = blockIndex(holding: start) else { return NSRange(current.start, current.end) }
            let block = blocks[index]
            guard block.kind == .paragraph else { return block.range }
            let placement = placementRange(holding: start)
            let begin = max(placement.start, block.range.location)
            let end = min(lastContentEnd(before: placement.end), block.range.end)
            return NSRange(begin, max(begin, end))
        }

        func region(of selection: NSRange) -> Region {
            var result = Region.body
            for current in touchedLines(selection) {
                switch lineRegion(current) {
                case .table: return .table
                case .codeBlock: result = .codeBlock
                case .frontMatter where result == .body: result = .frontMatter
                default: break
                }
            }
            return result
        }

        func lineRegion(_ line: Line) -> Region {
            if let index = blockIndex(holding: line.start) {
                switch blocks[index].kind {
                case .frontMatter: return .frontMatter
                case .codeBlock: return .codeBlock
                case .tableRow: return .table
                default: break
                }
                // A fence's lines, blank ones included, are one block (`joiningFences`), as the properties are.
                return .body
            }
            // A blank line inside front matter; one inside a fence belongs to the fence's block.
            if let next = blockIndex(after: line.start) {
                return blocks[next].entryState.inFrontMatter ? .frontMatter : .body
            }
            if let last = blocks.last, last.endState.fence != nil { return .codeBlock }
            return .body
        }

        // MARK: The marker left by a slash query

        /// When the line at `caret` holds only a list marker that Markdown reads as part of the paragraph line
        /// directly above it, the blank line to add above the marker (carrying a quote's `>` prefix), else nil.
        func blankLineAboveMarker(at caret: Int) -> (at: Int, text: String)? {
            let current = line(at: lineStart(containing: caret))
            guard let above = previousLine(before: current.start), !isBlank(above) else { return nil }
            // The container prefix: quote markers and spaces before the list marker.
            var index = current.start
            while index < current.end, Unit.isSpaceOrTab(units[index]) || units[index] == Unit.greaterThan {
                index += 1
            }
            guard let markerEnd = BlockScanner.listMarkerEnd(units, index, current.end),
                units.isBlank(markerEnd, current.end)
            else { return nil }
            // Read the lines from the top of the caret's placement block through the marker line with the full
            // parse: the marker is absorbed when no list item starts at it.
            let begin = placementRange(holding: above.start).start
            let snippet = units.string(NSRange(begin, current.end))
            let document = HaloMarkdown.parse(snippet)
            let markerOffset = index - begin
            let startsItem = document.blocks.contains {
                if case .listItem = $0.kind { return $0.range.location == markerOffset }
                return false
            }
            guard !startsItem else { return nil }
            var prefix = units.string(NSRange(current.start, index))
            while let last = prefix.last, last == " " || last == "\t" { prefix.removeLast() }
            return (current.start, prefix + lineEnding)
        }
    }
}

// MARK: - Placing a component

extension BlockEdits.Document {
    typealias Component = BlockEdits.Component
    typealias Edit = BlockEdits.Edit

    /// A replacement against this document's text, with an optional caret offset inside its new text.
    struct Piece {
        var range: NSRange
        var text: String
        var caret: Int?
        /// Written after the words of a line, so a caret at their end stays with them.
        var trails = false
    }

    /// The Markdown of a component and the caret inside it. A unit's text holds only the unit.
    func markup(_ component: Component, listMarker: String? = nil) -> (text: String, caret: Int) {
        let newline = lineEnding
        func at(_ text: String) -> (String, Int) { (text, (text as NSString).length) }
        switch component {
        case .bodyText(let text): return at(text)
        case .heading(let level): return at(String(repeating: "#", count: min(6, max(1, level))) + " ")
        case .bulletedList: return at(listMarker ?? "- ")
        case .numberedList: return at(listMarker ?? "1. ")
        case .checklist: return at((listMarker ?? "- ") + "[ ] ")
        case .quote: return at("> ")
        case .callout(let type): return at("> [!\(type)]" + newline + "> ")
        case .codeBlock(let language):
            let head = "```" + language + newline
            return (head + newline + "```", (head as NSString).length)
        case .table(let columns, let rows):
            let count = max(1, columns)
            let header = "|" + (1...count).map { " Column \($0) |" }.joined()
            let delimiter = "|" + String(repeating: " --- |", count: count)
            let row = "|" + String(repeating: "  |", count: count)
            let lines = [header, delimiter] + Array(repeating: row, count: max(1, rows))
            let before = (header + newline + delimiter + newline) as NSString
            return (lines.joined(separator: newline), before.length + 2)
        case .divider: return at("---")
        case .embed(let embed): return at(embed)
        }
    }

    // MARK: Insert

    func insert(_ component: Component, atLine start: Int) -> Edit {
        let caretLine = line(at: start)
        var pieces: [Piece]
        if isTakeable(caretLine) {
            pieces = take(component, caretLine)
        } else {
            var anchor = start
            if isBlank(caretLine) {
                if let below = blockIndex(after: start), below > 0 {
                    anchor = lineStart(containing: blocks[below - 1].range.end)
                } else if let last = blocks.last, last.range.location < start {
                    anchor = lineStart(containing: last.range.end)
                }
            }
            pieces = after(component, placement: placementRange(holding: anchor))
        }
        pieces = guardFrontMatter(pieces, component: component)
        return finish(pieces)
    }

    /// Turns pieces into the edit, with the caret mapped into the new text.
    func finish(_ pieces: [Piece]) -> Edit {
        let sorted = pieces.sorted { $0.range.location < $1.range.location }
        var delta = 0
        var caret = 0
        for piece in sorted {
            if let offset = piece.caret { caret = piece.range.location + delta + offset }
            delta += (piece.text as NSString).length - piece.range.length
        }
        let change = TextChange.applying(sorted.map { ($0.range, $0.text) }, to: text)
        return Edit(change: change, selection: NSRange(location: caret, length: 0))
    }

    /// Line breaks between `offset` and the next non-blank line (or the note's end), and that line's start.
    func gap(after offset: Int) -> (breaks: Int, next: Int?) {
        var index = offset
        var breaks = 0
        var lineStart = offset
        while index < units.count {
            let unit = units[index]
            if unit == Unit.carriageReturn, index + 1 < units.count, units[index + 1] == Unit.newline {
                breaks += 1
                index += 2
                lineStart = index
            } else if Unit.isLineEnd(unit) {
                breaks += 1
                index += 1
                lineStart = index
            } else if Unit.isSpaceOrTab(unit) {
                index += 1
            } else {
                return (breaks, lineStart)
            }
        }
        return (breaks, nil)
    }

    func breaks(_ count: Int) -> String { String(repeating: lineEnding, count: max(0, count)) }

    // MARK: After a placement block

    func after(_ component: Component, placement: (start: Int, end: Int?)) -> [Piece] {
        let end = lastContentEnd(before: placement.end)
        if let list = sameKindList(component, placementStart: placement.start, end: end) {
            let (marker, caret) = markup(component, listMarker: list.marker)
            var pieces = [
                Piece(
                    range: NSRange(location: end, length: 0), text: lineEnding + list.indent + marker,
                    caret: (lineEnding as NSString).length + (list.indent as NSString).length + caret)
            ]
            pieces += renumber(list.list, from: list.number)
            return pieces
        }
        let (content, caret) = markup(component)
        let newline = (lineEnding as NSString).length
        if placement.end == nil {
            // The note's end: close a fence left open, then the component after the trailing blank lines.
            var lead = ""
            var breaksAfter = gap(after: end).breaks
            if let close = openFenceClose() {
                // On a line of its own after the last line, an empty last line included, so every line the
                // code shows stays inside it.
                lead = lineEnding + close
                breaksAfter = 0
            }
            lead += breaks(2 - breaksAfter)
            let leadLength = (lead as NSString).length
            if component.isUnit || isBody(component) {
                let unitBreak = component.isUnit ? breaks(2) : ""
                let body = component.isUnit ? "" : content
                let text = lead + (component.isUnit ? content : "") + unitBreak + body
                return [
                    Piece(
                        range: NSRange(location: units.count, length: 0), text: text,
                        caret: (text as NSString).length)
                ]
            }
            let trailing = component.needsLineAfterAtEnd ? breaks(2) : ""
            return [
                Piece(
                    range: NSRange(location: units.count, length: 0), text: lead + content + trailing,
                    caret: leadLength + caret)
            ]
        }
        let existing = gap(after: end).breaks
        let lead = breaks(2)
        if component.isUnit {
            let text = lead + content + breaks(2)
            let caretAt = (text as NSString).length
            return [
                Piece(
                    range: NSRange(location: end, length: 0), text: text + breaks(2 - existing),
                    caret: caretAt)
            ]
        }
        let text = lead + content
        return [
            Piece(
                range: NSRange(location: end, length: 0), text: text + breaks(2 - existing),
                caret: 2 * newline + caret)
        ] + numbersBelow(component, at: placement.end)
    }

    /// New numbers for the list at `start`, below a new numbered item with a blank line between them, which leaves them one
    /// list to a reader. The new item goes on from `last`, or is 1.
    func numbersBelow(_ component: Component, at start: Int?, after last: ItemMarker? = nil) -> [Piece] {
        guard component == .numberedList, let start, let index = blockIndex(holding: start),
            case .listItem = blocks[index].kind, let first = itemMarker(line(at: start)), first.indentColumns == 0,
            first.delimiter == last?.delimiter ?? Unit.period
        else { return [] }
        return joining(
            [first] + siblings(ofItemAt: index).after, after: last.flatMap(numberAfter) ?? 1,
            in: last.map(listNumbers) ?? [])
    }

    func isBody(_ component: Component) -> Bool {
        if case .bodyText = component { return true }
        return false
    }

    /// The closing line for a fence still open at the note's end: the opening line's indentation, then the
    /// fence's character repeated to its length (design D2).
    func openFenceClose() -> String? {
        guard let last = blocks.last, let fence = last.endState.fence else { return nil }
        guard
            let opener = blocks.last(where: {
                if case .codeBlock(fenced: true) = $0.kind { return $0.entryState.fence == nil }
                return false
            })
        else { return nil }
        let first = line(at: opener.range.location)
        let (_, firstNonSpace) = units.indentation(first.start, first.end)
        let indent = units.string(NSRange(first.start, firstNonSpace))
        return indent + String(repeating: fence.marker, count: fence.length)
    }

    // MARK: Taking an empty block

    func take(_ component: Component, _ taken: BlockScanner.Line) -> [Piece] {
        let above = previousLine(before: taken.start)
        var lead = ""
        var listMarker: String?
        var renumbering: [Piece] = []
        if let above, !isBlank(above) {
            let placement = placementRange(holding: above.start)
            if let list = sameKindList(component, placementStart: placement.start, end: above.end) {
                listMarker = list.indent + markup(component, listMarker: list.marker).text
                let later = list.list.after.filter { $0.line.start > taken.start }
                renumbering = renumber((list.list.before, later), from: list.number)
            } else {
                lead = lineEnding
            }
        }
        let following = gap(after: taken.end)
        let range = NSRange(taken.start, taken.end)
        // Blank lines around a numbered item leave it in the lists above and below.
        let last = component == .numberedList ? lastItem(at: 0, before: taken.start) : nil
        let marker = last.flatMap(numberAfter).map { "\($0)\(last?.delimiter == Unit.closeParen ? ")" : ".") " }
        let (content, caret) =
            listMarker.map { ($0, ($0 as NSString).length) } ?? markup(component, listMarker: marker)
        let leadLength = (lead as NSString).length
        if listMarker != nil {
            // Words right below would carry on the new item's own.
            let joins = following.breaks == 1 && following.next.map { marked(line(at: $0)).kind == .plain } == true
            return [Piece(range: range, text: content + (joins ? lineEnding : ""), caret: caret)] + renumbering
        }
        if following.next == nil {
            if component.isUnit {
                let text = lead + content + breaks(2 - following.breaks)
                let caretAt =
                    leadLength + (content as NSString).length
                    + 2 * (lineEnding as NSString).length
                return [Piece(range: range, text: text, caret: caretAt)]
            }
            let trailing = component.needsLineAfterAtEnd ? breaks(2 - following.breaks) : ""
            return [Piece(range: range, text: lead + content + trailing, caret: leadLength + caret)]
        }
        if component.isUnit {
            let text = lead + content + breaks(2)
            return [
                Piece(
                    range: range, text: text + breaks(2 - following.breaks),
                    caret: (text as NSString).length)
            ]
        }
        return [Piece(range: range, text: lead + content + breaks(2 - following.breaks), caret: leadLength + caret)]
            + numbersBelow(component, at: following.next, after: last)
    }

    // MARK: Front matter

    /// Adds an empty first line when the insert would make the note's start read as front matter where it did
    /// not, or would write a `---` line as the note's first line (design D2), read by `BlockScanner` before and
    /// after the edit as D7's guard reads it.
    func guardFrontMatter(_ pieces: [Piece], component: Component) -> [Piece] {
        let first = BlockScanner.firstContentOffset(units)
        let after = Array(finish(pieces).change.text.utf16)
        let opener = BlockScanner.line(after, at: 0)
        guard BlockScanner.isFrontMatterOpen(after, opener) else { return pieces }
        let readsBefore = blocks.first?.kind == .frontMatter
        let readsAfter = BlockScanner.hasFrontMatterClose(after, after: opener)
        let writesFirstLine = pieces.contains { $0.range.location <= first && !$0.text.isEmpty }
        guard (readsAfter && !readsBefore) || (writesFirstLine && component == .divider) else { return pieces }
        var result = pieces
        if let index = result.firstIndex(where: { $0.range.location == first }) {
            result[index].text = lineEnding + result[index].text
            result[index].caret = result[index].caret.map { $0 + (lineEnding as NSString).length }
        } else {
            result.append(Piece(range: NSRange(location: first, length: 0), text: lineEnding, caret: nil))
        }
        return result
    }
}

// MARK: - Lists

extension BlockEdits.Document {
    /// A list item's marker parts.
    struct ItemMarker {
        var line: BlockScanner.Line
        var indentColumns: Int
        /// The offset of the marker's first character.
        var markerStart: Int
        var bullet: UInt16?
        var number: Int?
        var delimiter: UInt16?
        /// After the marker and the spaces that follow it, and after a task box when there is one.
        var contentStart: Int
        /// After the marker and its spaces, before a task box.
        var markerEnd: Int
        var hasTask: Bool
        /// The number's text range, for renumbering.
        var numberRange: NSRange?

        var indent: String = ""
    }

    func itemMarker(_ line: BlockScanner.Line) -> ItemMarker? {
        let (columns, first) = units.indentation(line.start, line.end)
        guard first < line.end, let end = BlockScanner.listMarkerEnd(units, first, line.end) else { return nil }
        var marker = ItemMarker(
            line: line, indentColumns: columns, markerStart: first, contentStart: end, markerEnd: end, hasTask: false)
        marker.indent = units.string(NSRange(line.start, first))
        if Unit.isASCIIDigit(units[first]) {
            var index = first
            while index < line.end, Unit.isASCIIDigit(units[index]) { index += 1 }
            marker.number = Int(units.string(NSRange(first, index)))
            marker.delimiter = units[index]
            marker.numberRange = NSRange(first, index)
        } else {
            marker.bullet = units[first]
        }
        var content = end
        while content < line.end, Unit.isSpaceOrTab(units[content]) { content += 1 }
        marker.markerEnd = content
        if content + 2 < line.end || content + 3 == line.end,
            content + 2 < units.count, units[content] == Unit.openBracket, units[content + 2] == Unit.closeBracket,
            content + 3 == line.end || Unit.isSpaceOrTab(units[content + 3])
        {
            marker.hasTask = true
            content += 3
            if content < line.end, Unit.isSpaceOrTab(units[content]) { content += 1 }
        }
        marker.contentStart = content
        return marker
    }

    struct ListContext {
        var indent: String
        var marker: String
        var number: Int?
        var list: (before: [ItemMarker], after: [ItemMarker])
    }

    /// When the placement block starting at `placementStart` begins with a list item of the component's own
    /// kind, the marker the new item takes as that list's next item (design D2).
    func sameKindList(_ component: Component, placementStart: Int, end: Int) -> ListContext? {
        guard let kind = component.listKind, let index = blockIndex(holding: placementStart),
            blocks[index].range.location == placementStart, case .listItem = blocks[index].kind,
            let first = itemMarker(line(at: placementStart))
        else { return nil }
        // The block's last item at the first item's indent: the item the new one follows as a sibling.
        var lastIndex = index
        var cursor = index + 1
        while cursor < blocks.count, blocks[cursor].range.location <= end {
            if case .listItem = blocks[cursor].kind, let item = itemMarker(line(at: blocks[cursor].range.location)),
                item.indentColumns == first.indentColumns
            {
                lastIndex = cursor
            }
            cursor += 1
        }
        guard let last = itemMarker(line(at: blocks[lastIndex].range.location)) else { return nil }
        let list = siblings(ofItemAt: lastIndex)
        switch kind {
        case .bullet:
            guard let bullet = last.bullet, let scalar = UnicodeScalar(bullet) else { return nil }
            return ListContext(indent: first.indent, marker: String(Character(scalar)) + " ", number: nil, list: list)
        case .checklist:
            guard last.bullet == Unit.hyphen else { return nil }
            return ListContext(indent: first.indent, marker: "- ", number: nil, list: list)
        case .numbered:
            guard let number = last.number, let delimiter = last.delimiter else { return nil }
            let next = Self.nextNumber(
                in: list.before.compactMap(\.number) + list.after.compactMap(\.number), last: number)
            let character = delimiter == Unit.closeParen ? ")" : "."
            return ListContext(indent: first.indent, marker: "\(next)\(character) ", number: next, list: list)
        }
    }

    /// The number after `last`: one more, unless the list repeats one number (`1.`, `1.`, `1.`).
    static func nextNumber(in numbers: [Int], last: Int) -> Int {
        if numbers.count >= 2, Set(numbers).count == 1 { return last }
        return last + 1
    }

    /// The items of the list that holds the item block at `index`, at its indent: those up to and including it,
    /// and those after it. Same list means the same bullet character or the same numbered delimiter, read from
    /// the scanned blocks; a block indented past the items' indent belongs to an item and is skipped.
    func siblings(ofItemAt index: Int) -> (before: [ItemMarker], after: [ItemMarker]) {
        guard let item = itemMarker(line(at: blocks[index].range.location)) else { return ([], []) }
        func step(_ cursor: Int) -> ItemMarker?? {
            let block = blocks[cursor]
            let start = line(at: block.range.location)
            let (columns, _) = units.indentation(start.start, start.end)
            if case .listItem = block.kind, let other = itemMarker(start) {
                if other.indentColumns > item.indentColumns { return .some(nil) }
                guard other.indentColumns == item.indentColumns, other.bullet == item.bullet,
                    other.delimiter == item.delimiter
                else { return nil }
                return .some(other)
            }
            return columns > item.indentColumns ? .some(nil) : nil
        }
        var before: [ItemMarker] = []
        var cursor = index
        while cursor >= 0, let found = step(cursor) {
            if let found { before.insert(found, at: 0) }
            cursor -= 1
        }
        var after: [ItemMarker] = []
        cursor = index + 1
        while cursor < blocks.count, let found = step(cursor) {
            if let found { after.append(found) }
            cursor += 1
        }
        return (before, after)
    }

    /// Renumbers the later items of the list when they counted up by one from the item before them, so they
    /// continue from `number` (design D4 "Numbers"); a list that did not count up by one is left alone. An item whose
    /// number grows a digit takes its nested lines along (`widening`).
    func renumber(_ list: (before: [ItemMarker], after: [ItemMarker]), from number: Int?) -> [Piece] {
        guard let number, let previous = list.before.last?.number else { return [] }
        var expected = previous + 1
        for item in list.after {
            guard item.number == expected else { return [] }
            expected += 1
        }
        return list.after.enumerated().flatMap { renumbered($0.element, to: number + 1 + $0.offset) }
    }

    /// `item` with `number` before it, and the lines nested in it where a longer number moves its words in.
    func renumbered(_ item: ItemMarker, to number: Int) -> [Piece] {
        guard let range = item.numberRange, item.number != number else { return [] }
        return [Piece(range: range, text: String(number), caret: nil)]
            + widening(item, by: String(number).count - range.length)
    }

    /// The lines nested in `item` moved in by the columns its longer number adds (`9.` to `10.`): left where they were,
    /// they would fall out of the item. The columns go in front, before any tabs of theirs. A nested item that already
    /// reaches the item's words stays, with the lines nested in it, as an item behind a tab does past a number of two
    /// digits, and so does any line that starts with a tab and reaches the words of the item around it.
    func widening(_ item: ItemMarker, by columns: Int) -> [Piece] {
        guard columns > 0 else { return [] }
        // The items around the line, innermost last: the column of their words, before and after.
        var around = [(before: contentWidth(of: item), after: contentWidth(of: item) + columns)]
        return nestedLines(after: item, from: item.line.next).compactMap { nested in
            let own = units.indentation(nested.start, nested.end).columns
            while around.count > 1, own < around[around.count - 1].before { around.removeLast() }
            let (before, after) = around[around.count - 1]
            let child = isThematicBreakLine(nested) || isInsideOpenRun(nested.start) ? nil : itemMarker(nested)
            let startsWithTab = units[nested.start] == Unit.tab
            let stays = own >= after && (after == before || startsWithTab || (child != nil && around.count == 1))
            if let child {
                let content = contentWidth(of: child)
                around.append((content, content + (stays ? 0 : columns)))
            }
            return stays ? nil : movingIndent(nested, by: columns, keepsTabs: !startsWithTab && child == nil)
        }
    }
}
