import Foundation
import HaloCore

/// The Halo inline syntax both parsers share (design D3): wikilinks and embeds,
/// bare URLs, nested tags, `==highlight==`, footnote references, code spans and
/// block ids. Callers pass segments that are already outside code, HTML and links.
/// Every token stays on one line and ends on a grapheme boundary.
enum HaloInline {
    struct Token: Equatable {
        enum Kind: Equatable {
            case wikilink
            case embed
            case url
            case tag
            case highlight
            case footnoteReference
        }

        var kind: Kind
        var range: NSRange
        var link: Link?
        /// The tag path or the footnote label.
        var text: String?
    }

    /// `inTableRow` says the range is in a table row, where `\|` separates a wikilink's display text.
    static func scan<T: UTF16Text>(
        _ text: T, from start: Int, to end: Int, inTableRow: Bool, into tokens: inout [Token]
    ) {
        var index = start
        while index < end {
            let unit = text[index]
            var token: Token?
            switch unit {
            case Unit.backslash:
                index += 2
                continue
            case Unit.bang, Unit.openBracket:
                if let link = wikilink(text, at: index, limit: end, inTableRow: inTableRow) {
                    token = Token(kind: link.kind == .embed ? .embed : .wikilink, range: link.range, link: link)
                } else if unit == Unit.openBracket, let (label, range) = footnoteReference(text, at: index, limit: end)
                {
                    token = Token(kind: .footnoteReference, range: range, text: label)
                }
            case Unit.hash:
                if let (path, range) = tag(text, at: index, limit: end) {
                    token = Token(kind: .tag, range: range, text: path)
                }
            case Unit.equals:
                if let range = highlight(text, at: index, limit: end) {
                    token = Token(kind: .highlight, range: range)
                }
            default:
                if Unit.isASCIILetter(unit), let link = url(text, at: index, limit: end) {
                    token = Token(kind: .url, range: link.range, link: link)
                }
            }
            if let token {
                tokens.append(token)
                index = token.range.end
            } else {
                index += 1
            }
        }
    }

    // MARK: Wikilinks

    /// `[[target#anchor|display]]` or `![[...]]` at `offset`. In a table row, where a bare `|` splits cells,
    /// `\|` is the display separator (`[[Note\|text]]`, Obsidian's form, add-notes-live-editing D2); every caller
    /// says whether the range is in a table row.
    static func wikilink<T: UTF16Text>(_ text: T, at offset: Int, limit: Int, inTableRow: Bool) -> Link? {
        let isEmbed = text[offset] == Unit.bang
        let open = isEmbed ? offset + 1 : offset
        guard open + 1 < limit, text[open] == Unit.openBracket, text[open + 1] == Unit.openBracket else { return nil }
        if offset > 0, text[offset - 1] == Unit.backslash { return nil }
        let innerStart = open + 2
        // A combining mark on the bracket makes it another character.
        guard !extendsPrevious(text, at: innerStart) else { return nil }
        var close = innerStart
        while true {
            guard close + 1 < limit else { return nil }
            let unit = text[close]
            if Unit.isLineEnd(unit) { return nil }
            if unit == Unit.closeBracket, text[close + 1] == Unit.closeBracket { break }
            if unit == Unit.openBracket, text[close + 1] == Unit.openBracket { return nil }
            close += 1
        }
        let end = close + 2
        guard !extendsPrevious(text, at: end) else { return nil }
        var pipe: Int?
        var separatorStart: Int?
        var hash: Int?
        for index in innerStart..<close {
            let unit = text[index]
            if unit == Unit.pipe {
                pipe = index
                let escaped = inTableRow && index > innerStart && text[index - 1] == Unit.backslash
                separatorStart = escaped ? index - 1 : index
                break
            }
            if unit == Unit.hash, hash == nil { hash = index }
        }
        let targetEnd = hash ?? separatorStart ?? close
        let (targetStart, trimmedTargetEnd) = trim(text, innerStart, targetEnd)
        let target = text.string(NSRange(targetStart, trimmedTargetEnd))
        var anchor: Link.Anchor?
        if let hash {
            let (anchorStart, anchorEnd) = trim(text, hash + 1, separatorStart ?? close)
            if anchorStart < anchorEnd {
                if text[anchorStart] == Unit.caret {
                    let id = text.string(NSRange(anchorStart + 1, anchorEnd))
                    if !id.isEmpty { anchor = .block(id) }
                } else {
                    anchor = .heading(text.string(NSRange(anchorStart, anchorEnd)))
                }
            }
        }
        guard !target.isEmpty || anchor != nil else { return nil }
        let display = pipe.map { text.string(NSRange($0 + 1, close)) }
        return Link(
            kind: isEmbed ? .embed : .link,
            syntax: .wikilink,
            target: target,
            targetKey: noteKey(target),
            anchor: anchor,
            display: display,
            range: NSRange(offset, end),
            targetRange: NSRange(targetStart, trimmedTargetEnd)
        )
    }

