import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

@Suite @MainActor struct DictationPersonalizationTests {
    private static let variables = SnippetVariables(
        date: Date(timeIntervalSince1970: 1_796_000_000), clipboard: nil, locale: Locale(identifier: "en_US"),
        timeZone: TimeZone(identifier: "UTC")!)

    private static func transcript(_ text: String, boost: [BoostReplacement]? = nil) -> Transcript {
        Transcript(
            text: text, engine: .ultra, language: .en, mode: .batch, audioMilliseconds: 1_000,
            decodeMilliseconds: 50, boostReplacements: boost)
    }

    private static let szaphir = GlossaryEntry(
        canonical: "Szaphir", aliases: [GlossaryAlias(text: "Safeer", source: .manual)])
    private static let joaquin = GlossaryEntry(canonical: "Joaquín")
    private static let names = CommonWords(notCommon: ["szaphir", "safeer", "joaquín", "joaquin"])

    @Test func identityCleanAndAnEmptyGlossaryChangeNothing() async {
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("  send it to Safeer  "), glossary: .empty, commonWords: CommonWords(),
            snippets: .empty, variables: Self.variables)
        #expect(result == PersonalizedText(text: "send it to Safeer", rawText: "send it to Safeer", replacements: []))
    }

    @Test func aTombstonedCTCPairIsRevertedAndNotLogged() async {
        let glossary = Glossary(
            entries: [GlossaryEntry(canonical: "Bellwether")],
            tombstones: [TombstonePair(spanFold: TermFold.key("Neve whether"), termFold: TermFold.key("Bellwether"))])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript(
                "check with Bellwether today",
                boost: [BoostReplacement(original: "Neve whether", replacement: "Bellwether")]),
            glossary: glossary, commonWords: CommonWords(notCommon: ["bellwether"]), snippets: .empty,
            variables: Self.variables)
        #expect(result.text == "check with Neve whether today")
        #expect(result.replacements.isEmpty)
        #expect(result.ctcHits == 0)
    }

    @Test func whatASnippetTakesFromTheClipboardIsNotDictated() async {
        let snippets = SnippetSet([Snippet(trigger: "paste it", expansion: "see {clipboard}")])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("now paste it please"), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables, clipboard: { "a link" })
        #expect(result.text == "now see a link please")
        #expect(
            result.origins(dictationID: "d") == [
                AskInputSpan(0..<8, .dictated, dictationID: "d"), AskInputSpan(8..<14, .outside),
                AskInputSpan(14..<21, .dictated, dictationID: "d"),
            ])
    }

    @Test func snapThenSnippetLogBothWithTheirOccurrences() async {
        let snippets = SnippetSet([Snippet(trigger: "my sig", expansion: "Best, Szaphir")])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("Szaphir asked Safeer for my sig"), glossary: Glossary(entries: [Self.szaphir]),
            commonWords: Self.names, snippets: snippets, variables: Self.variables)
        #expect(result.text == "Szaphir asked Szaphir for Best, Szaphir")
        #expect(
            result.replacements == [
                LoggedReplacement(
                    original: "Safeer", replacement: "Szaphir", kind: .alias, source: .dictionary, occurrence: 1),
                LoggedReplacement(
                    original: "my sig", replacement: "Best, Szaphir", kind: .snippet, source: .snippet, occurrence: 0),
            ])
        #expect(result.snapHits == 1)
        #expect(result.snippets == 1)
    }

    @Test func aReplacementThatCleanupRemovedIsNotLogged() async {
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("um joaquin will review it"), glossary: Glossary(entries: [Self.joaquin]),
            commonWords: Self.names, snippets: .empty, variables: Self.variables,
            clean: { _ in CleanStep(text: "Will review it.", ruleText: "will review it", modelRan: true) })
        #expect(result.text == "Will review it.")
        #expect(result.rawText == "um Joaquín will review it")
        #expect(result.replacements.isEmpty)
    }

    @Test func anExactSnapOfACTCResultIsLoggedOnceAsCTC() async {
        let result = await DictationPersonalization.run(
            transcript: Self.transcript(
                "ask Joaquin now", boost: [BoostReplacement(original: "wa keen", replacement: "Joaquin")]),
            glossary: Glossary(entries: [Self.joaquin]), commonWords: Self.names, snippets: .empty,
            variables: Self.variables)
        #expect(result.text == "ask Joaquín now")
        #expect(
            result.replacements == [
                LoggedReplacement(
                    original: "wa keen", replacement: "Joaquín", kind: .ctc, source: .dictionary, occurrence: 0)
            ])
        #expect(result.ctcHits == 1)
        #expect(result.snapHits == 0)
    }

    @Test func aWholeDictationTriggerNeverCallsClean() async {
        var cleaned = false
        let snippets = SnippetSet([Snippet(trigger: "calendar link", expansion: "cal.com/cam/30")])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("Calendar link."), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables,
            clean: {
                cleaned = true
                return .identity($0)
            })
        #expect(!cleaned)
        #expect(result.text == "cal.com/cam/30")
        #expect(result.rawText == "cal.com/cam/30")
        #expect(
            result.replacements == [
                LoggedReplacement(
                    original: "Calendar link", replacement: "cal.com/cam/30", kind: .snippet, source: .snippet,
                    occurrence: 0)
            ])
    }

    @Test func aTriggerCleanupRewroteStillExpandsFromTheRuleText() async {
        let snippets = SnippetSet([Snippet(trigger: "sign off", expansion: "Cheers, Cam")])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("thanks again sign off"), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables,
            clean: { CleanStep(text: "Thanks again, sign-off.", ruleText: $0, modelRan: true) })
        #expect(result.text == "thanks again Cheers, Cam")
        #expect(result.snippetFallback)
        #expect(result.snippets == 1)
    }

    @Test func rawTextHasTheDictionarySpellingAndTheExpansion() async {
        let snippets = SnippetSet([Snippet(trigger: "my sig", expansion: "Best, Cam")])
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("joaquin will send my sig"), glossary: Glossary(entries: [Self.joaquin]),
            commonWords: Self.names, snippets: snippets, variables: Self.variables,
            clean: { CleanStep(text: "Joaquín will send my sig.", ruleText: $0, modelRan: true) })
        #expect(result.rawText == "Joaquín will send Best, Cam")
        #expect(result.text == "Joaquín will send Best, Cam.")
        #expect(!result.snippetFallback)
        #expect(result.replacements.map(\.kind) == [.exact, .snippet])
    }

    @Test func theClipboardIsReadOnlyForAClipboardSnippet() async {
        let snippets = SnippetSet([
            Snippet(trigger: "my sig", expansion: "Best, Cam"),
            Snippet(trigger: "paste link", expansion: "Link: {clipboard}"),
        ])
        var reads = 0
        let plain = await DictationPersonalization.run(
            transcript: Self.transcript("thanks my sig"), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables,
            clipboard: {
                reads += 1
                return "https://example.com"
            })
        #expect(reads == 0)
        #expect(plain.text == "thanks Best, Cam")

        let withClipboard = await DictationPersonalization.run(
            transcript: Self.transcript("here it is paste link"), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables,
            clipboard: {
                reads += 1
                return "https://example.com"
            })
        #expect(reads == 1)
        #expect(withClipboard.text == "here it is Link: https://example.com")
        #expect(withClipboard.replacements.first?.note == nil)

        let missing = await DictationPersonalization.run(
            transcript: Self.transcript("here it is paste link"), glossary: .empty, commonWords: CommonWords(),
            snippets: snippets, variables: Self.variables, clipboard: { nil })
        #expect(missing.text == "here it is Link: ")
        #expect(missing.replacements.first?.note == .clipboardMissing)
    }

    @Test func aCleanupThatChangesTheCountOfATermFallsBackToTheFirstFreeMatch() async {
        let result = await DictationPersonalization.run(
            transcript: Self.transcript("tell Safeer"), glossary: Glossary(entries: [Self.szaphir]),
            commonWords: Self.names, snippets: .empty, variables: Self.variables,
            clean: { _ in CleanStep(text: "Szaphir, tell Szaphir.", ruleText: "tell Szaphir", modelRan: true) })
        #expect(result.replacements.map(\.occurrence) == [0])
    }
}
