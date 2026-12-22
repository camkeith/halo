import Foundation
import HaloCore
import Testing

/// Signs and habits of writing style (add-writing-styles-and-languages D8).
@Suite struct StyleSignsTests {
    private static let workChat = WritingStyle.defaults(for: .workChat)
    private static let email = WritingStyle.defaults(for: .email)
    private static let personal = WritingStyle.defaults(for: .personal)

    private func signs(
        _ inserted: String, _ edited: String, _ style: WritingStyle = StyleSignsTests.email,
        language: DictationLanguage = .en, countsUnchanged: Bool = true
    ) -> [StyleTrait: StyleSignValue] {
        let signs = StyleSigns.compare(
            inserted: inserted, edited: edited, style: style, language: language, countsUnchanged: countsUnchanged)
        #expect(Set(signs.map(\.trait)).count == signs.count, "one sign per trait")
        return Dictionary(signs.map { ($0.trait, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Final period

    @Test func removingOrAddingThePeriodIsASign() {
        #expect(signs("Jon has the deck.", "Jon has the deck")[.finalPeriod] == .never)
        #expect(signs("Jon has the deck", "Jon has the deck.", Self.workChat)[.finalPeriod] == .keep)
        #expect(signs(" Jon has the deck.", "Jon has the deck \n")[.finalPeriod] == .never)
    }

    @Test func aTextLeftAloneSpeaksForTheStyleInUse() {
        #expect(signs("Jon has the deck.", "Jon has the deck.")[.finalPeriod] == .keep)
        #expect(signs("Jon has the deck", "Jon has the deck", Self.personal)[.finalPeriod] == .never)
        #expect(signs("Jon has the deck", "Jon has the deck", Self.workChat)[.finalPeriod] == .longer)
        let two = "Jon has the deck. Cameron read it."
        #expect(signs(two, two, Self.workChat)[.finalPeriod] == .longer)
    }

    /// A text that does not show the style in use says nothing: no period under "keep it" is the engine's doing.
    @Test func aTextLeftAloneThatDoesNotShowTheStyleSaysNothing() {
        #expect(signs("Jon has the deck", "Jon has the deck")[.finalPeriod] == nil)
        #expect(signs("Jon has the deck.", "Jon has the deck.", Self.personal)[.finalPeriod] == nil)
        #expect(signs("Jon has the deck.", "Jon has the deck.", Self.workChat)[.finalPeriod] == nil)
    }

    @Test(arguments: [
        ("Has Jon the deck?", "Has Jon the deck?"), ("Watch out!", "Watch out"), ("Well\u{2026}", "Well"),
        ("Wait...", "Wait"), ("Bring milk, bread, etc.", "Bring milk, bread, etc"), ("Jon has it:", "Jon has it."),
        ("\"Jon has it.\"", "\"Jon has it\""),
    ])
    func otherEndingsGiveNoPeriodSign(inserted: String, edited: String) {
        #expect(signs(inserted, edited)[.finalPeriod] == nil)
    }

    // MARK: Capitals

    @Test func changingTheSentenceStartIsASign() {
        #expect(signs("The deck is in.", "the deck is in.")[.lowercase] == .on)
        #expect(signs("the deck is in", "The deck is in", Self.personal)[.lowercase] == .off)
        #expect(signs("The deck is in. It is long.", "the deck is in. it is long.")[.lowercase] == .on)
    }

    @Test func onlyEverySentenceStartTogetherIsASign() {
        #expect(signs("The deck is in. It is long.", "the deck is in. It is long.")[.lowercase] == nil)
    }

    @Test func theCapitalsLeftAloneSpeakForTheStyleInUse() {
        #expect(signs("The deck is in.", "The deck is in.")[.lowercase] == .off)
        let casual = WritingStyle(preset: .casual, finalPeriod: .never, lowercase: true)
        #expect(signs("the deck is in", "the deck is in", casual)[.lowercase] == .on)
        // A continuation after the owner's own words starts in lowercase whatever the style.
        #expect(signs("the deck is in.", "the deck is in.")[.lowercase] == nil)
    }

    @Test(arguments: [
        ("I think so.", "i think so."), ("NASA called.", "nasa called."), ("cameron is in.", "Cameron is in."),
        ("Parakeet heard it.", "parakeet heard it."), ("5 decks are in.", "5 Decks are in."),
        ("The deck is in.", "THE deck is in."),
    ])
    func iNamesAndAcronymsGiveNoCapitalSign(inserted: String, edited: String) {
        #expect(signs(inserted, edited, countsUnchanged: false)[.lowercase] == nil)
    }

    @Test func aLanguageWithoutAWordListGivesNoCapitalSign() {
        #expect(signs("Das Deck ist da.", "das Deck ist da.", language: .de)[.lowercase] == nil)
        #expect(signs("Das Deck ist da.", "Das Deck ist da", language: .de)[.finalPeriod] == .never)
        #expect(signs("La presentación está lista.", "la presentación está lista.", language: .es)[.lowercase] == .on)
    }

    /// A style changes nothing in Japanese and Chinese, so their texts say nothing about one.
    @Test(arguments: [DictationLanguage.ja, .zh])
    func aLanguageNoStyleReachesGivesNoSign(language: DictationLanguage) {
        #expect(signs("Zoom", "Zoom", Self.personal, language: language).isEmpty)
        #expect(signs("The deck is in", "the deck is in.", Self.personal, language: language).isEmpty)
    }

    // MARK: Words

    @Test(arguments: [
        "Cameron has the deck", "Jon has the deck and the notes", "Jon", "", "   ", "Jon has the deck. And the notes",
        "has Jon the deck", "Completely other words here",
    ])
    func otherWordsGiveNoSign(edited: String) {
        // One respelled word of four is a spelling fix; everything else is a rewording.
        let expected: [StyleTrait: StyleSignValue] = edited == "Cameron has the deck" ? [.finalPeriod: .never] : [:]
        #expect(signs("Jon has the deck.", edited) == expected)
    }

    @Test func aSpellingFixAndAPeriodAreStillASign() {
        #expect(signs("I sent it to Aoiffe today.", "I sent it to Aoife today")[.finalPeriod] == .never)
        // Four of eight words replaced is not a spelling fix.
        #expect(signs("one two three four five six seven eight.", "a b c d five six seven eight").isEmpty)
    }

    @Test func theRepairedPeriodChangesNothing() {
        // The insertion carries the "." that Halo put back, and the field shows it at the end of the earlier message.
        #expect(
            signs(". The deck is in", ". The deck is in", Self.personal) == [.finalPeriod: .never, .lowercase: .off])
        #expect(signs(". The deck is in", "The deck is in.", Self.personal)[.finalPeriod] == .keep)
    }

    @Test func aCorrectionSpeaksOnlyForWhatItChanged() {
        #expect(signs("The deck is in.", "The deck is in.", countsUnchanged: false).isEmpty)
        #expect(signs("The deck is in.", "The deck is in", countsUnchanged: false) == [.finalPeriod: .never])
    }

    @Test(arguments: [
        "", " ", ".", "\u{1F600}", "https://example.com/a.b", "`let x = 1`", "\u{4ECA}\u{65E5}\u{306F}\u{3002}",
    ])
    func anyTextIsSafe(text: String) {
        for style in WritingKind.allCases.map(WritingStyle.defaults(for:)) {
            _ = signs(text, text, style)
            _ = signs(text, "", style)
            _ = signs("", text, style)
        }
    }

    // MARK: What may be learned

    @Test func onlyUnsetTraitsOfNamedKindsAreLearned() {
        #expect(StyleSigns.learnable(kind: .workChat, choice: nil) == [.finalPeriod, .lowercase])
        #expect(StyleSigns.learnable(kind: .workChat, choice: StyleChoice(preset: .casual)).count == 2)
        #expect(StyleSigns.learnable(kind: .workChat, choice: StyleChoice(finalPeriod: .never)) == [.lowercase])
        #expect(StyleSigns.learnable(kind: .email, choice: StyleChoice(lowercase: false)) == [.finalPeriod])
        #expect(StyleSigns.learnable(kind: .personal, choice: StyleChoice(preset: .veryCasual)).isEmpty)
        #expect(StyleSigns.learnable(kind: .other, choice: nil).isEmpty)
    }

    // MARK: Habits

    /// Signs, newest first, one letter per value with its day.
    private func habits(
        _ kind: WritingKind, _ trait: StyleTrait, _ signs: [(StyleSignValue, String)]
    ) -> StyleHabits {
        StyleHabits(signs: signs.map { RecordedStyleSign(kind: kind, trait: trait, value: $0.0, day: $0.1) })
    }

    @Test func aHabitNeedsThreeOfFiveOnTwoDays() {
        #expect(
            habits(
                .workChat, .finalPeriod, [(.keep, "2"), (.longer, "2"), (.keep, "1"), (.longer, "1"), (.longer, "1")]
            )
            .isEmpty)
        #expect(habits(.workChat, .finalPeriod, [(.keep, "1"), (.keep, "1"), (.keep, "1")]).isEmpty)
        #expect(habits(.workChat, .finalPeriod, [(.keep, "2"), (.keep, "1")]).isEmpty)
        let formed = habits(
            .workChat, .finalPeriod, [(.keep, "2"), (.longer, "2"), (.keep, "1"), (.longer, "1"), (.keep, "1")])
        #expect(formed.habit(.workChat, .finalPeriod) == .init(value: .keep, count: 3, of: 5))
        #expect(formed.habit(.email, .finalPeriod) == nil)
        #expect(formed.habit(.workChat, .lowercase) == nil)
    }

    @Test func onlyTheNewestFiveCount() {
        let old = Array(repeating: (StyleSignValue.never, "1"), count: 4) + [(.never, "2")]
        let new: [(StyleSignValue, String)] = [(.keep, "4"), (.keep, "3"), (.keep, "3")]
        #expect(habits(.workChat, .finalPeriod, new + old).habit(.workChat, .finalPeriod)?.value == .keep)
        #expect(habits(.workChat, .finalPeriod, old).habit(.workChat, .finalPeriod)?.value == .never)
    }

    /// Five untouched messages on five days: Halo's own output never teaches it anything.
    @Test func textLeftAloneNeverStartsAHabit() {
        for kind in WritingKind.learning {
            let style = WritingStyle.defaults(for: kind)
            let days = ["5", "4", "3", "2", "1"]
            let period = habits(kind, .finalPeriod, days.map { (StyleSignValue(style.finalPeriod), $0) })
            let capitals = habits(kind, .lowercase, days.map { (StyleSignValue(lowercase: style.lowercase), $0) })
            #expect(period.isEmpty && capitals.isEmpty)
        }
    }

    /// Restore Defaults can clear a kind as soon as it has a sign, long before the signs are a habit.
    @Test func aKindWithASignIsKnownBeforeItHasAHabit() {
        let one = habits(.workChat, .finalPeriod, [(.keep, "1")])
        #expect(one.isEmpty)
        #expect(one.hasSigns(.workChat) && !one.hasSigns(.email))
        #expect(!StyleHabits.none.hasSigns(.workChat))
    }

    @Test func everywhereElseHasNoHabits() {
        #expect(habits(.other, .finalPeriod, [(.never, "3"), (.never, "2"), (.never, "1")]).isEmpty)
    }

    @Test func aHabitStandsBetweenTheChoiceAndTheDefault() {
        let never = habits(.workChat, .finalPeriod, [(.never, "2"), (.never, "1"), (.never, "1")])
        #expect(WritingStyle.resolve(kind: .workChat, choice: nil, habits: never).finalPeriod == .never)
        #expect(WritingStyle.resolve(kind: .email, choice: nil, habits: never) == Self.email)
        let chosen = StyleChoice(finalPeriod: .keep)
        #expect(WritingStyle.resolve(kind: .workChat, choice: chosen, habits: never).finalPeriod == .keep)
        // Another field's choice leaves the habit.
        let casual = StyleChoice(preset: .casual)
        #expect(WritingStyle.resolve(kind: .workChat, choice: casual, habits: never).finalPeriod == .never)
        let lower = habits(.personal, .lowercase, [(.on, "2"), (.on, "1"), (.on, "1")])
        #expect(WritingStyle.resolve(kind: .personal, choice: nil, habits: lower).lowercase)
        #expect(
            WritingStyle.resolve(kind: .workChat, choice: StyleChoice(preset: .veryCasual), habits: never)
                == WritingStyle.forced(by: .veryCasual))
    }

    // MARK: Logs

    @Test func theLogLinesHoldCodesOnly() {
        #expect(PersonalizationLogLine.styleSigns(added: 2) == "style signs added=2")
        #expect(
            PersonalizationLogLine.styleHabit(.workChat, StyleSign(trait: .finalPeriod, value: .keep))
                == "style habit kind=workChat trait=finalPeriod value=keep")
    }
}
