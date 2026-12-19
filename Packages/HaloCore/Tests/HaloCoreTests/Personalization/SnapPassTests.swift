import Foundation
import HaloCore
import Testing

@Suite struct SnapPassTests {
    private func snap(
        _ text: String, _ entries: [GlossaryEntry], notCommon: Set<String> = [],
        tombstones: Set<TombstonePair> = []
    ) -> SnapResult {
        SnapPass.apply(
            text, glossary: Glossary(entries: entries, tombstones: tombstones),
            commonWords: CommonWords(notCommon: notCommon))
    }

    @Test func joinedSpellingIsExact() {
        let result = snap("we store it in PG vector", [GlossaryEntry(canonical: "pgvector")], notCommon: ["pg"])
        #expect(result.text == "we store it in pgvector")
        #expect(result.replacements.map(\.kind) == [.exact])
        #expect(result.replacements.first?.original == "PG vector")
        #expect(result.replacements.first?.source == .dictionary)
    }

    @Test func accentsAreRestored() {
        let result = snap(
            "joaquin will review it", [GlossaryEntry(canonical: "Joaquín")], notCommon: ["joaquin", "joaquín"])
        #expect(result.text == "Joaquín will review it")
    }

    @Test func spelledLettersJoin() {
        let result = snap("call it with T R P C today", [GlossaryEntry(canonical: "tRPC")], notCommon: ["trpc"])
        #expect(result.text == "call it with tRPC today")
    }

    @Test func aliasOnlyWhenStored() {
        let notCommon: Set<String> = ["shivon", "siobhan"]
        let plain = snap("send it to Shivon", [GlossaryEntry(canonical: "Siobhan")], notCommon: notCommon)
        #expect(plain.text == "send it to Shivon")
        let entry = GlossaryEntry(canonical: "Siobhan", aliases: [GlossaryAlias(text: "Shivon", source: .manual)])
        let aliased = snap("send it to Shivon", [entry], notCommon: notCommon)
        #expect(aliased.text == "send it to Siobhan")
        #expect(aliased.replacements.map(\.kind) == [.alias])
        #expect(aliased.replacements.first?.source == .dictionary)
    }

    @Test func fuzzyMisspellingAtTheDictionaryThreshold() {
        let result = snap("thanks Siobhann", [GlossaryEntry(canonical: "Siobhan")], notCommon: ["siobhann", "siobhan"])
        #expect(result.text == "thanks Siobhan")
        #expect(result.replacements.first?.kind == .fuzzy)
        #expect((result.replacements.first?.score ?? 0) >= SnapPass.dictionaryThreshold)
    }

    @Test func lowercaseCommonWordIsNotRecased() {
        let result = snap("the sentry at the gate", [GlossaryEntry(canonical: "Sentry")])
        #expect(result.text == "the sentry at the gate")
        #expect(result.replacements.isEmpty)
    }

    @Test func commonWordTermNeedsACapitalMidSentence() {
        let linear = [GlossaryEntry(canonical: "Linear")]
        #expect(snap("we track it in LINEAR now", linear).text == "we track it in Linear now")
        #expect(snap("LINEAR is where we track it", linear).text == "LINEAR is where we track it")
        #expect(snap("a linear plan", linear).text == "a linear plan")
    }

    @Test func manualAliasAppliesToCommonWords() {
        let sql = GlossaryEntry(canonical: "SQL", aliases: [GlossaryAlias(text: "sequel", source: .manual)])
        #expect(snap("write the sequel query", [sql]).text == "write the SQL query")
        let imported = GlossaryEntry(canonical: "SQL", aliases: [GlossaryAlias(text: "sequel", source: .imported)])
        #expect(snap("write the sequel query", [imported]).text == "write the SQL query")
    }

