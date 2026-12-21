import Foundation
import HaloCore
import Testing

@Suite struct SnippetFoldTests {
    @Test func caseAndSpacingFold() {
        #expect(SnippetFold.key("My Address") == SnippetFold.key("my address"))
        #expect(SnippetFold.key("  my   address ") == "my address")
        #expect(SnippetFold.key("It’s fine!") == "it's fine")
        #expect(SnippetFold.key("sign-off") == "signoff")
    }

    @Test func everyScriptIsKept() {
        #expect(!SnippetFold.key("住所").isEmpty)
        #expect(!SnippetFold.key("署名").isEmpty)
        #expect(SnippetFold.key("住所") != SnippetFold.key("署名"))
        #expect(SnippetFold.key("ｱﾄﾞﾚｽ") == "アドレス")
        #expect(SnippetFold.key("ドア") != SnippetFold.key("トア"))
        #expect(SnippetFold.key("ship it 🚀") == "ship it 🚀")
    }

    @Test func punctuationOnlyIsEmpty() {
        #expect(SnippetFold.key("!!!") == "")
        #expect(SnippetFold.key("--- ...") == "")
    }
}

@Suite struct SnippetExpanderTests {
    private let link = Snippet(trigger: "calendar link", expansion: "https://cal.example.com/30")
    private let variables = SnippetVariables(
        date: Date(timeIntervalSince1970: 1_796_677_440), clipboard: "copied text",
        locale: Locale(identifier: "de_DE"), timeZone: TimeZone(identifier: "UTC")!)

    private func expand(_ text: String, _ snippets: [Snippet], variables: SnippetVariables? = nil) -> (
        String, [Replacement]
    ) {
        let expanded = SnippetExpander.expand(
            text, snippets: SnippetSet(snippets), variables: variables ?? self.variables)
        return (expanded.text, expanded.log)
    }

    @Test func theClipboardsPlacesAreKnown() {
        let snippets = SnippetSet([
            Snippet(trigger: "paste it", expansion: "\u{1F44D} {clipboard}, {clipboard}."),
            Snippet(trigger: "sign off", expansion: "Best, Cam"),
        ])
        let expanded = SnippetExpander.expand(
            "sign off then paste it now", snippets: snippets, variables: variables)
        #expect(expanded.text == "Best, Cam then \u{1F44D} copied text, copied text. now")
        let units = expanded.text as NSString
        #expect(expanded.clipboard.map { units.substring(with: NSRange($0)) } == ["copied text", "copied text"])
        let empty = SnippetVariables(date: variables.date, clipboard: nil)
        #expect(SnippetExpander.expand("paste it", snippets: snippets, variables: empty).clipboard.isEmpty)
    }

    @Test func wholeTextTriggerIsTheBareExpansion() {
        let matches = SnippetExpander.detect("Calendar link.", snippets: SnippetSet([link]))
        #expect(matches.count == 1)
        #expect(matches.first?.coversText == true)
        #expect(expand("Calendar link.", [link]).0 == "https://cal.example.com/30")
    }

