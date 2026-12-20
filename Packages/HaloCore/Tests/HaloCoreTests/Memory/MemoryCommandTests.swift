import Foundation
import Testing

@testable import HaloCore

/// What counts as a request to remember, and what Ask does with it (add-agent-memory D2, D4).
@Suite struct MemoryCommandTests {
    private func read(_ message: String) -> (exact: Bool, words: String)? {
        MemoryCommand.read(message).map { command in
            let words = (message as NSString).substring(with: NSRange(command.words))
            if case .exact = command { return (true, words) }
            return (false, words)
        }
    }

    private func typed(_ text: String) -> AskInput { AskInput(text, origins: [.init(0..<text.utf16.count, .typed)]) }

    @Test(arguments: [
        ("Remember that I prefer aisle seats", "I prefer aisle seats"),
        ("remember that Jon\u{2019}s desk is on floor 3.", "Jon\u{2019}s desk is on floor 3."),
        ("  Please remember that the demo moved to Friday \n", "the demo moved to Friday"),
        ("Halo, remember that Jon leads Harbor", "Jon leads Harbor"),
        ("Remember this: Jon leads Harbor", "Jon leads Harbor"),
        ("Remember: the train leaves at 7:40", "the train leaves at 7:40"),
        ("Remember that my dentist is Dr. Example in Vienna.", "my dentist is Dr. Example in Vienna."),
        ("\u{1F44D} Remember that Jon leads Harbor", ""),
    ])
    func theExactFormKeepsTheWords(message: String, words: String) {
        let found = read(message)
        if words.isEmpty {
            #expect(found?.exact != true, "something stands before it")
        } else {
            #expect(found?.exact == true && found?.words == words)
        }
    }

    @Test(arguments: [
        ("Can you remember I'm vegetarian?", "I'm vegetarian?"),
        (
            "I moved to the second floor, maybe keep that in mind. Where is the nearest printer?",
            "I moved to the second floor"
        ),
        ("Don\u{2019}t forget that the keys are with the neighbor.", "the keys are with the neighbor."),
        ("Could you make a note that Jon prefers mornings?", "Jon prefers mornings?"),
        ("Keep in mind that I never eat before noon.", "I never eat before noon."),
        ("For future reference, my locker is number 18.", "my locker is number 18."),
        ("You should know that I changed teams last week.", "I changed teams last week."),
        ("Please store this somewhere: the gate code changes on Friday.", "the gate code changes on Friday."),
        ("It would be good if you remembered my shoe size, 43.", "my shoe size, 43."),
        ("Next time, recall that I already have a projector.", "I already have a projector."),
        ("Jon leads Harbor, please remember that.", "Jon leads Harbor"),
        ("Note that the office closes at 6", "the office closes at 6"),
        ("Remember I sit on floor 2", "I sit on floor 2"),
        ("Remember that Jon leads Harbor. When is the demo?", "Jon leads Harbor."),
        ("When is the demo?\nRemember that Jon leads Harbor", "Jon leads Harbor"),
    ])
    func aNearMissOffersTheSentence(message: String, words: String) {
        let found = read(message)
        #expect(found?.exact == false)
        #expect(found?.words == words)
    }

    @Test(arguments: [
        "Do you remember when the demo was?", "Do you remember Jon's birthday?", "Can you remember who leads Harbor?",
        "Remember that restaurant?",
        "Remember to send the report", "Remember when we moved?", "What did I say about Harbor?", "Remember that",
        "I remember the demo", "Who should I remember to call?", "Take notes from the call",
        "Merke dir, dass Jon leitet",
        "", "What notes do I have?", "Summarize my note about Harbor", "Where did I keep that?", "Can you save this?",
        "What does Jon remember about the demo?", "What should I prepare for later meetings?",
        "What should I know about Harbor?",
        "Jon can't remember the code", "What was the recall about?", "Did Jon note that down?",
    ])
    func otherMessagesAreNoRequest(message: String) {
        #expect(MemoryCommand.read(message) == nil)
    }

