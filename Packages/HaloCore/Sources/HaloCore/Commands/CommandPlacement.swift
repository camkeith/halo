import Foundation

/// Where newly written text goes in a note (add-voice-commands D9), in UTF-16 units.
public enum CommandPlacement {
    /// A table, list, heading or several paragraphs go after the caret's paragraph with a blank line on each side. A
    /// single line goes at the caret. Nothing but blanks on an empty line is ever replaced.
    public static func insertion(_ text: String, at caret: Int, in note: String) -> (range: Range<Int>, text: String) {
        let content = note as NSString
        let caret = min(max(0, caret), content.length)
        guard isBlock(text) else { return (caret..<caret, spaced(text, at: caret, in: content)) }
        let newline = note.contains("\r\n") ? "\r\n" : "\n"
        let block = CommandBlocks.lines(text).joined(separator: newline)
        var line = content.lineRange(for: NSRange(location: caret, length: 0))
        var range: Range<Int>
        if isBlank(line, in: content) {
            range = line.location..<lineEnd(line, in: content)
        } else {
            while line.upperBound < content.length {
                let next = content.lineRange(for: NSRange(location: line.upperBound, length: 0))
                guard !isBlank(next, in: content) else { break }
                line = next
            }
            let end = lineEnd(line, in: content)
            range = end..<end
        }
        let before = content.substring(to: range.lowerBound)
        let after = content.substring(from: range.upperBound)
        let gapBefore = before.allSatisfy(\.isWhitespace) ? 0 : max(0, 2 - newlines(before.reversed()))
        let gapAfter = after.allSatisfy(\.isWhitespace) ? 0 : max(0, 2 - newlines(after))
        return (
            range, String(repeating: newline, count: gapBefore) + block + String(repeating: newline, count: gapAfter)
        )
    }

    /// Several lines, a list item, a heading or a table.
    private static func isBlock(_ text: String) -> Bool {
        text.contains(where: \.isNewline)
            || text.range(of: #"^\s*(?:[-*+>|]|#{1,6}|\d+[.)])(?:\s|$)"#, options: .regularExpression) != nil
    }

    private static func isBlank(_ line: NSRange, in content: NSString) -> Bool {
        content.substring(with: line).allSatisfy(\.isWhitespace)
    }

    /// The end of a line without its line break.
    private static func lineEnd(_ line: NSRange, in content: NSString) -> Int {
        var end = 0
        content.getLineStart(nil, end: nil, contentsEnd: &end, for: line)
        return end
    }

    /// The line breaks before the first visible character.
    private static func newlines(_ text: some Sequence<Character>) -> Int {
        text.prefix(while: \.isWhitespace).count(where: \.isNewline)
    }

    /// One space where the new words would otherwise touch a word. Chinese and Japanese are written without.
    private static func spaced(_ text: String, at caret: Int, in content: NSString) -> String {
        func needsSpace(_ left: Character?, _ right: Character?) -> Bool {
            guard let left, let right, !left.isWhitespace, right.isLetter || right.isNumber else { return false }
            return !"([{<“‘«„\"'/".contains(left)
                && ![left, right].contains { $0.unicodeScalars.first.map(CommandJob.isDense) == true }
        }
        let before = needsSpace(content.substring(to: caret).last, text.first) ? " " : ""
        let after = needsSpace(text.last, content.substring(from: caret).first) ? " " : ""
        return before + text + after
    }
}
