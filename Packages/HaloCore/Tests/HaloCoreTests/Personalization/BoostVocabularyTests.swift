import Foundation
import HaloCore
import Testing

@Suite struct BoostVocabularyTests {
    private let glossary = Glossary(entries: [
        GlossaryEntry(canonical: "Siobhan"), GlossaryEntry(canonical: "pgvector"),
    ])

    @Test func englishOnly() {
        #expect(BoostVocabulary.make(glossary: glossary, language: .de).isEmpty)
        #expect(BoostVocabulary.make(glossary: glossary, language: .ja).isEmpty)
        #expect(BoostVocabulary.make(glossary: glossary, language: .en).map(\.text) == ["Siobhan", "pgvector"])
    }

    @Test func emptyOrScreenOnlyGlossarySendsNothing() {
        #expect(BoostVocabulary.make(glossary: .empty, language: .en).isEmpty)
        let screen = Glossary.empty.adding(screenNames: ["Oluwaseun", "Siobhan Gallagher"])
        #expect(BoostVocabulary.make(glossary: screen, language: .en).isEmpty)
    }

    @Test func orderAndCaps() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var entries: [GlossaryEntry] = []
        for index in 0..<80 {
            entries.append(
                GlossaryEntry(
                    canonical: "Term\(index)", starred: [10, 20, 30].contains(index),
                    lastUsed: index == 70 ? now : index == 71 ? now.addingTimeInterval(-60) : nil))
        }
        let session = Glossary(entries: entries).adding(screenNames: ["Oluwaseun", "Eoin"])
        let terms = BoostVocabulary.make(glossary: session, language: .en).map(\.text)
        #expect(terms.count == BoostVocabulary.maximumTerms)
        #expect(Array(terms.prefix(7)) == ["Oluwaseun", "Eoin", "Term10", "Term20", "Term30", "Term70", "Term71"])
        #expect(terms[7] == "Term0")
    }

    @Test func aliasesAreCappedAndFolded() {
        let aliases = (0..<12).map { GlossaryAlias(text: "Shivón\($0)", source: .learned, learnedVia: .field) }
        let entry = GlossaryEntry(canonical: "Siobhan", aliases: aliases + [GlossaryAlias(text: "x", source: .manual)])
        let terms = BoostVocabulary.make(glossary: Glossary(entries: [entry]), language: .en)
        #expect(terms.first?.aliases.count == BoostVocabulary.maximumAliases)
        #expect(terms.first?.aliases.first == "Shivon0")
    }

    @Test func shortAccentedAndNonLatinTerms() {
        let entries = ["Al", "Q3", "Joaquín", "Иван", "Пётр Smith"].map { GlossaryEntry(canonical: $0) }
        let terms = BoostVocabulary.make(glossary: Glossary(entries: entries), language: .en).map(\.text)
        #expect(terms == ["Joaquin"])
    }
}