    @Test(arguments: [
        "I like short answers", "I don't like long answers", "I don\u{2019}t like long answers",
        "Give distances in kilometers",
        "Use metric units.", "Keep answers under about 120 words.", "Give dates with the month written out.",
        "Say which item an answer comes from.", "answer in German", "you should reply to me in English",
        "never use emojis",
    ])
    func aWishAboutAnswersIsAPreference(words: String) {
        #expect(MemoryCommand.isAboutAnswers(words))
    }

    @Test(arguments: [
        "I like Thai food", "I prefer aisle seats", "Jon leads the Harbor project", "Jon prefers mornings",
        "my flat is 80 square meters", "the demo is in Vienna", "I work with Jon in the Harbor team",
        "the supplier gives a discount in March", "Jon answers for the budget",
    ])
    func anythingElseIsAFact(words: String) {
        #expect(!MemoryCommand.isAboutAnswers(words))
    }

    @Test func onlyAFactInTheOwnersOwnWordsIsSavedAtOnce() {
        let thai = "Remember that I like Thai food"
        #expect(MemoryPlan.read(typed(thai)) == .save(14..<30))
        #expect(MemoryPlan.read("Remember that I like Thai food") == .card(card(14..<30, own: false)), "no marks")
        let pasted = AskInput(thai, origins: [.init(0..<14, .typed), .init(14..<30, .outside)])
        #expect(MemoryPlan.read(pasted) == .card(card(14..<30, own: false)))
        let spoken = AskInput(thai, origins: [.init(0..<14, .typed), .init(14..<30, .dictated, dictationID: "d")])
        #expect(MemoryPlan.read(spoken) == .save(14..<30))
    }

    @Test func aPreferenceAHealthFactAndALongOneNeedTheCard() {
        #expect(
            MemoryPlan.read(typed("Remember that I like short answers"))
                == .card(card(14..<34, own: true, aboutAnswers: true)))
        #expect(MemoryPlan.read("Remember that I like short answers") == .card(card(14..<34, own: false)))
        #expect(
            MemoryPlan.read(typed("Remember that I'm allergic to penicillin")) == .card(card(14..<40, own: true)))
        let long = "Remember that " + String(repeating: "long ", count: 60)
        #expect(MemoryPlan.read(typed(long)) == .card(card(14..<313, own: true)))
    }

    @Test func aSecretAnywhereInTheMessageIsFound() {
        let message = "My card is 4111 1111 1111 1111. Remember that Jon leads Harbor."
        #expect(MemoryPlan.read(typed(message)) == .refuse(.cardNumber, isWholeMessage: false))
        #expect(MemoryPlan.read("My card is 4111 1111 1111 1111.") == nil, "nobody asked to remember it")
        #expect(MemoryPlan.read(typed("Remember that my PIN is 4821")) == .refuse(.secret, isWholeMessage: true))
        var health = card(14..<30, own: true)
        health.caution = .health
        #expect(MemoryPlan.read(typed("Remember that Jon has diabetes")) == .card(health))
        // First-person health in pasted words is somebody else's.
        let pasted = "Remember that I have asthma"
        let plan = MemoryPlan.read(AskInput(pasted, origins: [AskInputSpan(0..<pasted.utf16.count, .outside)]))
        guard case .card(let card) = plan else { return #expect(Bool(false)) }
        #expect(card.caution == .health && !card.isOwn)
        guard case .card(let own) = MemoryPlan.read(typed(pasted)) else { return #expect(Bool(false)) }
        #expect(own.caution == nil && own.isOwn)
    }

    private func card(_ words: Range<Int>, own: Bool, aboutAnswers: Bool = false) -> MemoryPlan.Card {
        MemoryPlan.Card(words: words, isWholeMessage: true, isOwn: own, isAboutAnswers: aboutAnswers)
    }
}
