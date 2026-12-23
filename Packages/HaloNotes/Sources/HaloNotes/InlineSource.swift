import Markdown

/// A block quote or list item around a paragraph.
struct LineContainer {
    enum Kind {
        case quote
        /// The indent, in columns, that a later line needs to be in the item.
        case item(columns: Int)
    }

    var kind: Kind
    /// The line it starts on, where a list item has its marker instead of an indent.
    var firstLine: Int
}

/// cmark's walk over the indent and the markers in front of one line's text. A tab runs to the next multiple of
/// four columns, and a container can take a part of it.
struct LinePrefix {
    private let bytes: ArraySlice<UInt8>
    private let line: Int
    /// The byte after what the containers took.
    private(set) var offset = 0
    /// The columns of a tab at `offset` that no container took, when one took the first of them.
    private(set) var tabRest = 0
    private var column = 0

    init(_ bytes: ArraySlice<UInt8>, line: Int) {
        self.bytes = bytes
        self.line = line
        if line == 1, bytes.starts(with: [0xEF, 0xBB, 0xBF]) { offset = 3 }
    }

    private func byte(_ offset: Int) -> UInt8? {
        bytes.startIndex + offset < bytes.endIndex ? bytes[bytes.startIndex + offset] : nil
    }

    /// The first byte that is not a space or tab, and its column.
    var text: (offset: Int, column: Int) {
        var index = offset
        var end = column
        while let next = byte(index), next == 0x20 || next == 0x09 {
            end += next == 0x09 ? 4 - end % 4 : 1
            index += 1
        }
        return (index, end)
    }

    private mutating func advance(columns: Int) {
        var left = columns
        while left > 0, let next = byte(offset) {
            let width = next == 0x09 ? 4 - column % 4 : 1
            column += min(width, left)
            tabRest = max(0, width - left)
            if tabRest == 0 { offset += 1 }
            left -= width
        }
    }

    /// Steps over what `container` takes, or returns false when the line is not in it.
    mutating func enter(_ container: LineContainer) -> Bool {
        let (first, end) = text
        let indent = end - column
        switch container.kind {
        case .quote:
            guard indent <= 3, byte(first) == 0x3E else { return false }
            advance(columns: indent + 1)
            if byte(offset) == 0x20 || byte(offset) == 0x09 { advance(columns: 1) }
        case .item(let columns):
            guard indent >= columns || line == container.firstLine else { return false }
            advance(columns: columns)
        }
        return true
    }

    /// The columns of the list item whose marker is next: its indent, its marker and up to four columns after it.
    mutating func itemColumns() -> Int {
        let start = column
        advance(columns: text.column - column)
        while let digit = byte(offset), (0x30...0x39).contains(digit) { advance(columns: 1) }
        advance(columns: 1)
        let (first, end) = text
        let gap = end - column
        return column - start + (byte(first) != nil && (1...4).contains(gap) ? gap : 1)
    }
}

/// Where a block's inline text is in the note.
///
/// cmark reads the inline text of a paragraph from a copy that has no indent and no markers, and it counts the
/// columns of every line from the column where the first line's text starts. So a position on a later line is wrong
/// as soon as that line is indented differently. The count also misses some line ends: after a backslash, and
/// between the parts of a link. And it starts at the reference definitions that cmark took off the top. This type
/// makes the same copy, follows the same count, and gives the place in the note.
struct InlineSource {
    struct Line {
        /// The line's number in the text cmark read.
        var number: Int
        /// The byte in the line where its text starts.
        var offset: Int
        /// Spaces cmark put in front for the rest of a split tab.
        var padding = 0
        /// Where the line starts and ends in cmark's copy.
        var start = 0
        var end = 0
        var endsWithBackslash = false
        /// In a table cell, the places in the copy where cmark took out the backslash of a `\|`.
        var takenOut: [Int] = []

        func byte(at position: Int) -> Int {
            offset + max(0, position - start - padding) + takenOut.count { $0 < position }
        }
    }

    private let lines: [Line]
    /// cmark's number for the first line, and the column it counts from.
    private let firstLine: Int
    private let firstColumn: Int
    /// For each line cmark counted, the line it really is.
    private var counted = [0]
    /// The line the walk through the block's children has reached.
    private var current = 0

    /// The lines up to the end of the child that was located last.
    var linesRead: ArraySlice<Line> { lines[...current] }

    init(lines: [Line], firstLine: Int, firstColumn: Int) {
        self.lines = lines
        self.firstLine = firstLine
        self.firstColumn = firstColumn
    }

    mutating func lineBreak(isHard: Bool) {
        // A backslash break moves to the next line, and cmark does not count it.
        nextLine(isCounted: !(isHard && lines[current].endsWithBackslash))
    }

    private mutating func nextLine(isCounted: Bool) {
        current = min(current + 1, lines.count - 1)
        if isCounted { counted.append(current) }
    }