    @Test func learnedAliasSkipsLowercaseCommonWords() {
        let sql = GlossaryEntry(
            canonical: "SQL", aliases: [GlossaryAlias(text: "sequel", source: .learned, learnedVia: .correction)])
        #expect(snap("the sequel was better", [sql]).text == "the sequel was better")
        let siobhan = GlossaryEntry(
            canonical: "Siobhan", aliases: [GlossaryAlias(text: "Shivon", source: .learned, learnedVia: .field)])
        let learned = snap("ask Shivon", [siobhan], notCommon: ["shivon"])
        #expect(learned.text == "ask Siobhan")
        #expect(learned.replacements.first?.source == .learned)
    }

    @Test func firstNameIsNotWidenedToAFullName() {
        let result = snap("ask Will about it", [GlossaryEntry(canonical: "Will Turner")], notCommon: ["turner"])
        #expect(result.text == "ask Will about it")
    }

    @Test func neighbouringWordIsNotAbsorbed() {
        let result = snap(
            "the meeting at Barkleys", [GlossaryEntry(canonical: "Barclays")], notCommon: ["barkleys", "barclays"])
        #expect(result.text == "the meeting at Barclays")
        #expect(result.replacements.map(\.original) == ["Barkleys"])
    }

    @Test func possessiveIsCarriedOver() {
        let entry = GlossaryEntry(canonical: "Siobhan", aliases: [GlossaryAlias(text: "Shivon", source: .manual)])
        let result = snap("Shivon's notes", [entry])
        #expect(result.text == "Siobhan's notes")
        #expect(result.replacements.first?.original == "Shivon")
    }

    @Test func tombstonedPairIsNotReplaced() {
        let entry = GlossaryEntry(canonical: "Siobhan", aliases: [GlossaryAlias(text: "Shivon", source: .manual)])
        let result = snap(
            "send it to Shivon", [entry], tombstones: [TombstonePair(spanFold: "shivon", termFold: "siobhan")])
        #expect(result.text == "send it to Shivon")
        let fuzzy = snap(
            "thanks Siobhann", [GlossaryEntry(canonical: "Siobhan")], notCommon: ["siobhann", "siobhan"],
            tombstones: [TombstonePair(spanFold: "siobhann", termFold: "siobhan")])
        #expect(fuzzy.text == "thanks Siobhann")
    }

    @Test func screenNamesUseTheLooserThreshold() {
        let notCommon: Set<String> = ["oluwasean", "oluwashon", "oluwaseun"]
        let screen = Glossary.empty.adding(screenNames: ["Oluwaseun"])
        let fromScreen = SnapPass.apply(
            "thanks Oluwasean", glossary: screen, commonWords: CommonWords(notCommon: notCommon))
        #expect(fromScreen.text == "thanks Oluwaseun")
        #expect(fromScreen.replacements.first?.source == .screen)
        // "Oluwashon" scores 0.816: over the screen threshold (0.75), under the dictionary one (0.86).
        let looser = SnapPass.apply(
            "thanks Oluwashon", glossary: screen, commonWords: CommonWords(notCommon: notCommon))
        #expect(looser.text == "thanks Oluwaseun")
        let dictionary = snap("thanks Oluwashon", [GlossaryEntry(canonical: "Oluwaseun")], notCommon: notCommon)
        #expect(dictionary.text == "thanks Oluwashon")
    }

    @Test func splitNameIsNotJoined() {
        let screen = Glossary.empty.adding(screenNames: ["Oluwaseun"])
        let result = SnapPass.apply(
            "thanks Oluwa shun", glossary: screen, commonWords: CommonWords(notCommon: ["oluwa", "shun", "oluwaseun"]))
        #expect(result.text == "thanks Oluwa shun")
    }

    @Test func canonicalSpanLogsNothing() {
        let result = snap("Siobhan said yes", [GlossaryEntry(canonical: "Siobhan")], notCommon: ["siobhan"])
        #expect(result.text == "Siobhan said yes")
        #expect(result.replacements.isEmpty)
    }

