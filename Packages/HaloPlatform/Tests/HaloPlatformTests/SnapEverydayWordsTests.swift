import HaloCore
import Testing

@testable import HaloPlatform

/// Snap on the Mac's own spell checker and calendar: a word heard right is not replaced because it resembles a
/// dictionary word (add-personalization D5).
@Suite @MainActor struct SnapEverydayWordsTests {
    private func snap(
        _ text: String, _ entry: GlossaryEntry, _ language: DictationLanguage = .en
    ) -> String {
        let source = SpellCheckerCommonWords()
        let words = source.answers(for: SnapPass.lookupWords(text), language: language)
            .merging(source.answers(for: SnapPass.lookupWords(entry.canonical), language: language))
        return SnapPass.apply(text, glossary: Glossary(entries: [entry]), commonWords: words).text
    }

    @Test(arguments: [
        ("See you on Monday at noon.", "Mundey"), ("Monday's call moved.", "Mundey"),
        ("It starts in January.", "Jenuary"), ("It starts in september.", "Septembre"),
        ("We may go in May.", "Mae"), ("They march in March.", "Marsh"),
    ])
    func weekdaysAndMonthsStay(text: String, term: String) {
        #expect(snap(text, GlossaryEntry(canonical: term)) == text)
        #expect(snap(text, GlossaryEntry(canonical: term, source: .screen)) == text)
    }

    /// Each language's own names, in the forms its calendar writes; German also keeps every noun its checker knows.
    @Test(arguments: [
        (DictationLanguage.de, "Wir sehen uns am Dienstag.", "Dienstak"),
        (.de, "Der Kunde hat angerufen.", "Kunda"), (.de, "Die Arbeit ist fertig.", "Arbeid"),
        (.fr, "On se voit Vendredi.", "Vendredy"), (.pl, "Spotkanie jest 3 stycznia.", "Styczna"),
        // Croatian has no spell checker on the Mac.
        (.hr, "Vidimo se u ponedjeljak.", "Ponedeljak"),
    ])
    func otherLanguagesKeepTheirOwn(language: DictationLanguage, text: String, term: String) {
        #expect(snap(text, GlossaryEntry(canonical: term), language) == text)
    }

    /// Outside German a word known only with a capital can be a misheard name, so it still snaps (the known gap).
    @Test func onlyGermanKeepsEveryCapitalizedWord() {
        #expect(snap("We fly to Paris.", GlossaryEntry(canonical: "Parys")) == "We fly to Parys.")
        #expect(snap("Wir fliegen nach Paris.", GlossaryEntry(canonical: "Parys"), .de) == "Wir fliegen nach Paris.")
    }

    /// What the person saved on purpose wins over the same words.
    @Test func anExactSpellingOrAliasStillWins() {
        func entry(_ term: String, _ alias: String) -> GlossaryEntry {
            GlossaryEntry(canonical: term, aliases: [GlossaryAlias(text: alias, source: .manual)])
        }
        #expect(snap("Ask Monday about it.", entry("Mundey", "Monday")) == "Ask Mundey about it.")
        #expect(snap("Frag den Kunde.", entry("Kunda", "Kunde"), .de) == "Frag den Kunda.")
        #expect(snap("We use Monday here.", GlossaryEntry(canonical: "MONDAY")) == "We use MONDAY here.")
        #expect(snap("Der Kunde ruft an.", GlossaryEntry(canonical: "KUNDE"), .de) == "Der KUNDE ruft an.")
    }

    /// Names still snap: the rule is about words, not capitals.
    @Test func misheardNamesStillSnap() {
        #expect(snap("send it to Szaphirr", GlossaryEntry(canonical: "Szaphir")) == "send it to Szaphir")
        #expect(snap("Frag Szaphirr danach.", GlossaryEntry(canonical: "Szaphir"), .de) == "Frag Szaphir danach.")
    }
}