    /// The true place of a child, in document order: a parent comes after its children.
    mutating func locate(_ child: Markup, _ range: SourceRange) -> SourceRange {
        let start = position(range.lowerBound)
        current = max(current, line(of: start, from: current))
        var end = position(range.upperBound)
        if range.upperBound.line > range.lowerBound.line, child is InlineCode || child is InlineHTML {
            // cmark counts the last line of these from the line's own start, and leaves out the `>` of a tag.
            for _ in range.lowerBound.line..<range.upperBound.line { nextLine(isCounted: true) }
            end = lines[current].start + range.upperBound.column - (child is InlineCode ? 1 : 0)
        }
        current = max(current, line(of: end, from: current))
        return location(start)..<max(location(start), location(end))
    }

    /// The place in cmark's copy.
    private func position(_ location: SourceLocation) -> Int {
        let index = min(max(location.line - firstLine, 0), counted.count - 1)
        return lines[counted[index]].start + location.column - 1 - firstColumn
    }

    private func line(of position: Int, from first: Int) -> Int {
        var index = first
        while index + 1 < lines.count, lines[index].end < position { index += 1 }
        return index
    }

    private func location(_ position: Int) -> SourceLocation {
        var index = current
        while index > 0, lines[index].start > position { index -= 1 }
        let line = lines[line(of: position, from: index)]
        return SourceLocation(line: line.number, column: line.byte(at: position) + 1, source: nil)
    }
}

/// Reference definitions at the start of a paragraph, which cmark takes out of its text.
enum ReferenceDefinitions {
    /// The number of lines they fill in `text`, a paragraph's copy with a line end after each line.
    static func lineCount(in text: [UInt8]) -> Int {
        var end = 0
        while let next = definitionEnd(text, from: end) { end = next }
        return text[..<end].count { $0 == newline }
    }

    private static let newline: UInt8 = 0x0A
    private static let backslash: UInt8 = 0x5C

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }

    /// The start of the line after a definition at `start`, or nil when there is none.
    private static func definitionEnd(_ text: [UInt8], from start: Int) -> Int? {
        guard start < text.count, text[start] == UInt8(ascii: "[") else { return nil }
        var index = start + 1
        while index < text.count, text[index] != UInt8(ascii: "]") {
            if text[index] == UInt8(ascii: "[") || index - start > 1_000 { return nil }
            index += escapeWidth(text, index)
        }
        guard index + 1 < text.count, text[index + 1] == UInt8(ascii: ":"),
            !text[(start + 1)..<index].allSatisfy(isSpace)
        else { return nil }
        guard let destination = destinationEnd(text, from: skipLineEnd(text, index + 2)) else { return nil }
        let title = skipLineEnd(text, destination)
        if title > destination, let end = titleEnd(text, from: title), let next = lineEnd(text, end) { return next }
        return lineEnd(text, destination)
    }

    private static func escapeWidth(_ text: [UInt8], _ index: Int) -> Int {
        text[index] == backslash && index + 1 < text.count && isASCIIPunctuation(UInt16(text[index + 1])) ? 2 : 1
    }

    private static func skipSpaces(_ text: [UInt8], _ start: Int) -> Int {
        var index = start
        while index < text.count, text[index] == 0x20 || text[index] == 0x09 { index += 1 }
        return index
    }

    /// Past spaces and at most one line end.
    private static func skipLineEnd(_ text: [UInt8], _ start: Int) -> Int {
        let index = skipSpaces(text, start)
        return index < text.count && text[index] == newline ? skipSpaces(text, index + 1) : index
    }

    /// The next line's start, when only spaces are left on this one.
    private static func lineEnd(_ text: [UInt8], _ start: Int) -> Int? {
        let index = skipSpaces(text, start)
        return index < text.count && text[index] == newline ? index + 1 : nil
    }

    private static func destinationEnd(_ text: [UInt8], from start: Int) -> Int? {
        guard start < text.count else { return nil }
        var index = start
        if text[start] == UInt8(ascii: "<") {
            index += 1
            while index < text.count, text[index] != UInt8(ascii: ">") {
                if text[index] == newline || text[index] == UInt8(ascii: "<") { return nil }
                index += text[index] == backslash ? 2 : 1
            }
            return index < text.count ? index + 1 : nil
        }
        var depth = 0
        while index < text.count, !isSpace(text[index]) {
            if text[index] == UInt8(ascii: "(") { depth += 1 }
            if text[index] == UInt8(ascii: ")") {
                if depth == 0 { break }
                depth -= 1
            }
            index += escapeWidth(text, index)
        }
        return index > start ? index : nil
    }

    private static func titleEnd(_ text: [UInt8], from start: Int) -> Int? {
        guard start < text.count else { return nil }
        let close: UInt8
        switch text[start] {
        case UInt8(ascii: "\""), UInt8(ascii: "'"): close = text[start]
        case UInt8(ascii: "("): close = UInt8(ascii: ")")
        default: return nil
        }
        var index = start + 1
        while index < text.count, text[index] != close {
            if close == UInt8(ascii: ")"), text[index] == UInt8(ascii: "(") { return nil }
            index += escapeWidth(text, index)
        }
        return index < text.count ? index + 1 : nil
    }
}

/// What a backslash escapes in CommonMark.
func isASCIIPunctuation(_ unit: UInt16) -> Bool {
    (0x21...0x2F).contains(unit) || (0x3A...0x40).contains(unit) || (0x5B...0x60).contains(unit)
        || (0x7B...0x7E).contains(unit)
}
