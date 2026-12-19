import Foundation
import Testing

@testable import HaloCore

@Suite struct MemoryQuestionTests {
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
