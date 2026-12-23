import Foundation

/// Where `add_to_note` puts its text (add-agent-tools D5): at the end of the note, or at the end of one section. And
/// which passage `edit_note` replaces.
public enum AgentNoteText {
    /// The note after the addition, the UTF-16 range of the added text in it, and the range of everything inserted,
    /// which takes the step's taint run so no unit of the addition is left to the store's default label: the added
    /// text with one line break. The text goes on a line of its own, so of the two line breaks around it one is the
    /// note's and one is new; `inserted` counts the one the store's matcher (common prefix first) finds new: the one
    /// after the text when the note goes on with a line feed after it, else the one before.
    public struct Addition: Equatable, Sendable {
        public var body: String
        public var added: Range<Int>
        public var inserted: Range<Int>
    }

    /// An ATX heading (`#` to `######`) outside fenced code. Setext headings are not sections here.
    public struct Heading: Equatable, Sendable {
        public var level: Int
        public var title: String
        /// The heading's line.
        var line: Int
    }

    /// Adds `text` on its own line or lines. With a heading it goes after the last line of that section, before the
    /// blank lines and the next heading of the same or a higher level; the first section of that name wins.
    public static func adding(_ text: String, to body: String, under heading: String? = nil) throws(AgentCallError)
        -> Addition
    {
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentCallError("the text is empty") }
        let lines = Self.lines(body)
        guard let heading else {
            let start = body.utf16.count
            // The last unit: a carriage return and line feed are one `Character`, so `hasSuffix("\n")` misses them.
            let separator = body.isEmpty || body.utf16.last == 0x0A ? "" : "\n"
            let added = start + separator.utf16.count
            return Addition(
                body: body + separator + text, added: added..<(added + text.utf16.count),
                inserted: start..<(added + text.utf16.count))
        }
        let all = headings(in: body)
        let wanted = fold(heading)
        guard let target = all.first(where: { fold($0.title) == wanted }) else {
            let names = all.map(\.title)
            throw AgentCallError(
                names.isEmpty
                    ? "the note has no headings, so leave heading out"
                    : "the note has no heading \(heading). Its headings are: \(names.joined(separator: ", "))")
        }
        let end = all.first { $0.line > target.line && $0.level <= target.level }?.line ?? lines.count
        let last =
            (target.line + 1..<end).last { !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? target.line
        let at = lines[last].end
        let utf16 = Array(body.utf16)
        let before = String(decoding: utf16[..<at], as: UTF16.self)
        let after = String(decoding: utf16[at...], as: UTF16.self)
        let added = at + 1
        let addedEnd = added + text.utf16.count
        return Addition(
            body: before + "\n" + text + after, added: added..<addedEnd,
            inserted: at < utf16.count && utf16[at] == 0x0A ? added..<(addedEnd + 1) : at..<addedEnd)
    }

    /// The note after one passage was replaced, and where the new words stand in it.
    public struct Replacement: Equatable, Sendable {
        public var body: String
        public var written: Range<Int>
    }

