import HaloCore
import Testing

/// Speaking words (add-speech-timing D5, spec "Speaking words count").
@Suite struct SpeakingWordsTests {
    @Test(arguments: [
        ("Send the draft to Cameron by Friday, okay?", DictationLanguage.en, 8),
        ("I'll meet you at 3:30 in room 2026.", .en, 12),
        ("We sold 1,250 units, up 3.5 percent, in Q3.", .en, 15),
        ("Ich schicke dir den Entwurf bis Freitag.", .de, 7),
        ("Das kostet 2026 Euro.", .de, 4),
        ("明日の会議は十時からです。", .ja, 8),
        ("我们明天上午十点开会。", .zh, 5),
        ("", .en, 0),
        ("   ", .en, 0),
        ("call 5551234567 now", .en, 12),
    ])
    func countsTheSpokenWords(_ text: String, _ language: DictationLanguage, _ expected: Int) {
        #expect(SpeakingWords.count(text, language: language) == expected)
    }

    @Test(arguments: [
        ("1\u{202F}000,5", DictationLanguage.fr, 3),
        ("1\u{00A0}000", .sv, 1),
        ("1\u{202F}234\u{202F}567\u{202F}890", .fr, 10),
        ("1 000", .fr, 2),
        ("1\u{202F}50", .fr, 2),
    ])
    func countsLocalizedDigitGroups(_ text: String, _ language: DictationLanguage, _ expected: Int) {
        #expect(SpeakingWords.count(text, language: language) == expected)
    }

    @Test func theSameInputGivesTheSameCount() {
        let text = "We sold 1,250 units, up 3.5 percent, in Q3."
        #expect(SpeakingWords.count(text, language: .en) == SpeakingWords.count(text, language: .en))
    }
}
