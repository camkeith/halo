import Foundation
import HaloCore
import Testing

@Suite struct StyleFinisherTests {
    private func finish(
        _ text: String, _ finalPeriod: FinalPeriod, lowercase: Bool = false, after: String? = nil,
        protected: Set<String> = []
    ) -> (text: String, droppedFinalPeriod: Bool) {
        StyleFinisher.finish(
            text, style: WritingStyle(preset: .standard, finalPeriod: finalPeriod, lowercase: lowercase),
            after: after, protected: protected)
    }

    @Test func keepNeverTouchesThePeriod() {
        let result = finish("On my way.", .keep)
        #expect(result.text == "On my way.")
        #expect(!result.droppedFinalPeriod)
    }

    @Test func neverDropsOneFinalPeriod() {
        let result = finish("On my way.", .never)
        #expect(result.text == "On my way")
        #expect(result.droppedFinalPeriod)
        #expect(finish("On my way. Be there at five.", .never).text == "On my way. Be there at five")
    }

    @Test func longerDropsOnlyAOneSentenceLine() {
        #expect(finish("On my way.", .longer).text == "On my way")
        let two = finish("On my way. Be there at five.", .longer)
        #expect(two.text == "On my way. Be there at five.")
        #expect(!two.droppedFinalPeriod)
        #expect(finish("Line one\nLine two.", .longer).text == "Line one\nLine two.")
        #expect(finish("Line one\nLine two.", .never).text == "Line one\nLine two")
    }

    @Test(arguments: ["Are you there?", "Watch out!", "Well\u{2026}", "Wait...", "So it goes.."])
    func otherEndingsStay(text: String) {
        let result = finish(text, .never)
        #expect(result.text == text)
        #expect(!result.droppedFinalPeriod)
    }

    @Test(arguments: [
        "Send it to Dr.", "Bring milk, bread, etc.", "It happened in the U.S.", "Signed Cameron K.",
        "See you at 5 p.m.",
    ])
    func anAbbreviationKeepsItsPeriod(text: String) {
        #expect(finish(text, .never).text == text)
        #expect(finish(text, .longer).text == text)
    }

    /// Ordinary words that are also abbreviations, a letter that is a name, and numbers lose the period.
    @Test(arguments: [
        "I said no.", "Say hi to Max.", "Talk to Al.", "It is plan B.", "So do I.", "Meet at 5.30.",
        "Version 2.5 is out.",
        "See example.com.", "See Dr. Smith today.",
    ])
    func anOrdinaryLastWordLosesThePeriod(text: String) {
        #expect(finish(text, .never).text == String(text.dropLast()))
        #expect(finish(text, .longer).text == String(text.dropLast()))
    }

    @Test(arguments: ["Wait... I am on my way.", "Really? I am on my way.", "He said \"yes.\" I am on my way."])
    func twoSentencesKeepThePeriodInAWorkChat(text: String) {
        #expect(finish(text, .longer).text == text)
        #expect(finish(text, .never).text == String(text.dropLast()))
    }

    @Test func textAfterTheCaretOnTheSameLineKeepsThePeriod() {
        #expect(finish("On my way.", .never, after: " and then home").text == "On my way.")
        #expect(finish("On my way.", .never, after: "   \nnext line").text == "On my way")
        #expect(finish("On my way.", .never, after: "").text == "On my way")
        #expect(finish("On my way.", .never, after: "\n").text == "On my way")
    }

    @Test func lowercaseKeepsIAndAcronyms() {
        let result = finish("I think so. NASA called. The iPhone works.", .keep, lowercase: true)
        #expect(result.text == "I think so. NASA called. the iPhone works.")
    }

    @Test func aProtectedWordKeepsItsCase() {
        let result = finish("Halo wrote it. Parakeet heard it.", .keep, lowercase: true, protected: ["parakeet"])
        #expect(result.text == "halo wrote it. Parakeet heard it.")
    }

    @Test func lowercaseAndTheDroppedPeriodRunTogether() {
        let result = finish("Sounds good. See you then.", .never, lowercase: true)
        #expect(result.text == "sounds good. see you then")
        #expect(result.droppedFinalPeriod)
    }

    /// Very casual goes through the same rules as every other style.
    @Test func veryCasualFollowsTheSamePeriodRules() throws {
        let style = try #require(WritingStyle.forced(by: .veryCasual))
        #expect(StyleFinisher.finish("Sounds good. See you.", style: style).text == "sounds good. see you")
        #expect(StyleFinisher.finish("Sounds good.", style: style, after: " Then we go.").text == "sounds good.")
        #expect(StyleFinisher.finish("Bring milk, bread, etc.", style: style).text == "bring milk, bread, etc.")
        #expect(StyleFinisher.finish("It is in the U.S.", style: style).text == "it is in the U.S.")
    }

    /// The items of a list keep looking alike: the last one loses its period only when the one above has none.
    @Test func aListKeepsItsPeriodsTogether() {
        for text in ["- Eggs.\n- Milk.", "Buy:\n1. Eggs.\n2. Milk.", "\u{2022} Eggs.\n\u{2022} Milk."] {
            #expect(finish(text, .never).text == text)
        }
        #expect(finish("- Eggs\n- Milk.", .never).text == "- Eggs\n- Milk")
        #expect(finish("- Eggs.\nThat is all.", .never).text == "- Eggs.\nThat is all")
        #expect(finish("The list is in.\n- Milk.", .never).text == "The list is in.\n- Milk")
    }

    @Test(arguments: ["", " ", ".", "..", "Hi", "5.", "\n"])
    func anEdgeTextIsReturnedAsItIs(text: String) {
        for period in FinalPeriod.allCases {
            let result = finish(text, period, lowercase: true)
            #expect(result.text == text || result.text == text.lowercased())
            #expect(!result.droppedFinalPeriod)
        }
    }

    @Test func aVeryLongTextIsFinishedOnce() {
        let sentence = String(repeating: "word ", count: 4_000) + "end."
        let result = finish(sentence, .never)
        #expect(result.droppedFinalPeriod)
        #expect(result.text.hasSuffix("end"))
    }

    @Test(arguments: [
        "Nos vemos mañana.", "\u{1F600} on my way.", "See https://example.com/a.b.", "let x = count.",
        "\u{4ECA}\u{65E5}\u{306F}.", "\"On my way.\"",
    ])
    func mixedScriptsAndCodeNeverLoseAWord(text: String) {
        for period in FinalPeriod.allCases {
            let result = finish(text, period)
            let before = text.split(whereSeparator: \.isWhitespace).count
            #expect(result.text.split(whereSeparator: \.isWhitespace).count == before)
        }
    }

    @Test func aQuotedPeriodIsNotTheEnd() {
        // The text ends with a quote mark, so there is no final period to take.
        #expect(finish("\"On my way.\"", .never).droppedFinalPeriod == false)
    }

    @Test func theLineEndTestReadsWhitespaceOnly() {
        #expect(StyleFinisher.endsTheLine(""))
        #expect(StyleFinisher.endsTheLine("  \n more text"))
        #expect(!StyleFinisher.endsTheLine(" more text"))
        #expect(!StyleFinisher.endsTheLine(")"))
    }
}