    /// `TitleKey` of a note name, ignoring a `.md` extension; nil when empty.
    static func noteKey(_ name: String) -> String? {
        var name = name
        if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        let key = TitleKey.make(name)
        return key.isEmpty ? nil : key
    }

    // MARK: Tags

    /// `#path` at `offset` under Obsidian's rules: after whitespace or at the start,
    /// letters, digits, marks, `_`, `-` and `/`, with at least one non-digit.
    static func tag<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> (String, NSRange)? {
        guard text[offset] == Unit.hash else { return nil }
        if offset > 0, !Unit.isWhitespace(text[offset - 1]) { return nil }
        guard !extendsPrevious(text, at: offset + 1) else { return nil }
        var end = offset + 1
        while end < limit {
            let width = tagUnitWidth(text, at: end, limit: limit)
            if width == 0 { break }
            end += width
        }
        var pathEnd = end
        // A `//` ends the path; trailing slashes are not part of it.
        var index = offset + 1
        while index + 1 < pathEnd {
            if text[index] == Unit.slash, text[index + 1] == Unit.slash {
                pathEnd = index
                break
            }
            index += 1
        }
        while pathEnd > offset + 1, text[pathEnd - 1] == Unit.slash { pathEnd -= 1 }
        guard pathEnd > offset + 1 else { return nil }
        var hasNonDigit = false
        for index in offset + 1..<pathEnd where !Unit.isASCIIDigit(text[index]) {
            hasNonDigit = true
            break
        }
        guard hasNonDigit, !extendsPrevious(text, at: pathEnd) else { return nil }
        return (text.string(NSRange(offset + 1, pathEnd)), NSRange(offset, pathEnd))
    }

