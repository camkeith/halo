import CoreFoundation
import HaloCore

/// The range math of the one caret context read (add-dictation-cleanup D5), pure so it is tested without AX.
extension CaretContext {
    /// At most this many UTF-16 units before the caret.
    public static let beforeLimit = 16
    /// At most this many UTF-16 units after the caret.
    public static let afterLimit = 8

    /// The ranges to read around an empty selection in a field of `length` UTF-16 units: `before` ends at the caret
    /// and holds at most 16 units, `after` starts at the caret and holds at most 8. Nil for a non-empty selection or
    /// a range outside the field.
    public static func ranges(selection: CFRange, length: Int) -> (before: CFRange, after: CFRange)? {
        guard selection.length == 0, selection.location >= 0, length >= 0, selection.location <= length else {
            return nil
        }
        let caret = selection.location
        let start = max(0, caret - beforeLimit)
        return (
            CFRange(location: start, length: caret - start),
            CFRange(location: caret, length: min(afterLimit, length - caret))
        )
    }

    /// The units read for `before`, without a low surrogate at the start whose high half lies outside the range: the
    /// range's start moves inward by one unit, so an emoji is never split.
    public static func beforeText(_ units: [UInt16]) -> String {
        let trimmed = units.first.map(UTF16.isTrailSurrogate) == true ? Array(units.dropFirst()) : units
        return String(decoding: trimmed, as: UTF16.self)
    }

    /// The units read for `after`, without a high surrogate at the end whose low half lies outside the range.
    public static func afterText(_ units: [UInt16]) -> String {
        let trimmed = units.last.map(UTF16.isLeadSurrogate) == true ? Array(units.dropLast()) : units
        return String(decoding: trimmed, as: UTF16.self)
    }
}
