import Foundation
import HaloCore
import Testing

/// Which words `offer_to_remember` may put on a card (add-agent-tools D10).
@Suite struct AgentRememberOfferTests {
    private static func input(_ text: String, own: Range<Int>? = nil) -> AskInput {
        AskInput(text, origins: [AskInputSpan(own ?? 0..<text.utf16.count, .typed)])
    }

    private static func problem(_ words: String, _ message: AskInput) -> String? {
        do throws(AgentCallError) {
            _ = try AgentRememberOffer.read(words, in: message)
            return nil
        } catch { return error.message }
    }

    @Test func theOwnersOwnWordsAreFoundInTheMessage() throws {
        let message = Self.input("Hi! I moved to Boston 🚚 in May, so use Eastern time")
        let offer = try AgentRememberOffer.read(" i MOVED to boston 🚚 in may ", in: message)
        #expect((message.text as NSString).substring(with: NSRange(offer.range)) == "I moved to Boston 🚚 in May")
        // The step keeps the place and none of the words.
        let stored = try offer.encoded()
        #expect(!stored.contains("Boston") && AgentRememberOffer(arguments: stored, in: message) == offer)
    }

    @Test func otherWordsGiveNoCard() {
        let message = Self.input("I like tea. He moved to Boston.", own: 0..<11)
        #expect(Self.problem("I like tea", message) == nil)
        #expect(Self.problem("He moved to Boston", message)?.contains("did not type or dictate") == true)
        // Half of it was pasted.
        #expect(Self.problem("tea. He moved", message)?.contains("did not type or dictate") == true)
        #expect(Self.problem("I like coffee", message)?.contains("did not type or dictate") == true)
        // Part of a word is not a word.
        #expect(Self.problem("I like te", message)?.contains("did not type or dictate") == true)
        #expect(Self.problem("  ", message) == "words is empty")
        #expect(Self.problem("tea", AskInput("I like tea")) != nil)
    }

    /// The second place counts when the first was pasted.
    @Test func aLaterPlaceOfTheOwnersCounts() throws {
        let message = AskInput("tea and tea", origins: [.init(0..<4, .outside), .init(4..<11, .dictated)])
        #expect(try AgentRememberOffer.read("tea", in: message).range == 8..<11)
    }

    @Test func secretsLongTextAndARequestToRememberGiveNoSecondCard() {
        #expect(
            Self.problem("my PIN is 4821", Self.input("By the way my PIN is 4821"))?.contains("does not keep") == true)
        // A certain secret anywhere in the message stops it, as it stops the message itself.
        let card = "I like tea, and my card is 4111 1111 1111 1111"
        #expect(Self.problem("I like tea", Self.input(card))?.contains("does not keep") == true)
        let long = String(repeating: "very ", count: 80) + "long"
        #expect(Self.problem(long, Self.input(long))?.contains("too long") == true)
        #expect(
            Self.problem("Jon leads Harbor", Self.input("Remember that Jon leads Harbor"))?.contains("already") == true)
    }

    @Test func storedPlacesThatDoNotFitAreNil() {
        for arguments in [nil, "", "{}", #"{"start":3,"end":3}"#, #"{"start":-1,"end":2}"#, #"{"start":0,"end":99}"#] {
            #expect(
                AgentRememberOffer(arguments: arguments, in: Self.input("I like tea")) == nil, "\(arguments ?? "nil")")
        }
        let stored = #"{"start":0,"end":10}"#
        #expect(AgentRememberOffer(arguments: stored, in: Self.input("I like tea")) != nil)
        // The message was forgotten: other text without marks stands there, and no card shows a part of it.
        #expect(AgentRememberOffer(arguments: stored, in: AskInput("[forgotten]")) == nil)
    }

    @Test func theCardSaysWhyItAsks() throws {
        let message = Self.input("Jon has diabetes, what can I cook?")
        guard case .card(let card) = try AgentRememberOffer.read("Jon has diabetes", in: message).plan(in: message)
        else {
            return #expect(Bool(false), "an offer is always a card")
        }
        #expect(card.caution == .health && card.isOwn && !card.isWholeMessage && !card.isAboutAnswers)
        let wish = Self.input("I like short answers, by the way")
        guard case .card(let about) = try AgentRememberOffer.read("I like short answers", in: wish).plan(in: wish)
        else {
            return #expect(Bool(false), "an offer is always a card")
        }
        #expect(about.isAboutAnswers)
    }
}
