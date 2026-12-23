import Foundation

/// Maps swift-markdown source locations (1-based line, 1-based UTF-8 column) to
/// UTF-16 offsets into the original string, so every reported range matches
/// `NSString` ranges and the store's taint run units (design D3).
///
/// Lines end at `\n`, `\r\n` or a lone `\r`, as in CommonMark.
public struct LineTable: Sendable {
    /// The UTF-16 length of the text.
    public let utf16Count: Int
    private let starts8: [Int]
    private let ends8: [Int]
    private let starts16: [Int]
    private let ends16: [Int]
    private let asciiLine: [Bool]
    private let bytes: [UInt8]

    public init(_ text: String) {
        let bytes = Array(text.utf8)
        var starts8 = [0]
        var ends8: [Int] = []
        var starts16 = [0]
        var ends16: [Int] = []
        var asciiLine: [Bool] = []
        var ascii = true
        var offset16 = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x0A || byte == 0x0D {
                ends8.append(index)
                ends16.append(offset16)
                asciiLine.append(ascii)
                ascii = true
                let width = byte == 0x0D && index + 1 < bytes.count && bytes[index + 1] == 0x0A ? 2 : 1
                index += width
                offset16 += width
                starts8.append(index)
                starts16.append(offset16)
                continue
            }
            if byte >= 0x80 {
                ascii = false
                if byte >= 0xF0 {
                    offset16 += 2
                } else if byte >= 0xC0 {
                    offset16 += 1
                }
            } else {
                offset16 += 1
            }
            index += 1
        }
        ends8.append(bytes.count)
        ends16.append(offset16)
        asciiLine.append(ascii)
        self.utf16Count = offset16
        self.starts8 = starts8
        self.ends8 = ends8
        self.starts16 = starts16
        self.ends16 = ends16
        self.asciiLine = asciiLine
        self.bytes = bytes
    }

    /// The number of lines; an empty text has one empty line.
    public var lineCount: Int { starts16.count }

    /// The UTF-16 offset of a 1-based line and 1-based UTF-8 column. Lines past the
    /// end map to the end of the text; columns past a line's content map to its end.
    public func utf16Offset(line: Int, column: Int) -> Int {
        guard line >= 1 else { return 0 }
        guard line <= lineCount else { return utf16Count }
        let index = line - 1
        let byteCount = min(max(column - 1, 0), ends8[index] - starts8[index])
        if asciiLine[index] { return starts16[index] + byteCount }
        var offset = starts16[index]
        for byte in bytes[starts8[index]..<starts8[index] + byteCount] {
            if byte >= 0xF0 {
                offset += 2
            } else if byte < 0x80 || byte >= 0xC0 {
                offset += 1
            }
        }
        return offset
    }

    /// The UTF-16 range of a 1-based line's content, without its line ending.
    public func contentRange(ofLine line: Int) -> NSRange {
        let index = min(max(line, 1), lineCount) - 1
        return NSRange(location: starts16[index], length: ends16[index] - starts16[index])
    }

    /// The UTF-8 bytes of a 1-based line's content, without its line ending.
    func bytes(ofLine line: Int) -> ArraySlice<UInt8> {
        let index = min(max(line, 1), lineCount) - 1
        return bytes[starts8[index]..<ends8[index]]
    }

    /// The 1-based line containing a UTF-16 offset.
    public func line(containing offset: Int) -> Int {
        var low = 0
        var high = starts16.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts16[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    /// Moves an end offset that sits at the start of a line back to the end of the
    /// previous line's content, so block ranges end where their text ends.
    func trimmedBlockEnd(_ end: Int, start: Int) -> Int {
        let line = line(containing: end)
        guard line > 1, end == starts16[line - 1], end > start else { return end }
        return max(ends16[line - 2], start)
    }
}
