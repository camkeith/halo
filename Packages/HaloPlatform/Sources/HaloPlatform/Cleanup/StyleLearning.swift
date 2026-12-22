import Foundation
import HaloCore

/// How Halo styled one insertion, kept beside it so that the next read of the same field can say what the owner made
/// of it (add-writing-styles-and-languages D8). It holds no text.
public struct InsertedStyle: Sendable, Equatable {
    public var kind: WritingKind
    public var style: WritingStyle
    public var language: DictationLanguage

    public init(kind: WritingKind, style: WritingStyle, language: DictationLanguage) {
        self.kind = kind
        self.style = style
        self.language = language
    }
}

extension CleanupSettings {
    /// The style of an insertion that can teach a habit, nil when it cannot: no style was applied (cleanup off, or an
    /// app in Keep my wording in), a snippet's own text is in it, or its kind learns nothing.
    public func insertedStyle(
        _ cleaned: CleanedTranscript?, language: DictationLanguage, snippets: Int
    ) -> InsertedStyle? {
        guard let cleaned, snippets == 0, cleaned.route != .none, cleaned.reason != .rulesOnlyApp,
            WritingKind.learning.contains(cleaned.kind)
        else { return nil }
        return InsertedStyle(kind: cleaned.kind, style: writingStyle(for: cleaned.kind), language: language)
    }

    /// Reports the signs in what the owner made of an insertion, read from the same field at the next dictation: what
    /// they changed, and what they left alone. Only codes leave this function.
    public func reportStyle(
        of dictationID: UUID, inserted: String, edited: String, style: InsertedStyle?
    ) {
        guard enabled, let style else { return }
        let signs = learnable(
            StyleSigns.compare(inserted: inserted, edited: edited, style: style.style, language: style.language),
            in: style.kind)
        if !signs.isEmpty { onStyleSigns?(dictationID, style.kind, signs) }
    }

    /// The signs in a correction made in Dictations: only what the owner changed, and nil when there is none.
    public func correctionSigns(
        bundleID: String?, cleaned: String, corrected: String, language: DictationLanguage
    ) -> (kind: WritingKind, signs: [StyleSign])? {
        guard enabled, !CleanupRouting.isRulesOnly(bundleID: bundleID, effectiveList: effectiveRulesOnly) else {
            return nil
        }
        let kind = writingKind(bundleID: bundleID)
        let signs = learnable(
            StyleSigns.compare(
                inserted: cleaned, edited: corrected, style: writingStyle(for: kind), language: language,
                countsUnchanged: false),
            in: kind)
        return signs.isEmpty ? nil : (kind, signs)
    }

    /// The habits that decide a kind's style now: learned, and not overruled by the owner.
    public func habitsInUse(for kind: WritingKind) -> [(trait: StyleTrait, habit: StyleHabits.Habit)] {
        let open = StyleSigns.learnable(kind: kind, choice: choice(for: kind))
        return StyleTrait.allCases.filter(open.contains).compactMap { trait in
            habits.habit(kind, trait).map { (trait, $0) }
        }
    }

    /// Makes one trait of `style` the owner's choice, which no habit overrules: Undo of a habit.
    public func choose(_ trait: StyleTrait, from style: WritingStyle, for kind: WritingKind) {
        switch trait {
        case .finalPeriod: setFinalPeriod(style.finalPeriod, for: kind)
        case .lowercase: setLowercase(style.lowercase, for: kind)
        }
    }

    private func learnable(_ signs: [StyleSign], in kind: WritingKind) -> [StyleSign] {
        let open = StyleSigns.learnable(kind: kind, choice: choice(for: kind))
        return signs.filter { open.contains($0.trait) }
    }
}
