import Foundation
import HaloCore
import Testing

@Suite struct EmailLayoutTests {
    private func apply(
        _ text: String, language: DictationLanguage = .en, before: String? = nil, after: String? = nil,
        lowercase: Bool = false, protected: Set<String> = []
    ) -> String {
        EmailLayout.apply(
            text, language: language, caretBefore: before, caretAfter: after, lowercase: lowercase,
            protected: protected)
    }

    /// The words of a text, punctuation stripped, so a case can prove no word moved.
    private func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            piece.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"'()[]{}\u{2026}"))
        }
        .filter { !$0.isEmpty }
    }

    /// Every case in this suite runs through here, so no case can change a word (D5). Only the case of the body's
    /// first letter may differ, because the style sets capitals.
    private func laidOut(_ text: String, before: String? = nil, after: String? = nil) -> String {
        let result = apply(text, before: before, after: after)
        #expect(words(result).map { $0.lowercased() } == words(text).map { $0.lowercased() }, "the words changed")
        #expect(apply(result, before: before, after: after) == result, "laying out twice changed the text")
        return result
    }

    @Test func aGreetingAndASignOffGoOnTheirOwnLines() {
        let result = laidOut("Hi Jon, can you send the deck before Friday? Thanks, Cameron")
        #expect(result == "Hi Jon,\n\nCan you send the deck before Friday?\n\nThanks,\nCameron")
    }

    @Test func aGreetingWithoutASignOff() {
        #expect(laidOut("Hello, the build is green again.") == "Hello,\n\nThe build is green again.")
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
        #expect(laidOut(text) == "Hi Jon,\n\nThe deck is in. Thanks, Jon.")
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
        #expect(words(result) == words(text) || result == "Hi Jon,\n\nOk")
    }

    @Test func aLongEmailIsLaidOutOnce() {
        let body = (1...60).map { "word\($0)" }.joined(separator: " ")
        let result = laidOut("Hi Jon, \(body). Thanks, Cameron")
        #expect(result.hasPrefix("Hi Jon,\n\nword1"))
        #expect(result.hasSuffix(".\n\nThanks,\nCameron"))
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
        #expect(laidOut("Good morning Jon, the deck is in.") == "Good morning Jon,\n\nThe deck is in.")
    }

    @Test func theWholeTextCannotBeBothGreetingAndSignOff() {
        for text in ["Hi Cameron", "Hi Jon, Thanks, Cameron", "Dear Jon, Best regards, Cameron"] {
            #expect(words(apply(text)) == words(text))
        }
    }

    /// A greeting Halo cannot end with certainty stays as it is: the name must never move into the body.
    @Test(arguments: [
        "Hi Jon can you send the file",
        "Dear Cameron thank you for the deck.",
        "Hi Jon Smith can you send it?",
        "Good morning Team the build is done",
        "Hi Will can you look?",
        "Hi HR Department the deck is in",
        "Hi Jon.Can you send it?",
        "Hi there is a problem, can you look?",
        "Hi Jon, Cameron, the deck is in.",
        "Hi J. The deck is in.",
        "Hi Jon? The deck is in.",
        "Hi Jon - the deck is in.",
        "Dear",
        "Hi Jon Cameron Keith Jones Smith, the deck is in.",
        "Hi, Jon sent the deck.",
        "Hi, Jon can you send the deck?",
        "Hi, there is a problem with the build.",
        "Hi, Jon, Cameron, the deck is in.",
        "Hi, Jon.",
        "Good morning. Jon, the deck is in.",
        "Hi! Team, the build is done.",
        // A capitalized word after "Hi," may be a name or the start of the body: only its own mark says which.
        "Hi, Jon Can you look?",
        "Hi, May I ask you something?",
        "Hi, Slack I can't open.",
        "Hi, Star Trek The Next Generation is on.",
        // A list may be the people greeted or what the sentence is about.
        "Hi, Slack, Zoom and Teams are down.",
        "Hi, Slack, and Zoom are down.",
        "Hi, June, July and August I am out.",
        "Hi, June, and July are full.",
        "Hi, Jon, Cameron sent the deck.",
        "Hi Jon, and Cameron, the deck is in.",
        "Hi Jon, Cameron and Keith, the deck is in.",
        "Hi May I ask you something?",
        "Hi Friday I'll be out of the office.",
        "Good morning Monday I'm in Berlin.",
        // Whoever is named after a finished greeting may still be greeted, whether it is one name or several.
        "Good morning. Jon and Cameron, the deck is in.",
        "Good morning. Jon Smith, the deck is in.",
        "Good morning. Dr. Smith, the deck is in.",
        "Good morning! Jon, Cameron and Keith, the deck is in.",
        "Hi! Jon and Cameron. The deck is in.",
        "Hi. Jon Can you look?",
        "Good morning. Jon\nThe deck is in.",
        "Good morning. Jon and Cameron",
        "Good morning. Dr.",
    ])
    func anUncertainGreetingStays(text: String) {
        #expect(apply(text) == text)
    }

    @Test(arguments: [
        ("Hi Jon and Cameron, the deck is in.", "Hi Jon and Cameron,\n\nThe deck is in."),
        ("Hi all, the deck is in.", "Hi all,\n\nThe deck is in."),
        ("Dear All Please find the deck.", "Dear All,\n\nPlease find the deck."),
        ("Hi team. The deck is in.", "Hi team,\n\nThe deck is in."),
        ("Dear Dr. Smith, the deck is in.", "Dear Dr. Smith,\n\nThe deck is in."),
        ("Dear Mr. Keith. The deck is in.", "Dear Mr. Keith,\n\nThe deck is in."),
        ("Hi Jon Smith I wanted to ask", "Hi Jon Smith,\n\nI wanted to ask"),
        ("Hi Will Can you look?", "Hi Will,\n\nCan you look?"),
        ("Hello I wanted to ask", "Hello,\n\nI wanted to ask"),
        ("Good morning. The deck is in.", "Good morning,\n\nThe deck is in."),
        ("Good evening! The deck is in.", "Good evening!\n\nThe deck is in."),
        ("Hi Jon, yes, I can.", "Hi Jon,\n\nYes, I can."),
        ("hi Jon, the deck is in.", "hi Jon,\n\nThe deck is in."),
    ])
    func moreGreetings(text: String, expected: String) {
        #expect(laidOut(text) == expected)
    }

    /// The engine also writes a comma after the greeting word. The name after it is greeted, never the start of the
    /// body.
    @Test(arguments: [
        ("Hi, Jon, can you send the deck?", "Hi, Jon,\n\nCan you send the deck?"),
        ("Good morning, Jon. The deck is in.", "Good morning, Jon,\n\nThe deck is in."),
        ("Hi, Jon! The deck is in.", "Hi, Jon!\n\nThe deck is in."),
        ("Hello, team, the deck is in.", "Hello, team,\n\nThe deck is in."),
        ("Dear, Dr. Smith, the deck is in.", "Dear, Dr. Smith,\n\nThe deck is in."),
        ("Hi, Jon and Cameron, the deck is in.", "Hi, Jon and Cameron,\n\nThe deck is in."),
        ("Hi, I wanted to ask", "Hi,\n\nI wanted to ask"),
        ("Hi. Jon sent the deck.", "Hi,\n\nJon sent the deck."),
        ("Hi, Jon, the deck is in. Thanks, Jon.", "Hi, Jon,\n\nThe deck is in. Thanks, Jon."),
        ("Hi, June, can you send the deck?", "Hi, June,\n\nCan you send the deck?"),
    ])
    func aCommaAfterTheGreetingWord(text: String, expected: String) {
        #expect(laidOut(text) == expected)
    }

    /// A day or a month names nobody, so it starts the body.
    @Test(arguments: [
        ("Hi, Friday I'll be out of the office.", "Hi,\n\nFriday I'll be out of the office."),
        ("Hi, Friday, I will send it.", "Hi,\n\nFriday, I will send it."),
        ("Hi, Monday, Tuesday and Wednesday I am out.", "Hi,\n\nMonday, Tuesday and Wednesday I am out."),
        ("Good morning, Monday I'm in Berlin.", "Good morning,\n\nMonday I'm in Berlin."),
        ("Good morning. Monday, the deck is due.", "Good morning,\n\nMonday, the deck is due."),
        ("Hi, December is full.", "Hi,\n\nDecember is full."),
        ("Hi, Jon, Friday works for me.", "Hi, Jon,\n\nFriday works for me."),
        ("Hi Jon, Friday, Monday and Tuesday work.", "Hi Jon,\n\nFriday, Monday and Tuesday work."),
    ])
    func aDayStartsTheBody(text: String, expected: String) {
        #expect(laidOut(text) == expected)
    }

    /// A name that goes on into its sentence greets nobody.
    @Test(arguments: [
        ("Good morning. Jon and Cameron sent the deck.", "Good morning,\n\nJon and Cameron sent the deck."),
        ("Good morning. Jon and I finished the deck.", "Good morning,\n\nJon and I finished the deck."),
        ("Good morning. Dr. Smith sent the deck.", "Good morning,\n\nDr. Smith sent the deck."),
        ("Good morning. Unfortunately I am out today.", "Good morning,\n\nUnfortunately I am out today."),
        ("Good morning. May I ask you something?", "Good morning,\n\nMay I ask you something?"),
        ("Hi Jon, Cameron sent the deck.", "Hi Jon,\n\nCameron sent the deck."),
        ("Hi Jon, Cameron and I finished the deck.", "Hi Jon,\n\nCameron and I finished the deck."),
        ("Hi Jon, and thanks for the deck.", "Hi Jon,\n\nAnd thanks for the deck."),
    ])
    func aNameInsideTheBodyStaysThere(text: String, expected: String) {
        #expect(laidOut(text) == expected)
    }

    /// "Cameron here." is the writer, so the same name may sign the email.
    @Test func theWriterIsNotGreeted() {
        #expect(
            laidOut("Hi, Cameron here. The deck is in. Thanks, Cameron.")
                == "Hi,\n\nCameron here. The deck is in.\n\nThanks,\nCameron")
        #expect(
            laidOut("Hi Cameron Keith here. The deck is in. Thanks, Cameron.")
                == "Hi Cameron Keith here. The deck is in.\n\nThanks,\nCameron")
        #expect(
            laidOut("Hi, Jon, Cameron here. The deck is in. Thanks, Cameron.")
                == "Hi, Jon,\n\nCameron here. The deck is in.\n\nThanks,\nCameron")
        let greeted = "Hi, Jon here is the deck. Thanks, Jon."
        #expect(laidOut(greeted) == greeted)
    }

    @Test func aCommaAfterTheGreetingWordInLowercase() {
        #expect(
            apply("hi, Jon. The deck is in.", lowercase: true) == "hi, Jon,\n\nthe deck is in.")
    }

    @Test func aNameOnTheLineBelowTheGreetingStaysThere() {
        #expect(apply("Hi,\nJon sent the deck.") == "Hi,\nJon sent the deck.")
        #expect(apply("Hi,\nJon, the deck is in.") == "Hi,\nJon, the deck is in.")
        #expect(
            apply("Hi, Jon,\nCameron sent the deck. Thanks, Cameron.")
                == "Hi, Jon,\nCameron sent the deck.\n\nThanks,\nCameron")
    }

    @Test func theBodyStartsWithACapitalUnlessTheWordHasItsOwnCase() {
        #expect(laidOut("Hi Jon, iPhone sales are up.") == "Hi Jon,\n\niPhone sales are up.")
        #expect(laidOut("Hi Jon, https://example.com is up.") == "Hi Jon,\n\nhttps://example.com is up.")
        #expect(laidOut("Hi Jon, 5 decks are in.") == "Hi Jon,\n\n5 decks are in.")
    }

    @Test func lowercaseSentenceStartsReachTheBody() {
        #expect(
            apply("Hi Jon, The deck is in. It is long.", lowercase: true)
                == "Hi Jon,\n\nthe deck is in. it is long.")
        #expect(
            apply("Hi Jon, Parakeet is in.", lowercase: true, protected: ["parakeet"])
                == "Hi Jon,\n\nParakeet is in.")
    }

    @Test func theSignedNamesAreKnown() {
        #expect(
            EmailLayout.signedNames(in: "The deck is in.\n\nThanks,\nCameron Keith", language: .en)
                == ["cameron", "keith"])
        #expect(EmailLayout.signedNames(in: "The deck is in. Cheers", language: .en).isEmpty)
        #expect(EmailLayout.signedNames(in: "Thanks for the deck, Cameron", language: .en).isEmpty)
        #expect(EmailLayout.signedNames(in: "", language: .en).isEmpty)
        #expect(EmailLayout.signedNames(in: "Das Deck ist da. Thanks, Cameron", language: .de).isEmpty)
    }

    /// A line break the owner or the model already made is kept as it is.
    @Test(arguments: [
        "Hi Jon,\nthe deck is in.",
        "Hi Jon\nThe deck is in.",
        "The deck is in.\nThanks,\n\nCameron",
        "Hi Jon,\n\n\nThe deck is in.\n\n\nBest regards,\nCameron\n",
        "Notes\n- one\n- two\n\nCheers,\nCameron",
    ])
    func aLineBreakThatIsThereStays(text: String) {
        #expect(apply(text) == text)
    }

    @Test func trailingWhitespaceStays() {
        #expect(apply("The deck is in. Thanks, Cameron\n") == "The deck is in.\n\nThanks,\nCameron\n")
    }

    /// Thanking a group, or a sentence that opens on a sign-off word, is not a signature.
    @Test(arguments: [
        "The deck is in. Thanks, Everyone.",
        "The deck is in. Thanks All",
        "The deck is in. Thanks Again",
        "Hi Dr. Smith, the deck is in. Thanks, Smith.",
        "Hi Jon can you send the deck? Thanks, Jon.",
        "Hi, Jon can you send the deck? Thanks, Jon.",
        "Hi Jon and Cameron can you send the deck? Thanks, Cameron.",
        "Good morning. Jon and Cameron, the deck is in. Thanks, Cameron.",
    ])
    func notASignature(text: String) {
        #expect(!apply(text).contains("Thanks,\n"))
    }

    @Test func bestWishesIsASignOff() {
        #expect(laidOut("The deck is in. Best Wishes, Cameron") == "The deck is in.\n\nBest Wishes,\nCameron")
        #expect(laidOut("The deck is in. Best wishes") == "The deck is in.\n\nBest wishes")
    }

    /// Every ordering of greeting, body and sign-off fragments keeps its words, is stable when laid out again and
    /// never leaves a greeted name at the start of the body.
    @Test func noCombinationLosesAWord() {
        let greetings = [
            "", "Hi", "Hi Jon", "Hi Jon,", "Hi Jon.", "Hi Jon!", "Dear Dr. Smith,", "Dear Dr.", "Hello,",
            "Good morning", "Hi, Jon", "Hi, Jon,", "Good morning, Jon.", "Hi. Jon,",
            "Hi. Jon and Cameron,", "Hi, Friday", "Hi, Jon, Cameron and Keith,", "Hi, Cameron here.",
            "Hi Jon and Cameron", "HI JON,", "\"Hi Jon,\"", "Hi \u{7530}\u{4E2D},",
            "Hi \u{1F600}",
        ]
        let bodies = [
            "", "can you send it?", "Can you send it.", "I think so.", "\u{4ECA}\u{65E5}\u{306F}\u{3002}",
            "`make build`",
            "a.b@example.com", "...", "one\ntwo", "\u{1F600}", "Jon said \"yes.\"", "-", "Thanks.",
        ]
        let signOffs = [
            "", "Thanks, Cameron", "Thanks", "Thanks.", "Best, Cameron Keith.", "Best", "Kind regards", "Cheers!",
            "Sincerely,", "Thanks,", "Regards, \u{7530}\u{4E2D}",
        ]
        for greeting in greetings {
            for body in bodies {
                for signOff in signOffs {
                    let text = [greeting, body, signOff].filter { !$0.isEmpty }.joined(separator: " ")
                    for lowercase in [false, true] {
                        let result = apply(text, lowercase: lowercase)
                        #expect(
                            words(result).map { $0.lowercased() } == words(text).map { $0.lowercased() },
                            "\(text.debugDescription)")
                        #expect(apply(result, lowercase: lowercase) == result, "\(text.debugDescription)")
                    }
                    #expect(!apply(text).contains(",\n\nJon can") && !apply(text).contains(",\n\nJon,"))
                    #expect(!apply(text).contains("\n\nJon and Cameron,") && !apply(text).contains("Friday,\n"))
                }
            }
        }
    }
}
