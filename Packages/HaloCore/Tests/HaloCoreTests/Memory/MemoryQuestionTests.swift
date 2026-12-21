import Foundation
import Testing

@testable import HaloCore

@Suite struct MemoryQuestionTests {
    /// April, May, June, August and Jan ask for no name after the words that make a date. The other months never do.
    @Test(arguments: [
        "before June", "after June", "by June", "at the end of June", "from April to June", "between April and June",
        "in May or June", "around August", "in the middle of May", "in mid-June", "the week of June 12", "on 12 June",
        "every August", "this past June", "prior to May", "up to May", "as of June", "during the June review",
        "through March", "starting October", "for March", "from January",
    ]) func aDateAsksForNoName(_ time: String) {
        let question = "Who led the Willow project \(time)?"
        let query = AskQueryTerms.parse(
            question, now: Date(timeIntervalSince1970: 1_800_000_000), calendar: .current)
        #expect(MemoryQuestion(question, query: query).matches("Jon leads the Willow project") != nil)
    }

    @Test(
        arguments: [
            // Every main word.
            ("Where do I live?", "I live in Boston", 1),
            ("Who leads Harbor?", "Jon leads the Harbor project", 2),
            ("what about harbor", "Jon leads the Harbor project", 1),
            // Two of them and every name.
            ("Which day does Jon clean the garden shed?", "Jon cleans the shed on Fridays", 3),
            ("Does Jon's sister live in Boston?", "Jon\u{2019}s sister moved to Boston", 3),
            ("How long is the r\u{E9}sum\u{E9} for Jon?", "Jon keeps a long resume", 3),
            // A time is not a name that the memory must hold, and a word for change is not a main word.
            ("Who led the Willow project in June?", "Jon leads the Willow project", 2),
            ("Which dentist did I go to in February 2025?", "My dentist is at Mill Square", 1),
            ("How did the rent change, and when?", "The rent is 900", 1),
            ("Who led the Willow project since May?", "Jon leads the Willow project", 2),
            ("Who led the Willow project on June 3?", "Jon leads the Willow project", 2),
            ("Who led the Willow project last April?", "Jon leads the Willow project", 2),
            ("May I park at the Willow project?", "The Willow project has a gate", 2),
            // People are named like months too.
            ("What does April order for Harbor?", "April orders paint for Harbor", 2),
            ("What does April order for Harbor?", "Jon orders paint for Harbor", nil),
            ("Does June like the garden shed?", "Cameron likes the garden shed", nil),
            ("Where is Jan's desk on the second floor?", "Jon has a desk on the second floor", nil),
            ("What hangs in June\u{2019}s office at Harbor?", "A map hangs in the office at Harbor", nil),
            ("April leads which Harbor project?", "Jon leads the Harbor project", nil),
            ("Was the Harbor project given to June?", "Jon leads the Harbor project", nil),
            ("Did Jon and June plan the Harbor project in May?", "Jon leads the Harbor project", nil),
            // Such a name takes a match away and never makes one.
            ("Does June run the gate at Harbor?", "June likes Harbor", nil),
            // No clear match.
            ("Which day does Cameron clean the garden shed?", "Jon cleans the shed on Fridays", nil),
            ("What is the budget for the garden shed?", "Jon likes the garden", nil),
            ("How is the weather?", "Jon leads the Harbor project", nil),
            ("Is Jo in the garden shed?", "Jon cleans the garden shed", nil),
            ("Is Jo in the garden shed?", "Jo cleans the garden shed", 3),
            ("What is it?", "Jon leads the Harbor project", nil),
            ("Who said \"garden shed\"?", "The garden shed is green", 1),
        ] as [(String, String, Int?)])
    func aMemoryMatchesOnWords(_ question: String, _ memory: String, _ count: Int?) {
        let query = AskQueryTerms.parse(question, now: Date(timeIntervalSince1970: 1_800_000_000), calendar: .current)
        #expect(MemoryQuestion(question, query: query).matches(memory) == count, "\(query.terms.map(\.text))")
    }

    @Test func onlyAQuestionAboutThePastReadsEndedMemories() {
        func isAboutPast(_ question: String) -> Bool {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            return MemoryQuestion(question, query: AskQueryTerms.parse(question, now: now, calendar: .current))
                .isAboutPast
        }
        for question in [
            "Who led Harbor before Jon?", "Who led Harbor in June?", "How did the rent change?",
            "What was the alarm company?", "Who used to water the garden?", "Where was I yesterday?",
        ] { #expect(isAboutPast(question), "\(question)") }
        for question in ["Who leads Harbor?", "Where do I live?", "What is the rent?"] {
            #expect(!isAboutPast(question), "\(question)")
        }
    }
}
