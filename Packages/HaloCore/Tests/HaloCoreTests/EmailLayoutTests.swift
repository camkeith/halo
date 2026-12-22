import Foundation
import HaloCore
import Testing

@Suite struct EmailLayoutTests {
    private func apply(_ text: String, language: DictationLanguage = .en, before: String? = nil, after: String? = nil)
        -> String
    { EmailLayout.apply(text, language: language, caretBefore: before, caretAfter: after) }

    /// The words of a text, punctuation stripped, so a case can prove no word moved.
    private func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            piece.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"'()[]{}\u{2026}"))
        }
        .filter { !$0.isEmpty }
    }

    /// Every case in this suite runs through here, so no case can change a word (D5).
    private func laidOut(_ text: String, before: String? = nil, after: String? = nil) -> String {
        let result = apply(text, before: before, after: after)
        #expect(words(result) == words(text), "the words changed")
        return result
    }

    @Test func aGreetingAndASignOffGoOnTheirOwnLines() {
        let result = laidOut("Hi Jon, can you send the deck before Friday? Thanks, Cameron")
        #expect(result == "Hi Jon,\n\ncan you send the deck before Friday?\n\nThanks,\nCameron")
    }

    @Test func aGreetingWithoutASignOff() {
        #expect(laidOut("Hello, the build is green again.") == "Hello,\n\nthe build is green again.")
    }

    @Test func aSignOffWithoutAGreeting() {
        #expect(
            laidOut("The build is green again. Best regards, Cameron")
                == "The build is green again.\n\nBest regards,\nCameron")
    }

    @Test func theEngineWroteAPeriodAfterTheName() {
        #expect(laidOut("Hi Jon. Can you send the deck?") == "Hi Jon,\n\nCan you send the deck?")
    }

    @Test func anExclamationStays() {
        #expect(laidOut("Hi Jon! Can you send the deck?") == "Hi Jon!\n\nCan you send the deck?")
    }

    @Test func aNameWithoutACommaOrAPeriod() {
        #expect(laidOut("Hi Jon Can you send the deck?") == "Hi Jon,\n\nCan you send the deck?")
    }

    @Test func notAGreeting() {
        let text = "Hi there is a problem with the build and I need help"
        #expect(apply(text) == text)
    }

    @Test func notASignOff() {
        let text = "We shipped it. Best practices are the point of the review."
        #expect(apply(text) == text)
    }

    @Test func thanksInTheMiddleStays() {
        let text = "Thanks for the deck, I read it twice and it looks right to me"
        #expect(apply(text) == text)
    }

    @Test(arguments: ["The deck is in. Thanks so much.", "The deck is in. Thanks.", "The deck is in. Best"])
    func anAmbiguousEndingStaysInTheBody(text: String) {
        #expect(apply(text) == text)
    }

    @Test func thanksToTheGreetedPersonIsNotASignature() {
        let text = "Hi Jon, the deck is in. Thanks, Jon."
        #expect(laidOut(text) == "Hi Jon,\n\nthe deck is in. Thanks, Jon.")
    }

    @Test func theSignedNameLosesItsPeriod() {
        #expect(laidOut("The deck is in. Thanks, Cameron.") == "The deck is in.\n\nThanks,\nCameron")
    }

    @Test func anAlreadyLaidOutEmailIsUnchanged() {
        let text = "Hi Jon,\n\nCan you send the deck before Friday?\n\nThanks,\nCameron"
        #expect(apply(text) == text)
    }

    @Test func theCaretMustBeAtTheStartForAGreeting() {
        let text = "Hi Jon, can you send the deck?"
        #expect(apply(text, before: "Earlier text. ") == text)
        #expect(apply(text, before: "  \n ") != text)
        #expect(apply(text, before: nil) != text)
    }

    @Test func textAfterTheCaretKeepsTheSignOffInTheBody() {
        let text = "The deck is in. Thanks, Cameron"
        #expect(apply(text, after: " and more") == text)
        #expect(apply(text, after: "\nmore") != text)
    }

    @Test func anotherLanguageIsReturnedAsItIs() {
        let text = "Hallo Jon, kannst du das Deck schicken? Danke, Cameron"
        for language in [DictationLanguage.de, .fr, .es] { #expect(apply(text, language: language) == text) }
    }

    @Test(arguments: ["", " ", "Hi", "Hi Jon", "Hi Jon,", "Thanks, Cameron", "\n\n", "Hi Jon, ok"])
    func aShortTextIsSafe(text: String) {
        let result = apply(text)
        #expect(words(result) == words(text))
    }

    @Test func aLongEmailIsLaidOutOnce() {
        let body = (1...60).map { "word\($0)" }.joined(separator: " ")
        let result = laidOut("Hi Jon, \(body). Thanks, Cameron")
        #expect(result.hasPrefix("Hi Jon,\n\nword1"))
        #expect(result.hasSuffix(".\n\nThanks,\nCameron"))
        #expect(apply(result) == result)
    }

    @Test(arguments: [
        "Hi Jon, \u{1F600} the deck is in. Thanks, Cameron",
        "Hi Jon, see https://example.com/a.b for the deck. Thanks, Cameron",
        "Hi Jon, run `make build` and read the log. Thanks, Cameron",
        "Hi Jon, \"the deck\" is in. Thanks, Cameron",
        "Hi Jon, \u{4ECA}\u{65E5}\u{306F} the deck is in. Thanks, Cameron",
    ])
    func anAwkwardBodyKeepsItsWords(text: String) {
        _ = laidOut(text)
    }

    @Test func threeNamesAreTheMostASignatureHas() {
        #expect(
            laidOut("The deck is in. Sincerely, Cameron Keith Jones")
                == "The deck is in.\n\nSincerely,\nCameron Keith Jones")
        let four = "The deck is in. Sincerely, Cameron Keith Jones Smith"
        #expect(apply(four) == four)
    }

    @Test func aStandaloneSignOff() {
        #expect(laidOut("The deck is in. Cheers") == "The deck is in.\n\nCheers")
        #expect(laidOut("The deck is in. Kind regards") == "The deck is in.\n\nKind regards")
    }

    @Test func goodMorningIsAGreeting() {
        #expect(laidOut("Good morning Jon, the deck is in.") == "Good morning Jon,\n\nthe deck is in.")
    }

    @Test func theWholeTextCannotBeBothGreetingAndSignOff() {
        for text in ["Hi Cameron", "Hi Jon, Thanks, Cameron", "Dear Jon, Best regards, Cameron"] {
            #expect(words(apply(text)) == words(text))
        }
    }
}
