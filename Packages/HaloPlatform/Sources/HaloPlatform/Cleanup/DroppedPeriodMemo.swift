import Foundation
import HaloCore

/// What Halo remembers after it took a final period, so the next dictation in the same place puts it back
/// (add-writing-styles-and-languages D4).
///
/// It keeps no text: the element it typed into, how many UTF-16 units it measured (at most `limit`), and one
/// in-process hash of those units. The hash is seeded per launch and cannot be turned back into text, so the memo may
/// stay in memory until the next insertion or until Halo quits, including while the owner looks at another app.
public struct DroppedPeriodMemo: Sendable, Equatable {
    /// How many units at the end of the inserted text the memo covers.
    public static let limit = 16

    /// The element the text went into, as `CaretContext.elementToken` spells it.
    public let elementToken: String
    public let units: Int
    public let hash: Int

    /// A memo for text Halo just inserted, or nil when there is nothing to measure.
    public static func make(inserted: String, elementToken: String) -> DroppedPeriodMemo? {
        let tail = Array(inserted.utf16).suffix(limit)
        guard !tail.isEmpty else { return nil }
        return DroppedPeriodMemo(elementToken: elementToken, units: tail.count, hash: digest(Array(tail)))
    }

    /// Whether the next dictation puts the period back: the same element, the same units still at the end of the text
    /// before the caret, and new words that do not start with punctuation of their own.
    public func repairs(context: CaretContext, newText: String) -> Bool {
        guard context.elementToken == elementToken else { return false }
        let before = Array(context.before.utf16)
        guard before.count >= units else { return false }
        guard Self.digest(Array(before.suffix(units))) == hash else { return false }
        guard let first = newText.first(where: { !$0.isWhitespace }) else { return false }
        return !first.isPunctuation && !first.isSymbol
    }

    /// The caret context the cleanup step sees when the period goes back: the words read as if the period were there,
    /// so the casing pass capitalizes the new sentence.
    public func repaired(_ context: CaretContext) -> CaretContext {
        CaretContext(before: context.before + ".", after: context.after, elementToken: context.elementToken)
    }

    private static func digest(_ units: [UInt16]) -> Int {
        var hasher = Hasher()
        for unit in units { hasher.combine(unit) }
        return hasher.finalize()
    }
}
