import HaloCore
import Testing

@testable import HaloPlatform

@Suite @MainActor struct SpellCheckerCommonWordsTests {
    /// A fake spell checker that knows a few words and counts its lookups.
    @MainActor private final class FakeSpeller {
        var lookups: [(word: String, language: String)] = []
        let known: Set<String>
        let languages: [String]

        init(known: Set<String> = ["the", "gate"], languages: [String] = ["en", "de"]) {
            self.known = known
            self.languages = languages
        }

        var lookup: SpellLookup {
            SpellLookup(
                languages: { [languages] in languages },
                isCorrect: { [self] word, language in
                    lookups.append((word, language))
                    return known.contains(word)
                })
        }
    }

    @Test func theLiveSpellCheckerAnswers() {
        let words = SpellCheckerCommonWords()
        let answers = words.answers(for: ["the", "sentry", "gate", "Szaphir", "pgvector"], language: .en)
        #expect(answers.isCommon("the"))
        #expect(answers.isCommon("sentry"))
        #expect(answers.isCommon("gate"))
        #expect(!answers.isCommon("Szaphir"))
        #expect(!answers.isCommon("pgvector"))
    }

    @Test func theSecondCallHitsTheMemo() {
        let speller = FakeSpeller()
        let words = SpellCheckerCommonWords(lookup: speller.lookup)
        let first = words.answers(for: ["the", "Szaphir"], language: .en)
        #expect(speller.lookups.map(\.word).sorted() == ["Szaphir", "szaphir", "the"])
        let second = words.answers(for: ["szaphir", "THE"], language: .en)
        #expect(speller.lookups.count == 3)
        #expect(first == second)
        #expect(!second.isCommon("Szaphir"))
        #expect(second.isCommon("the"))
    }

    @Test func eachCallLooksUpAtMost64NewWords() {
        let speller = FakeSpeller()
        let words = SpellCheckerCommonWords(lookup: speller.lookup)
        let unknown = (0..<100).map { "zq\($0)x" }
        let answers = words.answers(for: unknown, language: .en)
        // Each in lowercase, then with a capital.
        #expect(speller.lookups.count == 128)
        #expect(answers.notCommon.count == 64)
        #expect(unknown.filter(answers.isCommon).count == 36)
        // The next call looks up the rest.
        _ = words.answers(for: unknown, language: .en)
        #expect(speller.lookups.count == 200)
    }

    @Test func aLanguageWithoutASpellCheckerUsesEnglish() {
        let speller = FakeSpeller(languages: ["en_US", "de"])
        let words = SpellCheckerCommonWords(lookup: speller.lookup)
        _ = words.answers(for: ["gate"], language: .bg)
        _ = words.answers(for: ["tor"], language: .de)
        // "tor" is not known in lowercase, so it is asked again with a capital.
        #expect(speller.lookups.map(\.language) == ["en_US", "de", "de"])
    }

    @Test func aWordKnownWithACapitalIsEverydayButNotCommon() {
        let speller = FakeSpeller(known: ["Monday", "iPhone", "gate"])
        let words = SpellCheckerCommonWords(lookup: speller.lookup)
        let answers = words.answers(for: ["monday", "iPhone", "Gate", "Pria"], language: .en)
        #expect(["monday", "MONDAY", "iphone", "gate"].allSatisfy(answers.isEveryday))
        #expect(!answers.isCommon("Monday"))
        #expect(!answers.isEveryday("Pria"))
    }

    @Test func onlyALanguageWithItsOwnCheckerHasOne() {
        let words = SpellCheckerCommonWords(lookup: FakeSpeller(languages: ["en_US", "de"]).lookup)
        #expect(words.hasChecker(for: .en))
        #expect(words.hasChecker(for: .de))
        #expect(!words.hasChecker(for: .sk))
    }

    @Test func memoIsPerLanguage() {
        let speller = FakeSpeller()
        let words = SpellCheckerCommonWords(lookup: speller.lookup)
        _ = words.answers(for: ["gate"], language: .en)
        _ = words.answers(for: ["gate"], language: .de)
        #expect(speller.lookups.count == 2)
    }

    @Test func answersCrossIntoADetachedSnap() async {
        let words = SpellCheckerCommonWords()
        let answers = words.answers(for: ["Szaphirr", "Szaphir"], language: .en)
        let glossary = Glossary(entries: [GlossaryEntry(canonical: "Szaphir")])
        let result = await Task.detached {
            SnapPass.apply("send it to Szaphirr", glossary: glossary, commonWords: answers)
        }.value
        #expect(result.text == "send it to Szaphir")
    }
}
