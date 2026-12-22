import Foundation

/// What Halo can learn about one kind of writing (add-writing-styles-and-languages D8). Punctuation and capitals only:
/// a habit can never put a word in the text.
public enum StyleTrait: String, Codable, Sendable, CaseIterable {
    case finalPeriod, lowercase
}

/// What one edit, or a text left alone, says about a trait. `longer` is only ever a text left alone in a style that
/// already works that way.
public enum StyleSignValue: String, Codable, Sendable, CaseIterable {
    case keep, longer, never, on, off

    public init(_ period: FinalPeriod) {
        switch period {
        case .keep: self = .keep
        case .longer: self = .longer
        case .never: self = .never
        }
    }

    public init(lowercase: Bool) { self = lowercase ? .on : .off }

    public var finalPeriod: FinalPeriod? {
        switch self {
        case .keep: .keep
        case .longer: .longer
        case .never: .never
        case .on, .off: nil
        }
    }

    public var lowercase: Bool? {
        switch self {
        case .on: true
        case .off: false
        case .keep, .longer, .never: nil
        }
    }
}

public struct StyleSign: Sendable, Equatable {
    public var trait: StyleTrait
    public var value: StyleSignValue

    public init(trait: StyleTrait, value: StyleSignValue) {
        self.trait = trait
        self.value = value
    }
}

/// Reads signs from text Halo wrote and what the owner made of it (D8). Pure: it reads nothing and logs nothing, and
/// what it returns holds no text.
public enum StyleSigns {
    /// How many words may differ, as a spelling fix may (`LearnRules`).
    static let maximumChangedWords = LearnRules.maximumPairs

    /// At most one sign per trait, and none when the words are not the same: a rewording says nothing about style. None
    /// either in a language no style reaches.
    ///
    /// - Parameters:
    ///   - style: the style in use when Halo wrote the text. A text left alone is a sign for it, and only where that
    ///     style shows in the text.
    ///   - countsUnchanged: false for Correct… in Dictations, which speaks only for what the owner changed.
    public static func compare(
        inserted: String, edited: String, style: WritingStyle, language: DictationLanguage,
        countsUnchanged: Bool = true
    ) -> [StyleSign] {
        guard StyleReach(language) != .none else { return [] }
        let before = inserted.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = Self.words(before)
        let editedWords = Self.words(after)
        guard sameWords(words, editedWords) else { return [] }
        let period = periodSign(before, after, words: words.count, style: style, countsUnchanged: countsUnchanged)
        let capitals = capitalSign(
            words, editedWords, style: style, language: language, countsUnchanged: countsUnchanged)
        return [
            period.map { StyleSign(trait: .finalPeriod, value: $0) },
            capitals.map { StyleSign(trait: .lowercase, value: $0) },
        ].compactMap { $0 }
    }

    /// The traits that may collect signs: none for Everywhere else, which mixes unrelated apps, none under Very casual,
    /// which sets both, and never one the owner chose.
    public static func learnable(kind: WritingKind, choice: StyleChoice?) -> Set<StyleTrait> {
        guard WritingKind.learning.contains(kind) else { return [] }
        let preset = choice?.preset ?? WritingStyle.defaults(for: kind).preset
        guard WritingStyle.forced(by: preset) == nil else { return [] }
        var traits = Set(StyleTrait.allCases)
        if choice?.finalPeriod != nil { traits.remove(.finalPeriod) }
        if choice?.lowercase != nil { traits.remove(.lowercase) }
        return traits
    }

    // MARK: Final period

    private enum Ending { case period, bare }

    /// How a text ends, or nil when it says nothing about a final period: "?", "!", an ellipsis, a colon, a quote, an
    /// abbreviation, no words at all.
    private static func ending(_ text: String) -> Ending? {
        guard let last = text.last else { return nil }
        if last == "." {
            // The same test that decides whether a period may come off, so an abbreviation's own never counts.
            return StyleFinisher.drops(text, finalPeriod: .never, after: nil) ? .period : nil
        }
        return last.isLetter || last.isNumber || last == ")" ? .bare : nil
    }

    private static func periodSign(
        _ before: String, _ after: String, words: Int, style: WritingStyle, countsUnchanged: Bool
    ) -> StyleSignValue? {
        guard let old = ending(before), let new = ending(after) else { return nil }
        switch (old, new) {
        case (.period, .bare): return .never
        case (.bare, .period): return .keep
        case (.period, .period), (.bare, .bare):
            guard countsUnchanged else { return nil }
            // Left alone counts for the style in use, and only when the text shows it: a text without a period under
            // "keep it" is the speech engine's doing.
            let withPeriod = old == .period ? before : before + "."
            let dropped = StyleFinisher.drops(withPeriod, finalPeriod: style.finalPeriod, after: nil)
            return dropped == (old == .bare) ? StyleSignValue(style.finalPeriod) : nil
        }
    }

    // MARK: Capitals at sentence starts

    private struct Word {
        var text: String
        var startsSentence: Bool
    }