    /// Replaces `find`, which must stand in the note exactly once, as an editor's find and replace. It never rewrites
    /// more than that passage, so a small model cannot drop the rest of a note. The comparison is of UTF-16 units, and a
    /// match inside one character ("e" in a decomposed "é") does not count. Characters that nobody sees do not count
    /// either, because the model may have read the note without them (`InvisibleText`): those around the passage stay,
    /// and those inside it stay where its start and end are unchanged. A vertical tab, a form feed and U+0085 are the
    /// line feed that the model read for them (`AskPrompt.seen`), and stay in the same way.
    public static func replacing(_ find: String, with text: String, in body: String) throws(AgentCallError)
        -> Replacement
    {
        let read = AskPrompt.withLineFeeds(body)
        let (units, offsets) = InvisibleText.visibleUnits(of: read)
        let wanted = Array(AskPrompt.seen(find).utf16)
        guard !wanted.isEmpty else { throw AgentCallError("find is empty") }
        let whole = String(decoding: units, as: UTF16.self) as NSString
        var found: [Range<Int>] = []
        if units.count >= wanted.count {
            for start in 0...(units.count - wanted.count) where units[start] == wanted[0] {
                let range = start..<(start + wanted.count)
                guard units[range].elementsEqual(wanted),
                    whole.rangeOfComposedCharacterSequences(for: NSRange(range)) == NSRange(range)
                else { continue }
                found.append(range)
            }
        }
        guard let range = found.first else {
            throw AgentCallError(
                "the note does not have those words. Copy them exactly as the note has them, or open it again")
        }
        guard found.count == 1 else {
            throw AgentCallError(
                "those words stand in the note \(found.count) times. Give a longer passage that stands there once")
        }
        let given = AskPrompt.seen(text)
        guard !given.utf16.elementsEqual(wanted) else { throw AgentCallError("find and replace are the same") }
        let original = Array(body.utf16)
        let passage = offsets[range.lowerBound]..<(offsets[range.upperBound - 1] + 1)
        let before = Array(read.utf16)[passage]
        var new = Array(InvisibleText.restoring(String(decoding: before, as: UTF16.self), in: given).utf16)
        // The unchanged start and end keep the note's own line breaks.
        let shortest = min(before.count, new.count)
        var start = 0
        while start < shortest, before[passage.lowerBound + start] == new[start] {
            new[start] = original[passage.lowerBound + start]
            start += 1
        }
        var end = 1
        while end <= shortest - start, before[passage.upperBound - end] == new[new.count - end] {
            new[new.count - end] = original[passage.upperBound - end]
            end += 1
        }
        return Replacement(
            body: String(
                decoding: original[..<passage.lowerBound] + new + original[passage.upperBound...], as: UTF16.self),
            written: passage.lowerBound..<(passage.lowerBound + new.count))
    }

    public static func headings(in body: String) -> [Heading] {
        var found: [Heading] = []
        var fence: Character?
        for (index, line) in lines(body).enumerated() {
            let trimmed = line.text.drop { $0 == " " }
            guard line.text.count - trimmed.count <= 3 else { continue }
            if let mark = trimmed.first, mark == "`" || mark == "~",
                trimmed.prefix(3) == String(repeating: mark, count: 3)
            {
                if fence == nil {
                    fence = mark
                } else if fence == mark {
                    fence = nil
                }
                continue
            }
            guard fence == nil else { continue }
            let level = trimmed.prefix { $0 == "#" }.count
            guard (1...6).contains(level) else { continue }
            let rest = trimmed.dropFirst(level)
            guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { continue }
            var title = rest.trimmingCharacters(in: .whitespaces)
            // A closing run of #s after a space is not part of the title.
            if let closing = title.range(of: #"(^|\s)#+$"#, options: .regularExpression) {
                title = String(title[..<closing.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            guard !title.isEmpty else { continue }
            found.append(Heading(level: level, title: title, line: index))
        }
        return found
    }

    private struct Line {
        var text: String
        /// UTF-16 offset just after the line's last character, before its line break.
        var end: Int
    }

    /// Split on UTF-16 line feeds: in `Character`s a carriage return and line feed are one character. A line also ends
    /// where the model read a line feed for another break, so a heading before one is found.
    private static func lines(_ body: String) -> [Line] {
        let units = Array(AskPrompt.withLineFeeds(body).utf16)
        var lines: [Line] = []
        var start = 0
        for index in 0...units.count where index == units.count || units[index] == 0x0A {
            let end = index > start && units[index - 1] == 0x0D ? index - 1 : index
            lines.append(Line(text: String(decoding: units[start..<end], as: UTF16.self), end: end))
            start = index + 1
        }
        return lines
    }

    private static func fold(_ text: String) -> String {
        InvisibleText.visible(text).trimmingCharacters(in: .whitespaces).folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
