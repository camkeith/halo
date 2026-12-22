import Foundation

/// The result of an edit Halo makes to note text (design D3: an edit changes only
/// its own bytes). Ranges are UTF-16, as `NSString` and the store's taint runs count.
public struct TextChange: Sendable, Equatable {
    public struct Replacement: Sendable, Equatable {
        /// The replaced range in the original text.
        public var original: NSRange
        /// The range the replacement occupies in `text`.
        public var updated: NSRange
    }

    /// The text after the edit.
    public var text: String
    /// Replacements in source order; nothing outside them changed.
    public var replacements: [Replacement]

    /// The ranges of `text` that differ from the original.
    public var changedRanges: [NSRange] { replacements.map(\.updated) }

    public var isEmpty: Bool { replacements.isEmpty }

    /// Applies non-overlapping edits given against `text`. An edit that overlaps an
    /// earlier one, or that replaces text with itself, is dropped.
    static func applying(_ edits: [(range: NSRange, replacement: String)], to text: String) -> TextChange {
        let source = text as NSString
        var accepted: [(range: NSRange, replacement: String)] = []
        for edit in edits.sorted(by: { $0.range.location < $1.range.location }) {
            if let last = accepted.last, edit.range.location < last.range.end { continue }
            if source.substring(with: edit.range) == edit.replacement { continue }
            accepted.append(edit)
        }
        let result = NSMutableString(string: source)
        for edit in accepted.reversed() { result.replaceCharacters(in: edit.range, with: edit.replacement) }
        var delta = 0
        var replacements: [Replacement] = []
        for edit in accepted {
            let length = edit.replacement.utf16.count
            replacements.append(
                Replacement(
                    original: edit.range, updated: NSRange(location: edit.range.location + delta, length: length)))
            delta += length - edit.range.length
        }
        return TextChange(text: result as String, replacements: replacements)
    }

    /// This change and then `next`, made on its text, as one change of `original`: only what both kept is kept.
    func followed(by next: TextChange, original: String) -> TextChange {
        typealias Kept = (from: Int, to: Int, length: Int)
        // The stretches outside the replacements, the tail included, with where each sits before and after.
        func kept(_ replacements: [Replacement], length: Int) -> [Kept] {
            var result: [Kept] = []
            var from = 0
            var to = 0
            for replacement in replacements {
                result.append((from, to, replacement.original.location - from))
                from = replacement.original.end
                to = replacement.updated.end
            }
            result.append((from, to, length - from))
            return result
        }
        let first = kept(replacements, length: original.utf16.count)
        let second = kept(next.replacements, length: text.utf16.count)
        let result = next.text as NSString
        var edits: [(range: NSRange, replacement: String)] = []
        var from = 0
        var to = 0
        func close(_ original: Int, _ updated: Int) {
            guard original > from || updated > to else { return }
            edits.append((NSRange(from, original), result.substring(with: NSRange(to, updated))))
        }
        var i = 0
        var j = 0
        while i < first.count, j < second.count {
            let start = max(first[i].to, second[j].from)
            let firstEnd = first[i].to + first[i].length
            let secondEnd = second[j].from + second[j].length
            let length = min(firstEnd, secondEnd) - start
            if length > 0 {
                let original = first[i].from + start - first[i].to
                let updated = second[j].to + start - second[j].from
                close(original, updated)
                from = original + length
                to = updated + length
            }
            if firstEnd <= secondEnd { i += 1 } else { j += 1 }
        }
        close(original.utf16.count, result.length)
        return TextChange.applying(edits, to: original)
    }

    /// The one replacement that turns `old` into `new`: the common prefix and suffix
    /// are kept, and neither cuts a surrogate pair.
    public static func difference(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        let a = Array(old.utf16)
        let b = Array(new.utf16)
        guard a != b else { return nil }
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(a[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0, UTF16.isTrailSurrogate(a[a.count - suffix]) { suffix -= 1 }
        let replacement = String(decoding: b[prefix..<(b.count - suffix)], as: UTF16.self)
        return (NSRange(location: prefix, length: a.count - suffix - prefix), replacement)
    }
}
