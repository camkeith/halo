import Foundation

/// Block ids for block links (design D9): six lowercase base-36 characters,
/// unique in the note, appended to the block as ` ^id`.
public enum BlockIDs {
    public struct Result: Sendable, Equatable {
        /// The block's id, new or existing.
        public var id: String
        /// The edit that added it; nil when the block already had an id.
        public var change: TextChange?
    }

    static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    /// The id of the block whose range is `blockRange`, adding one when it has none.
    /// `existing` holds ids to avoid besides the note's own (for example ids handed
    /// out for text not saved yet). Nil when no block has that range, or the block
    /// cannot carry an id (front matter, a thematic break, raw HTML, a footnote).
    public static func ensure(
        in text: String, blockRange: NSRange, existing: Set<String> = [],
        using generator: inout some RandomNumberGenerator
    ) -> Result? {
        let document = HaloMarkdown.parse(text)
        guard let block = document.blocks.last(where: { $0.range == blockRange }) else { return nil }
        if let id = block.blockID { return Result(id: id, change: nil) }
        switch block.kind {
        case .frontMatter, .thematicBreak, .html, .footnoteDefinition: return nil
        default: break
        }
        let taken = existing.union(document.blocks.compactMap(\.blockID))
        var id = ""
        repeat {
            id = String((0..<6).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] })
        } while taken.contains(id)
        let units = Array(text.utf16)
        let edit: (range: NSRange, replacement: String)
        switch block.kind {
        case .list, .table, .codeBlock:
            // Obsidian's rule for structured blocks: the id on its own line after a blank line.
            let lineEnding = units.lineEnding
            edit = (NSRange(location: blockRange.end, length: 0), lineEnding + lineEnding + "^" + id)
        case .listItem:
            edit = (NSRange(location: firstParagraphEnd(units, item: blockRange), length: 0), " ^" + id)
        default:
            edit = (NSRange(location: blockRange.end, length: 0), " ^" + id)
        }
        return Result(id: id, change: TextChange.applying([edit], to: text))
    }

    public static func ensure(in text: String, blockRange: NSRange, existing: Set<String> = []) -> Result? {
        var generator = SystemRandomNumberGenerator()
        return ensure(in: text, blockRange: blockRange, existing: existing, using: &generator)
    }

    /// The same, drawing a new id from `seed`: a caller that hands out the id before its write (a block link chosen
    /// in completion) gets the same id when the write runs over the same text.
    public static func ensure(in text: String, blockRange: NSRange, seed: UInt64) -> Result? {
        var generator = SplitMix64(seed: seed)
        return ensure(in: text, blockRange: blockRange, using: &generator)
    }

    /// The end of a list item's first paragraph: its first line and the lines that
    /// continue it, up to a blank line or a nested list item.
    static func firstParagraphEnd(_ units: [UInt16], item: NSRange) -> Int {
        var line = BlockScanner.line(units, at: item.location)
        var end = units.trimmedEnd(line.start, line.end)
        while line.next < item.end {
            line = BlockScanner.line(units, at: line.next)
            let (_, first) = units.indentation(line.start, line.end)
            if first >= line.end || BlockScanner.listMarkerEnd(units, first, line.end) != nil { break }
            end = units.trimmedEnd(line.start, min(line.end, item.end))
        }
        return end
    }
}

/// Dictation with no text field, added to today's note (design D17).
public enum TodayAppend {
    /// `- <time> text`, with continuation lines indented two spaces so they stay in
    /// the list item. `time` is already formatted (`MomentFormat.clockTime`). Lines are joined with
    /// `\n`, and there is no line ending at the end.
    public static func line(text: String, time: String) -> String {
        var lines: [Substring] = []
        text.enumerateLines { line, _ in lines.append(Substring(line)) }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
        let body = lines.enumerated().map { index, line in
            let trimmed = line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed()
            if index == 0 { return String(trimmed) }
            return trimmed.isEmpty ? "" : "  " + String(trimmed)
        }
        return "- " + time + (body.isEmpty ? "" : " " + body.joined(separator: "\n"))
    }

    /// Appends `line` at the end of `text` in the note's line ending: directly after
    /// a list that ends the note, otherwise after a blank line.
    public static func appending(_ line: String, to text: String) -> TextChange {
        let units = Array(text.utf16)
        let lineEnding = units.lineEnding
        var trailingBreaks = 0
        var index = units.count
        while index > 0, Unit.isLineEnd(units[index - 1]) {
            if units[index - 1] == Unit.newline, index > 1, units[index - 2] == Unit.carriageReturn { index -= 1 }
            index -= 1
            trailingBreaks += 1
        }
        var needed = 0
        if index > BlockScanner.firstContentOffset(units) {
            let endsInList = HaloMarkdown.parse(text).topLevelBlocks.last.map { block in
                if case .list = block.kind { return true }
                return false
            }
            needed = endsInList == true ? 1 : 2
        }
        let separator = String(repeating: lineEnding, count: max(0, needed - trailingBreaks))
        var addition = line.replacingOccurrences(of: "\r\n", with: "\n")
        if lineEnding != "\n" { addition = addition.replacingOccurrences(of: "\n", with: lineEnding) }
        return TextChange.applying(
            [(NSRange(location: units.count, length: 0), separator + addition + lineEnding)], to: text)
    }
}

/// Turns one unlinked mention into a link (design D10).
public enum MentionLinker {
    /// `[[Title]]` when the occurrence is written exactly as the title, otherwise
    /// `[[Title|as written]]` (an alias, or the title in another case).
    public static func link(occurrence: NSRange, in text: String, title: String) -> TextChange {
        let written = (text as NSString).substring(with: occurrence)
        let link = Array(written.utf16) == Array(title.utf16) ? "[[\(title)]]" : "[[\(title)|\(written)]]"
        return TextChange.applying([(occurrence, link)], to: text)
    }
}

extension Array where Element == UInt16 {
    /// The first line ending in the text, or `\n` when it has none.
    var lineEnding: String {
        let end = lineEnd(from: 0)
        guard end < count else { return "\n" }
        return string(NSRange(end, nextLineStart(afterContentEnd: end)))
    }
}
