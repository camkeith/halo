import Foundation

/// Unlinked mentions (design D10): whole-word, case-insensitive occurrences of a note's title or aliases in another
/// note's text, outside code, links, tags and front matter. The store's FTS5 phrase query picks the candidate notes;
/// this pass decides what counts.
public enum MentionFinder {
    /// Non-overlapping occurrences of any of `terms` in `text`, in source order, as UTF-16 ranges. Where two terms
    /// match at one place the longer wins.
    public static func mentions(of terms: [String], in text: String) -> [NSRange] {
        mentions(of: terms, in: text, document: HaloMarkdown.parse(text))
    }

    /// The same pass over an existing parse of `text`.
    public static func mentions(
        of terms: [String], in text: String, document: NoteDocument,
        options: String.CompareOptions = [.caseInsensitive]
    ) -> [NSRange] {
        find(terms, in: text, excluding: excludedRanges(document), options: options)
    }

    /// Whole-word matches in plain prose, such as an original transcript block.
    public static func literalMentions(
        of terms: [String], in text: String, options: String.CompareOptions = [.caseInsensitive]
    ) -> [NSRange] {
        find(terms, in: text, excluding: [], options: options)
    }

    private static func find(
        _ terms: [String], in text: String, excluding excluded: [NSRange], options: String.CompareOptions
    ) -> [NSRange] {
        let source = text as NSString
        var hits: [NSRange] = []
        for term in Set(terms) {
            let needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            var searchStart = 0
            while searchStart < source.length {
                let found = source.range(
                    of: needle, options: options,
                    range: NSRange(location: searchStart, length: source.length - searchStart))
                guard found.location != NSNotFound, found.length > 0 else { break }
                searchStart = found.location + 1
                guard isWholeWord(found, in: source),
                    !excluded.contains(where: { NSIntersectionRange($0, found).length > 0 })
                else { continue }
                hits.append(found)
            }
        }
        hits.sort { ($0.location, -$0.length) < ($1.location, -$1.length) }
        var result: [NSRange] = []
        for hit in hits where result.last.map({ NSMaxRange($0) <= hit.location }) ?? true {
            result.append(hit)
        }
        return result
    }

    /// Front matter, code, links and tags: text that is not prose.
    public static func excludedRanges(_ document: NoteDocument) -> [NSRange] {
        var ranges: [NSRange] = []
        if let frontMatter = document.frontMatter { ranges.append(frontMatter.range) }
        for block in document.blocks {
            if case .codeBlock = block.kind { ranges.append(block.range) }
        }
        ranges += document.spans.filter { $0.kind == .code }.map(\.range)
        ranges += document.links.map(\.range)
        ranges += document.tags.filter { $0.source == .body }.map(\.range)
        return ranges
    }

    /// True when the characters on both sides of `range` are not letters, digits or `_`.
    private static func isWholeWord(_ range: NSRange, in text: NSString) -> Bool {
        if range.location > 0 {
            let before = text.rangeOfComposedCharacterSequence(at: range.location - 1)
            if isWordCharacter(text.substring(with: before)) { return false }
        }
        let end = NSMaxRange(range)
        if end < text.length {
            let after = text.rangeOfComposedCharacterSequence(at: end)
            if isWordCharacter(text.substring(with: after)) { return false }
        }
        return true
    }

    private static func isWordCharacter(_ text: String) -> Bool {
        guard let character = text.first else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }
}