    @Test func triggerInsideASentenceKeepsTheOtherWords() {
        let (text, log) = expand("you can book here calendar link thanks", [link])
        #expect(text == "you can book here https://cal.example.com/30 thanks")
        #expect(log.count == 1)
        #expect(log.first?.original == "calendar link")
        #expect(
            SnippetExpander.detect("you can book here calendar link thanks", snippets: SnippetSet([link]))
                .first?.coversText == false)
    }

    @Test func longestTriggerWins() {
        let snippets = [
            Snippet(trigger: "address", expansion: "1 Main St"),
            Snippet(trigger: "work address", expansion: "2 Office Rd"),
        ]
        #expect(expand("my work address", snippets).0 == "my 2 Office Rd")
        #expect(expand("my address", snippets).0 == "my 1 Main St")
    }

    @Test func noPartialWords() {
        #expect(expand("signature", [Snippet(trigger: "sig", expansion: "Cam")]).0 == "signature")
        #expect(expand("my sig", [Snippet(trigger: "sig", expansion: "Cam")]).0 == "my Cam")
    }

    @Test func unspacedScriptTriggerInsideASentence() {
        let address = Snippet(trigger: "住所", expansion: "東京都")
        #expect(expand("住所を送ります", [address]).0 == "東京都を送ります")
        #expect(expand("住所録を送ります", [address]).0 == "住所録を送ります")
    }

    @Test func emptyKeyNeverMatches() {
        let empty = Snippet(trigger: "...", expansion: "never")
        #expect(SnippetSet([empty]).isEmpty)
        #expect(expand("it's fine, okay.", [empty]).0 == "it's fine, okay.")
    }

    @Test func hyphenatedTriggerAfterCleanupIsNotFound() {
        let signOff = Snippet(trigger: "sign off", expansion: "Best, Cam")
        let detected = SnippetExpander.detect("thanks again sign off", snippets: SnippetSet([signOff]))
        #expect(detected.map(\.key) == ["sign off"])
        #expect(expand("Thanks again, sign-off.", [signOff]).1.isEmpty)
    }

    @Test func dateAndTimeUseTheLocale() {
        let signOff = Snippet(trigger: "sign off", expansion: "Best, Cam ({date} {time})")
        #expect(expand("sign off", [signOff]).0 == "Best, Cam (07.12.2026 21:04)")
    }

    @Test func missingClipboardInsertsNothingAndIsNoted() {
        let paste = Snippet(trigger: "paste it", expansion: "Here: {clipboard}.")
        let without = SnippetVariables(date: variables.date, clipboard: nil, locale: variables.locale)
        let (text, log) = expand("paste it", [paste], variables: without)
        #expect(text == "Here: .")
        #expect(log.first?.note == .clipboardMissing)
        let (withClipboard, noted) = expand("paste it", [paste])
        #expect(withClipboard == "Here: copied text.")
        #expect(noted.first?.note == nil)
    }

    @Test func bracesAndUnknownVariables() {
        #expect(expand("brace", [Snippet(trigger: "brace", expansion: "{{date}}")]).0 == "{date}")
        #expect(expand("odd", [Snippet(trigger: "odd", expansion: "{unknown} and }")]).0 == "{unknown} and }")
    }

    @Test func usesClipboard() {
        let set = SnippetSet([
            Snippet(trigger: "paste it", expansion: "{clipboard}"),
            Snippet(trigger: "escaped", expansion: "{{clipboard}}"),
            link,
        ])
        #expect(SnippetExpander.usesClipboard(SnippetExpander.detect("paste it", snippets: set), snippets: set))
        #expect(!SnippetExpander.usesClipboard(SnippetExpander.detect("escaped", snippets: set), snippets: set))
        #expect(!SnippetExpander.usesClipboard(SnippetExpander.detect("calendar link", snippets: set), snippets: set))
    }

    @Test func eachExpansionLogsOneSnippetReplacement() {
        let snippets = [link, Snippet(trigger: "sign off", expansion: "Best, Cam")]
        let (text, log) = expand("calendar link and sign off", snippets)
        #expect(text == "https://cal.example.com/30 and Best, Cam")
        #expect(log.map(\.kind) == [.snippet, .snippet])
        #expect(log.map(\.source) == [.snippet, .snippet])
        #expect(log.map(\.original) == ["calendar link", "sign off"])
    }

    /// An expansion keeps its line breaks and tabs and loses every other control character (add-personalization D14).
    @Test func cleanExpansionRemovesControlCharacters() {
        #expect(SnippetFold.cleanExpansion("rm -rf build\u{0F}") == "rm -rf build")
        #expect(SnippetFold.cleanExpansion("a\u{1B}[201~b") == "a[201~b")
        #expect(SnippetFold.cleanExpansion("line one\r\nline\ttwo\rthree") == "line one\nline\ttwo\nthree")
        #expect(SnippetFold.cleanExpansion("\u{07}\u{9B}") == "")
    }
}
