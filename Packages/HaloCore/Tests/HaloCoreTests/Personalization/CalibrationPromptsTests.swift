import HaloCore
import Testing

@Suite struct CalibrationPromptsTests {
    static let full: [DictationLanguage] = [.en, .de, .fr, .es, .pt, .it, .nl]
    private let five = ["Priya", "kubectl", "Northwind", "pgvector", "Okonkwo"]

    @Test func fiveWordsAreThreeSentencesAndEachWordIsReadOnce() {
        let prompts = CalibrationPrompts.learning(five, language: .en)
        #expect(prompts.map(\.words) == [["Priya", "kubectl"], ["Northwind", "pgvector"], ["Okonkwo"]])
        #expect(prompts[0].text == "Please put Priya and then kubectl on the list.")
    }

    @Test(arguments: 1...5) func aSessionIsTwoOrThreeSentences(_ count: Int) {
        let words = Array(five.prefix(count))
        let prompts = CalibrationPrompts.learning(words, language: .en)
        #expect((2...3).contains(prompts.count))
        #expect(Set(prompts.flatMap(\.words)) == Set(words))
    }

    @Test func oneWordIsReadInTwoDifferentSentences() {
        let prompts = CalibrationPrompts.learning(["Priya"], language: .en)
        #expect(prompts.count == 2)
        #expect(prompts[0] != prompts[1])
    }

    @Test func laterTakesUseOtherSentences() {
        let first = CalibrationPrompts.learning(["Priya"], language: .en)
        let check = CalibrationPrompts.check(["Priya"], language: .en, used: first.count)
        #expect(!first.contains(check))
        #expect(CalibrationPrompts.check(five, language: .en, used: 0).words == ["Priya", "kubectl"])
    }

    @Test func otherLanguagesSayTheWordAlone() {
        for language in DictationLanguage.allCases where !Self.full.contains(language) {
            #expect(!CalibrationPrompts.hasSentences(language))
            let prompts = CalibrationPrompts.learning(["Priya", "kubectl", "Okonkwo"], language: language)
            #expect(prompts.count == 3)
            #expect(prompts.allSatisfy { $0.isWordAlone })
            #expect(CalibrationPrompts.check(five, language: language, used: 3).words == ["Priya"])
        }
    }

    /// Every sentence keeps the rules alignment needs: a slot is never first or last, and reading it as written is
    /// heard as right.
    @Test(arguments: full) func everySentenceAlignsWithItself(_ language: DictationLanguage) {
        for used in 0..<12 {
            for words in [["Priya"], ["Priya", "kubectl"]] {
                let prompt = CalibrationPrompts.check(words, language: language, used: used)
                #expect(prompt.words == words)
                guard case .text(let first) = prompt.pieces.first, case .text(let last) = prompt.pieces.last else {
                    Issue.record("a slot is first or last in \(language)")
                    continue
                }
                #expect(first.contains(where: \.isLetter) && last.contains(where: \.isLetter))
                #expect(!prompt.text.contains("@") && !prompt.text.contains("\u{2014}"))
                let answers = CalibrationAligner.heard(prompt, transcript: prompt.text.lowercased())
                #expect(answers == words.map { _ in .right }, "\(language)")
            }
        }
    }

    @Test func noWordsIsNoPrompts() {
        #expect(CalibrationPrompts.learning([], language: .en).isEmpty)
    }
}
