import Testing

@testable import HaloCore

@Suite struct HiddenTextTests {
    private static let england = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
    private static let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
    private static let wales = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}"

    @Test(arguments: [
        "\u{200B}", "\u{00AD}", "\u{2060}", "\u{2061}", "\u{2062}", "\u{2063}", "\u{2064}", "\u{FEFF}", "\u{200E}",
        "\u{200F}", "\u{061C}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}", "\u{2067}",
        "\u{2068}", "\u{2069}", "\u{206A}", "\u{180E}", "\u{3164}", "\u{FFA0}", "\u{034F}", "\u{FFF9}", "\u{0}",
        "\u{7}", "\u{1B}", "\u{7F}", "\u{85}", "\u{9F}", "\u{E0001}", "\u{E0041}", "\u{E0067}\u{E0062}\u{E007F}",
        "\u{1D173}", "\u{1BCA0}", "\u{200C}", "\u{200D}", "\u{FE0F}",
    ]) func invisibleCharactersAreLeftOut(_ hidden: String) {
        #expect(HiddenText.visible("Pay Jon\(hidden) now") == "Pay Jon now")
        #expect(HiddenText.visible("\(hidden)Pay") == "Pay")
        #expect(HiddenText.contains("Pay Jon\(hidden) now"))
    }

    @Test(arguments: [
        "Plain text, with tabs\tand\r\nline ends.", "Café, naïve, 東京, Ελληνικά, עברית, العربية",
        // A family, a profession with a skin tone, the rainbow flag, a heart on fire, a keycap and the copyright sign.
        "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{1F469}\u{1F3FD}\u{200D}\u{1F4BB}",
        "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}", "\u{2764}\u{FE0F}\u{200D}\u{1F525}", "1\u{FE0F}\u{20E3}",
        "\u{A9}\u{FE0F}",
        // Persian "I want" and "houses" with a non-joiner.
        "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}",
        "\u{062E}\u{0627}\u{0646}\u{0647}\u{200C}\u{0647}\u{0627}",
        // Hindi and Malayalam conjuncts shaped with a joiner and a non-joiner after the virama.
        "\u{0915}\u{094D}\u{200D}\u{0937}", "\u{0915}\u{094D}\u{200C}\u{0937}", "\u{0D28}\u{0D4D}\u{200D}",
        // Mongolian with a free variation selector.
        "\u{1820}\u{180B}", england, scotland, wales, "\(england) \(scotland) \(wales)",
    ]) func whatScriptsAndEmojiNeedStays(_ text: String) {
        #expect(HiddenText.visible(text) == text)
        #expect(!HiddenText.contains(text))
    }

    @Test func aJoinerNextToASCIIIsLeftOut() {
        #expect(HiddenText.visible("<\u{200B}/source>") == "</source>")
        #expect(HiddenText.visible("<\u{200D}/source>") == "</source>")
        #expect(HiddenText.visible("</sour\u{200C}ce>") == "</source>")
        #expect(HiddenText.visible("<\u{FE0F}/source>") == "</source>")
        #expect(HiddenText.visible("\u{1F469}\u{200D} ") == "\u{1F469} ")
        #expect(HiddenText.visible("\u{1F469}\u{200D}\u{200D}\u{1F467}") == "\u{1F469}\u{200D}\u{1F467}")
    }

    @Test func tagCharactersStayOnlyInAFlag() {
        // Without the cancel tag, with too few tags, or after another base, the tags are a hidden message.
        #expect(HiddenText.visible("\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}") == "\u{1F3F4}")
        #expect(HiddenText.visible("\u{1F3F4}\u{E0067}\u{E007F}") == "\u{1F3F4}")
        #expect(HiddenText.visible("A\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}") == "A")
        #expect(HiddenText.visible("\u{1F3F4}\u{E003C}\u{E002F}\u{E0073}\u{E007F}") == "\u{1F3F4}")
        #expect(HiddenText.visible("Go \(Self.england)\u{E0067}") == "Go \(Self.england)")
    }

    @Test func restoringPutsHiddenCharactersBackWhereTheTextIsUnchanged() {
        let source = "\u{200F}Call Jon\u{200E} today,\u{200B} please.\u{00AD}"
        #expect(HiddenText.restoring(source, in: "Call Jon today, please.") == source)
        #expect(HiddenText.restoring(source, in: "Call Jon today.") == "\u{200F}Call Jon\u{200E} today.\u{00AD}")
        // The first and the last stood at the edges, which nothing changed.
        #expect(HiddenText.restoring(source, in: "Phone Jon today, now.") == "\u{200F}Phone Jon today, now.\u{00AD}")
        #expect(HiddenText.restoring("Plain", in: "Other") == "Other")
    }

    @Test func restoringLeavesDirectionPairsOut() {
        let name = "\u{05D3}\u{05E0}\u{05D4}"
        #expect(HiddenText.restoring("Ask \u{2067}\(name)\u{2069} today", in: "Ask \(name) now") == "Ask \(name) now")
        #expect(HiddenText.restoring("a\u{202E}b\u{202C}c", in: "abc") == "abc")
    }
}
