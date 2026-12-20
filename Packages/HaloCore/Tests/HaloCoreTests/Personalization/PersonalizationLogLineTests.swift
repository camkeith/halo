import Foundation
import HaloCore
import Testing

@Suite struct PersonalizationLogLineTests {
    @Test func exactStrings() {
        #expect(PersonalizationLogLine.boostReady(terms: 12, milliseconds: 41) == "boost ready terms=12 ms=41")
        #expect(
            PersonalizationLogLine.boostResult(replacements: 2, milliseconds: 27) == "boost result replacements=2 ms=27"
        )
        #expect(PersonalizationLogLine.boostSkipped(.late) == "boost skipped reason=late")
        #expect(PersonalizationLogLine.boostSkipped(.notReady) == "boost skipped reason=notReady")
        #expect(PersonalizationLogLine.boostSkipped(.language) == "boost skipped reason=language")
        #expect(
            PersonalizationLogLine.rebuild(entries: 40, aliases: 7, milliseconds: 3)
                == "personalization rebuild entries=40 aliases=7 ms=3")
        #expect(PersonalizationLogLine.learned(pairs: 2) == "personalization learned pairs=2")
        #expect(PersonalizationLogLine.imported(added: 117, skipped: 3) == "personalization import added=117 skipped=3")
        #expect(
            PersonalizationLogLine.calibrationTake(.interrupted, words: 2)
                == "calibration take result=interrupted words=2")
        #expect(
            PersonalizationLogLine.calibrationSaved(words: 5, spellings: 3, common: 1)
                == "calibration saved words=5 spellings=3 common=1")
        #expect(
            PersonalizationLogLine.doneFields(
                boosted: 50, ctcHits: 1, snapHits: 2, snippets: 1, snippetFallback: true, contextRead: true,
                learnRead: false)
                == "boosted=50 ctcHits=1 snapHits=2 snippets=1 snippetFallback=1 axReads=1 learnRead=0")
        #expect(
            PersonalizationLogLine.doneFields(
                boosted: 0, ctcHits: 0, snapHits: 0, snippets: 0, snippetFallback: false, contextRead: false,
                learnRead: false)
                == "boosted=0 ctcHits=0 snapHits=0 snippets=0 snippetFallback=0 axReads=0 learnRead=0")
    }

    @Test func noLineCarriesAWord() {
        let glossary = Glossary(entries: [
            GlossaryEntry(canonical: "Szaphir", aliases: [GlossaryAlias(text: "Safeer", source: .manual)]),
            GlossaryEntry(canonical: "pgvector"),
        ])
        let snap = SnapPass.apply(
            "send Safeer the PG vector notes", glossary: glossary, commonWords: CommonWords(notCommon: ["pg"]))
        #expect(snap.replacements.count == 2)
        let vocabulary = BoostVocabulary.make(glossary: glossary, language: .en)
        let aliases = glossary.entries.reduce(0) { $0 + $1.aliases.count }
        let lines = [
            PersonalizationLogLine.boostReady(terms: vocabulary.count, milliseconds: 5),
            PersonalizationLogLine.boostResult(replacements: 0, milliseconds: 5),
            PersonalizationLogLine.boostSkipped(.late),
            PersonalizationLogLine.rebuild(entries: glossary.entries.count, aliases: aliases, milliseconds: 1),
            PersonalizationLogLine.learned(pairs: 1),
            PersonalizationLogLine.imported(added: glossary.entries.count, skipped: 0),
            PersonalizationLogLine.failed(.learn, reason: "notOpen"),
            PersonalizationLogLine.doneFields(
                boosted: vocabulary.count, ctcHits: 0, snapHits: snap.replacements.count, snippets: 0,
                snippetFallback: false, contextRead: false, learnRead: false),
        ]
        for line in lines {
            for word in ["szaphir", "pgvector", "safeer", "pg vector"] {
                #expect(!line.lowercased().contains(word), "\(line)")
            }
        }
        #expect(lines.last?.contains("axReads=0") == true)
        #expect(lines.last?.contains("snapHits=2") == true)
        #expect(PersonalizationLogLine.failed(.undo, reason: "other") == "personalization undo failed reason=other")
    }
}
