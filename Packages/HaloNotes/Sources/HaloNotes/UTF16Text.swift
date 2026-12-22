import Foundation

/// Read access to UTF-16 code units by offset. The full parse uses an array; the
/// per-keystroke scanner reads the editor's `NSString` without copying it.
protocol UTF16Text {
    var count: Int { get }
    subscript(_ offset: Int) -> UInt16 { get }
}

extension Array: UTF16Text where Element == UInt16 {}

/// An `NSString` seen as UTF-16 code units, read in place.
struct NSStringUnits: UTF16Text {
    let string: NSString
    let count: Int

    init(_ string: NSString) {
        self.string = string
        self.count = string.length
    }

    subscript(_ offset: Int) -> UInt16 { string.character(at: offset) }
}

enum Unit {
    static let tab: UInt16 = 0x09
    static let newline: UInt16 = 0x0A
    static let carriageReturn: UInt16 = 0x0D
    static let space: UInt16 = 0x20
    static let bang: UInt16 = 0x21
    static let quote: UInt16 = 0x22
    static let hash: UInt16 = 0x23
    static let apostrophe: UInt16 = 0x27
    static let openParen: UInt16 = 0x28
    static let closeParen: UInt16 = 0x29
    static let star: UInt16 = 0x2A
    static let plus: UInt16 = 0x2B
    static let comma: UInt16 = 0x2C
    static let hyphen: UInt16 = 0x2D
    static let period: UInt16 = 0x2E
    static let slash: UInt16 = 0x2F
    static let colon: UInt16 = 0x3A
    static let lessThan: UInt16 = 0x3C
    static let equals: UInt16 = 0x3D
    static let greaterThan: UInt16 = 0x3E
    static let question: UInt16 = 0x3F
    static let openBracket: UInt16 = 0x5B
    static let backslash: UInt16 = 0x5C
    static let closeBracket: UInt16 = 0x5D
    static let caret: UInt16 = 0x5E
    static let underscore: UInt16 = 0x5F
    static let backtick: UInt16 = 0x60
    static let pipe: UInt16 = 0x7C
    static let tilde: UInt16 = 0x7E
    static let byteOrderMark: UInt16 = 0xFEFF

    static func isLineEnd(_ unit: UInt16) -> Bool { unit == newline || unit == carriageReturn }
    static func isSpaceOrTab(_ unit: UInt16) -> Bool { unit == space || unit == tab }
    static func isWhitespace(_ unit: UInt16) -> Bool { isSpaceOrTab(unit) || isLineEnd(unit) }
    static func isASCIIDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
    static func isASCIILetter(_ unit: UInt16) -> Bool {
        (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
    }
    static func isASCIIAlphanumeric(_ unit: UInt16) -> Bool { isASCIIDigit(unit) || isASCIILetter(unit) }
}

extension UTF16Text {
    /// The offset of the line ending (or the end of text) at or after `offset`.
    func lineEnd(from offset: Int) -> Int {
        var index = offset
        while index < count, !Unit.isLineEnd(self[index]) { index += 1 }
        return index
    }

    /// The start of the line after a line whose content ends at `end`.
    func nextLineStart(afterContentEnd end: Int) -> Int {
        guard end < count else { return count }
        if self[end] == Unit.carriageReturn, end + 1 < count, self[end + 1] == Unit.newline { return end + 2 }
        return end + 1
    }

    /// The start of the line containing `offset`.
    func lineStart(containing offset: Int) -> Int {
        var index = min(offset, count)
        while index > 0, !Unit.isLineEnd(self[index - 1]) { index -= 1 }
        return index
    }

    func isBlank(_ start: Int, _ end: Int) -> Bool {
        var index = start
        while index < end {
            if !Unit.isSpaceOrTab(self[index]) { return false }
            index += 1
        }
        return true
    }

    /// Leading indentation in columns (a tab advances to the next multiple of 4) and
    /// the offset of the first unit that is not a space or tab.
    func indentation(_ start: Int, _ end: Int) -> (columns: Int, firstNonSpace: Int) {
        var columns = 0
        var index = start
        while index < end {
            let unit = self[index]
            if unit == Unit.space {
                columns += 1
            } else if unit == Unit.tab {
                columns += 4 - columns % 4
            } else {
                break
            }
            index += 1
        }
        return (columns, index)
    }

    /// The width in columns of the units from `start`, a line's start, to `end`: a tab advances to the next multiple
    /// of 4 and any other unit counts as one.
    func columns(_ start: Int, _ end: Int) -> Int {
        var columns = 0
        for index in start..<end { columns += self[index] == Unit.tab ? 4 - columns % 4 : 1 }
        return columns
    }

    /// The line breaks before `end`, CRLF counted once.
    func lineBreaks(to end: Int) -> Int {
        var breaks = 0
        for index in 0..<end where Unit.isLineEnd(self[index]) {
            if self[index] == Unit.newline, index > 0, self[index - 1] == Unit.carriageReturn { continue }
            breaks += 1
        }
        return breaks
    }

    func string(_ range: NSRange) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(range.length)
        for index in range.location..<NSMaxRange(range) { units.append(self[index]) }
        return String(decoding: units, as: UTF16.self)
    }

    func matches(_ ascii: String, at offset: Int) -> Bool {
        var index = offset
        for byte in ascii.utf8 {
            guard index < count, self[index] == UInt16(byte) else { return false }
            index += 1
        }
        return true
    }

    func trimmedEnd(_ start: Int, _ end: Int) -> Int {
        var index = end
        while index > start, Unit.isSpaceOrTab(self[index - 1]) { index -= 1 }
        return index
    }
}

extension NSRange {
    init(_ start: Int, _ end: Int) { self.init(location: start, length: end - start) }
    var end: Int { location + length }
}
