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
