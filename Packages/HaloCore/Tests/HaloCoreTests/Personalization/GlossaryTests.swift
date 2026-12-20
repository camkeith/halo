import HaloCore
import Testing

@Suite struct GlossaryTests {
    @Test func exactLookupByFold() {
        let glossary = Glossary(entries: [GlossaryEntry(canonical: "pgvector"), GlossaryEntry(canonical: "Joaquín")])
        #expect(glossary.entries(forFold: "pgvector").map(\.canonical) == ["pgvector"])
        #expect(glossary.entries(forFold: TermFold.match("joaquin")).map(\.canonical) == ["Joaquín"])
        #expect(glossary.entries(forFold: "nothing").isEmpty)
    }

    @Test func aliasLookupByFold() {
        let szaphir = GlossaryEntry(
            canonical: "Szaphir", aliases: [GlossaryAlias(text: "Sa feer", source: .manual)])
        let glossary = Glossary(entries: [szaphir])
        let matches = glossary.aliasMatches(forFold: "safeer")
        #expect(matches.count == 1)
        #expect(matches.first?.entry.canonical == "Szaphir")
        #expect(matches.first?.alias.source == .manual)
    }

    @Test func candidatesStayInTheLengthWindow() {
        let entries = ["Al", "Sandra", "Sabrina", "Salvatore", "Saskatchewanite"].map { GlossaryEntry(canonical: $0) }
        let glossary = Glossary(entries: entries)
        let found = glossary.candidates(forFold: "sabrine").map(\.canonical)
        #expect(found.contains("Sabrina"))
        #expect(found.contains("Sandra"))
        #expect(!found.contains("Al"))
        #expect(!found.contains("Saskatchewanite"))
        for entry in glossary.candidates(forFold: "abcdefg") {
            let ratio = 7.0 / Double(entry.matchFold.count)
            #expect(Glossary.lengthRatio.contains(ratio))
        }
    }

    @Test func candidatesShareAFirstLetterOfFoldOrMetaphone() {
        let glossary = Glossary(entries: ["Philippa", "Filippa", "Marianne"].map { GlossaryEntry(canonical: $0) })
        let found = glossary.candidates(forFold: "filipa").map(\.canonical)
        #expect(found.contains("Filippa"))
        #expect(found.contains("Philippa"))
        #expect(!found.contains("Marianne"))
    }

    @Test func emptyMatchFoldIsNeverACandidate() {
        let glossary = Glossary(entries: [GlossaryEntry(canonical: "Иван")])
        #expect(glossary.entries.count == 1)
        #expect(glossary.candidates(forFold: "ivan").isEmpty)
        #expect(glossary.entries(forFold: "").isEmpty)
    }

    @Test func addingScreenNamesKeepsTheDictionary() {
        let glossary = Glossary(
            entries: [GlossaryEntry(canonical: "pgvector", starred: true)],
            tombstones: [TombstonePair(spanFold: "a", termFold: "b")])
        let session = glossary.adding(screenNames: ["Oluwaseun", "PG Vector", "oluwaseun", "Cameron Gallagher"])
        #expect(session.entries.map(\.canonical) == ["pgvector", "Oluwaseun", "Cameron Gallagher"])
        #expect(session.entries.map(\.source) == [.dictionary, .screen, .screen])
        #expect(session.entries.first?.starred == true)
        #expect(session.isTombstoned(spanFold: "a", termFold: "b"))
        #expect(glossary.entries.count == 1)
    }

    @Test func emptiness() {
        #expect(Glossary.empty.isEmpty)
        #expect(!Glossary(entries: [GlossaryEntry(canonical: "x")]).isEmpty)
    }
}

@Suite struct CommonWordsTests {
    @Test func unknownWordsAreCommon() {
        let words = CommonWords(notCommon: ["szaphir"])
        #expect(!words.isCommon("Szaphir"))
        #expect(!words.isCommon("SZAPHIR"))
        #expect(words.isCommon("table"))
        #expect(words.isCommon("Zyxwvut"))
    }

    @Test func merging() {
        let merged = CommonWords(notCommon: ["szaphir"]).merging(CommonWords(notCommon: ["Eoin"]))
        #expect(!merged.isCommon("szaphir"))
        #expect(!merged.isCommon("eoin"))
        #expect(merged.isCommon("the"))
    }

    @Test func readsOffTheMainActor() async {
        let words = CommonWords(notCommon: ["pgvector"])
        let answer = await Task.detached { words.isCommon("pgvector") }.value
        #expect(answer == false)
    }
}
