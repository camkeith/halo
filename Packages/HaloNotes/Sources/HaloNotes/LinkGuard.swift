import Foundation
import Markdown

extension Link {
    /// Whether the text at `targetRange` really is this link's destination. Every rewrite of a link asks first, so a
    /// wrong range, whatever its cause, leaves the text as it is. False for a reference link, whose destination is
    /// in its definition.
    func holdsTarget(in units: [UInt16]) -> Bool {
        guard range.location >= 0, range.end <= units.count, targetRange.length > 0,
            targetRange.location > range.location, targetRange.end < range.end
        else { return false }
        let written = units.string(targetRange)
        let before = units[targetRange.location - 1]
        let after = units[targetRange.end]
        switch syntax {
        case .autolink, .url:
            return false
        case .wikilink:
            return written == target && units.matches(kind == .embed ? "![[" : "[[", at: range.location)
                && units.matches("]]", at: range.end - 2)
        case .markdown:
            guard units[range.location] == (kind == .embed ? Unit.bang : Unit.openBracket),
                units[range.end - 1] == Unit.closeParen,
                before == Unit.openParen || before == Unit.lessThan || before == Unit.greaterThan
                    || Unit.isWhitespace(before),
                after == Unit.closeParen || after == Unit.greaterThan || Unit.isWhitespace(after)
            else { return false }
            return written == target || Link.destination(written, angled: before == Unit.lessThan) == target
        }
    }

    /// What `written` names as the destination of a Markdown link, without its escapes and entities, or nil when it
    /// is not one whole destination. `angled` is for a destination in `<` and `>`.
    static func destination(_ written: String, angled: Bool) -> String? {
        let isPlain = written.utf8.allSatisfy { byte in
            byte >= 0x80 || Unit.isASCIIAlphanumeric(UInt16(byte)) || "-._~/%#".utf8.contains(byte)
        }
        if isPlain, !written.isEmpty { return written }
        let text = angled ? "[x](<\(written)>)" : "[x](\(written))"
        guard let paragraph = Document(parsing: text, options: [.disableSmartOpts]).child(at: 0),
            paragraph.childCount == 1, let link = paragraph.child(at: 0) as? Markdown.Link
        else { return nil }
        return link.destination
    }
}