    private static func tagUnitWidth<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> Int {
        let unit = text[offset]
        if unit < 0x80 {
            return Unit.isASCIIAlphanumeric(unit) || unit == Unit.underscore || unit == Unit.hyphen
                || unit == Unit.slash ? 1 : 0
        }
        guard let (scalar, width) = scalar(text, at: offset, limit: limit) else { return 0 }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil { return width }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return width
        default: return 0
        }
    }

    // MARK: Highlight

    /// `==text==` at `offset`: non-empty, not starting or ending with whitespace.
    static func highlight<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> NSRange? {
        guard offset + 4 < limit, text[offset] == Unit.equals, text[offset + 1] == Unit.equals else { return nil }
        if offset > 0, text[offset - 1] == Unit.equals { return nil }
        let contentStart = offset + 2
        guard contentStart < limit, !Unit.isWhitespace(text[contentStart]), text[contentStart] != Unit.equals
        else { return nil }
        var index = contentStart + 1
        while index + 1 < limit {
            let unit = text[index]
            if Unit.isLineEnd(unit) { return nil }
            if unit == Unit.equals, text[index + 1] == Unit.equals {
                guard !Unit.isWhitespace(text[index - 1]), !extendsPrevious(text, at: index + 2) else { return nil }
                return NSRange(offset, index + 2)
            }
            index += 1
        }
        return nil
    }

    // MARK: Footnote references

    static func footnoteReference<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> (String, NSRange)? {
        guard offset + 3 < limit, text[offset] == Unit.openBracket, text[offset + 1] == Unit.caret else { return nil }
        if offset > 0, text[offset - 1] == Unit.backslash { return nil }
        var index = offset + 2
        while index < limit {
            let unit = text[index]
            if unit == Unit.closeBracket { break }
            if Unit.isWhitespace(unit) || unit == Unit.openBracket { return nil }
            index += 1
        }
        guard index < limit, index > offset + 2, !extendsPrevious(text, at: index + 1) else { return nil }
        return (text.string(NSRange(offset + 2, index)), NSRange(offset, index + 1))
    }

    // MARK: URLs

    /// A bare `scheme://...` URL at `offset`, without trailing punctuation.
    static func url<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> Link? {
        if offset > 0 {
            let previous = text[offset - 1]
            guard
                Unit.isWhitespace(previous) || previous == Unit.openParen || previous == Unit.star
                    || previous == Unit.underscore || previous == Unit.tilde || previous == Unit.quote
                    || previous == Unit.apostrophe
            else { return nil }
        }
        var index = offset
        while index < limit, index - offset < 33 {
            let unit = text[index]
            guard Unit.isASCIIAlphanumeric(unit) || unit == Unit.plus || unit == Unit.period || unit == Unit.hyphen
            else { break }
            index += 1
        }
        guard index - offset >= 2, index + 3 < limit, text[index] == Unit.colon, text[index + 1] == Unit.slash,
            text[index + 2] == Unit.slash
        else { return nil }
        var end = index + 3
        var openParens = 0
        while end < limit {
            let unit = text[end]
            if Unit.isWhitespace(unit) || unit == Unit.lessThan || unit == Unit.greaterThan || unit == Unit.quote {
                break
            }
            if unit == Unit.openParen { openParens += 1 }
            if unit == Unit.closeParen {
                if openParens == 0 { break }
                openParens -= 1
            }
            end += 1
        }
        while end > index + 3 {
            let unit = text[end - 1]
            if unit == Unit.period || unit == Unit.comma || unit == Unit.colon || unit == 0x3B || unit == Unit.bang
                || unit == Unit.question || unit == Unit.apostrophe
            {
                end -= 1
            } else {
                break
            }
        }
        guard end > index + 3, !extendsPrevious(text, at: end) else { return nil }
        let range = NSRange(offset, end)
        let target = text.string(range)
        return Link(
            kind: .link, syntax: .url, target: target, targetKey: nil, anchor: nil, display: nil,
            range: range, targetRange: range)
    }

    // MARK: Code spans

    /// Backtick code spans in `[start, end)`, CommonMark style: a run of n backticks
    /// closes at the next run of exactly n.
    static func codeSpans<T: UTF16Text>(_ text: T, from start: Int, to end: Int) -> [NSRange] {
        var spans: [NSRange] = []
        var index = start
        while index < end {
            let unit = text[index]
            if unit == Unit.backslash {
                index += 2
                continue
            }
            guard unit == Unit.backtick else {
                index += 1
                continue
            }
            let runStart = index
            while index < end, text[index] == Unit.backtick { index += 1 }
            let length = index - runStart
            var search = index
            var closed = false
            while search < end {
                guard text[search] == Unit.backtick else {
                    search += 1
                    continue
                }
                let closeStart = search
                while search < end, text[search] == Unit.backtick { search += 1 }
                if search - closeStart == length {
                    spans.append(NSRange(runStart, search))
                    index = search
                    closed = true
                    break
                }
            }
            if !closed { index = runStart + length }
        }
        return spans
    }

    // MARK: Block ids

    /// The `^id` at the end of `[start, end)`, after whitespace or at the start.
    static func blockID<T: UTF16Text>(_ text: T, from start: Int, to end: Int) -> NSRange? {
        let trimmed = text.trimmedEnd(start, end)
        var index = trimmed
        while index > start {
            let unit = text[index - 1]
            guard Unit.isASCIIAlphanumeric(unit) || unit == Unit.hyphen else { break }
            index -= 1
        }
        guard index < trimmed, index > start, text[index - 1] == Unit.caret else { return nil }
        let caret = index - 1
        guard caret == start || Unit.isWhitespace(text[caret - 1]) else { return nil }
        return NSRange(caret, trimmed)
    }

    // MARK: Helpers

    static func trim<T: UTF16Text>(_ text: T, _ start: Int, _ end: Int) -> (Int, Int) {
        var low = start
        var high = end
        while low < high, Unit.isSpaceOrTab(text[low]) { low += 1 }
        while high > low, Unit.isSpaceOrTab(text[high - 1]) { high -= 1 }
        return (low, high)
    }

    /// Whether the scalar at `offset` would join the previous grapheme (a combining
    /// mark, a joiner, a variation selector or an emoji modifier), so a token may not
    /// end just before it.
    static func extendsPrevious<T: UTF16Text>(_ text: T, at offset: Int) -> Bool {
        guard offset < text.count, text[offset] >= 0x0300 else { return false }
        guard let (scalar, _) = scalar(text, at: offset, limit: text.count) else { return false }
        let properties = scalar.properties
        if properties.isGraphemeExtend || properties.isEmojiModifier { return true }
        if scalar.value == 0x200D { return true }
        if case .spacingMark = properties.generalCategory { return true }
        return false
    }

    static func scalar<T: UTF16Text>(_ text: T, at offset: Int, limit: Int) -> (Unicode.Scalar, Int)? {
        let unit = text[offset]
        if UTF16.isLeadSurrogate(unit) {
            guard offset + 1 < limit, UTF16.isTrailSurrogate(text[offset + 1]) else { return nil }
            let value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(text[offset + 1]) - 0xDC00)
            return Unicode.Scalar(value).map { ($0, 2) }
        }
        return Unicode.Scalar(unit).map { ($0, 1) }
    }
}