    /// The sign of the sentence starts that are common words. "I", names and acronyms keep their capital in every
    /// style, so they say nothing, and starts that disagree say nothing either.
    private static func capitalSign(
        _ before: [Word], _ after: [Word], style: WritingStyle, language: DictationLanguage, countsUnchanged: Bool
    ) -> StyleSignValue? {
        let common = CasingPass.commonStartWords(language)
        var signs: Set<Bool> = []
        var changed = false
        for (old, new) in zip(before, after) where old.startsSentence && new.startsSentence {
            guard common.contains(old.text.lowercased()), common.contains(new.text.lowercased()),
                let was = old.text.first?.isUppercase, let now = new.text.first?.isUppercase,
                !new.text.dropFirst().contains(where: \.isUppercase)
            else { continue }
            if was != now { changed = true }
            signs.insert(!now)
        }
        guard signs.count == 1, let lowercase = signs.first else { return nil }
        if changed { return StyleSignValue(lowercase: lowercase) }
        guard countsUnchanged, lowercase == style.lowercase else { return nil }
        return StyleSignValue(lowercase: lowercase)
    }

    // MARK: Words

    private static func words(_ text: String) -> [Word] {
        var previousEnd = text.startIndex
        return SnapTokenizer.tokens(text, mergingLetters: false).enumerated().map { index, token in
            let gap = text[previousEnd..<token.range.lowerBound]
            previousEnd = token.range.upperBound
            return Word(
                text: String(text[token.range]),
                startsSentence: index == 0 || gap.contains { $0.isNewline || ".!?\u{2026}".contains($0) })
        }
    }

    /// The same words, or a few of them respelled.
    private static func sameWords(_ before: [Word], _ after: [Word]) -> Bool {
        guard !before.isEmpty, before.count == after.count else { return false }
        let changed = zip(before, after).map { (TermFold.match($0.text), TermFold.match($1.text)) }.filter { $0 != $1 }
        // A word that only moved is a rewording, not a respelling.
        guard Set(changed.map(\.0)).isDisjoint(with: changed.map(\.1)) else { return false }
        return changed.count <= maximumChangedWords && changed.count * 2 <= before.count
    }
}

/// One stored sign: a code, a day and nothing the owner wrote (D9).
public struct RecordedStyleSign: Sendable, Equatable {
    public var kind: WritingKind
    public var trait: StyleTrait
    public var value: StyleSignValue
    /// The local day, "2026-12-21".
    public var day: String

    public init(kind: WritingKind, trait: StyleTrait, value: StyleSignValue, day: String) {
        self.kind = kind
        self.trait = trait
        self.value = value
        self.day = day
    }
}

/// The habits the newest signs add up to (D8). Computed, never stored, so deleting the dictations behind a habit
/// removes it.
public struct StyleHabits: Sendable, Equatable {
    public struct Habit: Sendable, Equatable {
        public var value: StyleSignValue
        /// How many of the newest `of` signs agree.
        public var count: Int
        public var of: Int

        public init(value: StyleSignValue, count: Int, of: Int) {
            self.value = value
            self.count = count
            self.of = of
        }
    }

    /// The newest signs a habit is read from, how many must agree, and from how many days.
    public static let window = 5
    public static let agreement = 3
    public static let days = 2

    public static let none = StyleHabits(signs: [])

    private struct Key: Hashable, Sendable {
        var kind: WritingKind
        var trait: StyleTrait
    }

    private var habits: [Key: Habit] = [:]
    /// The kinds with at least one sign, which Restore Defaults forgets even before they add up to a habit.
    private var signed: Set<WritingKind> = []

    /// `signs`, newest first.
    public init(signs: [RecordedStyleSign]) {
        signed = Set(signs.map(\.kind))
        for (key, all) in Dictionary(grouping: signs, by: { Key(kind: $0.kind, trait: $0.trait) }) {
            guard WritingKind.learning.contains(key.kind) else { continue }
            let newest = all.prefix(Self.window)
            for (value, agreeing) in Dictionary(grouping: newest, by: \.value)
            where agreeing.count >= Self.agreement && Set(agreeing.map(\.day)).count >= Self.days
                && value != Self.defaultValue(key.kind, key.trait)
            {
                habits[key] = Habit(value: value, count: agreeing.count, of: newest.count)
            }
        }
    }

    public var isEmpty: Bool { habits.isEmpty }

    public func hasSigns(_ kind: WritingKind) -> Bool { signed.contains(kind) }

    public func habit(_ kind: WritingKind, _ trait: StyleTrait) -> Habit? { habits[Key(kind: kind, trait: trait)] }

    static func defaultValue(_ kind: WritingKind, _ trait: StyleTrait) -> StyleSignValue {
        let style = WritingStyle.defaults(for: kind)
        switch trait {
        case .finalPeriod: return StyleSignValue(style.finalPeriod)
        case .lowercase: return StyleSignValue(lowercase: style.lowercase)
        }
    }
}