    @Test func multiWordFuzzyMatchesWordByWord() {
        let result = snap(
            "ping Siobhan Galagher today", [GlossaryEntry(canonical: "Siobhan Gallagher")],
            notCommon: ["siobhan", "galagher", "gallagher"])
        #expect(result.text == "ping Siobhan Gallagher today")
        #expect(result.replacements.first?.kind == .fuzzy)
    }

    @Test func ordinarySpeechIsUnchanged() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/ordinary-speech.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.split(whereSeparator: \.isWhitespace).count == 356)
        let terms = [
            "Siobhan", "Oluwaseun", "pgvector", "tRPC", "Kubernetes", "Joaquín", "Eoin", "Mairéad", "Grafana",
            "Postgres", "Barclays", "Nguyen", "Thijs", "Zhang Wei", "Aoife", "Saoirse", "Niamh", "Tadhg", "Kafka",
            "Terraform", "Supabase", "Vercel", "Figma", "Notion", "Datadog", "Clickhouse", "Xcode", "SwiftUI", "Svelte",
            "Redis", "Nginx", "Ansible", "Jenkins", "Kotlin", "Rustacean", "Wojciech", "Krzysztof", "Bartholomew",
            "Ignatius", "Guinevere", "Lysander", "Persephone", "Thaddeus", "Ximena", "Yusuf", "Zainab", "Olamide",
            "Chidinma", "Ngozi", "Babajide",
        ]
        #expect(terms.count == 50)
        let glossary = Glossary(entries: terms.map { GlossaryEntry(canonical: $0) })
        let fixtureWords = Set(text.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() })
        let termWords = Set(terms.flatMap { $0.split(separator: " ") }.map { $0.lowercased() })
        for commonWords in [CommonWords(notCommon: termWords), CommonWords()] {
            #expect(fixtureWords.allSatisfy(commonWords.isCommon))
            let result = SnapPass.apply(text, glossary: glossary, commonWords: commonWords)
            #expect(result.text == text)
            #expect(result.replacements.isEmpty)
        }
    }

    /// A kept word (a weekday, a month, a German noun) gives way to an exact spelling or an alias, never to a likeness.
    @Test func keptWordsAreNotFuzzyMatched() {
        func apply(_ text: String, _ entry: GlossaryEntry, kept: Set<String> = ["monday"]) -> String {
            let words = CommonWords(notCommon: ["monday", "mundey", "ross"], kept: kept)
            return SnapPass.apply(text, glossary: Glossary(entries: [entry]), commonWords: words).text
        }
        let mundey = GlossaryEntry(canonical: "Mundey")
        #expect(apply("on Monday", mundey, kept: []) == "on Mundey")
        #expect(apply("on Monday", mundey) == "on Monday")
        #expect(apply("on MONDAY", mundey) == "on MONDAY")
        #expect(apply("ask Monday Ross", GlossaryEntry(canonical: "Mundey Ross")) == "ask Monday Ross")
        for source in [VocabularySource.manual, .learned] {
            let entry = GlossaryEntry(canonical: "Mundey", aliases: [GlossaryAlias(text: "Monday", source: source)])
            #expect(apply("on Monday", entry) == "on Mundey")
        }
        #expect(apply("on Monday", GlossaryEntry(canonical: "MONDAY")) == "on MONDAY")
        let both = CommonWords(notCommon: ["may"], kept: ["may"]).merging(
            CommonWords(notCommon: ["juni"], kept: ["juni"]))
        #expect(both.kept == ["may", "juni"])
    }

    @Test func emptyGlossaryReturnsTheInput() {
        let result = SnapPass.apply("anything at all", glossary: .empty, commonWords: CommonWords())
        #expect(result == SnapResult(text: "anything at all", replacements: []))
    }

    @Test func lookupWordsAreTheDistinctWrittenWords() {
        let words = SnapPass.lookupWords("Shivon's notes, T R P C and pgvector; Shivon again")
        #expect(words == ["Shivon", "notes", "and", "pgvector", "again"])
    }
}
