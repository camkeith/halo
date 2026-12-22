import Foundation
import Testing

@testable import HaloCore

/// The main words of stored text, which `AskQueryTerms.parse` must not describe: it reads a question and drops its dates.
@Suite struct MainTermsTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private func main(_ text: String) -> (words: [String], dates: [String]) {
        let main = AskQueryTerms.mainTerms(text, calendar: calendar)
        return (main.words.map(\.text), main.dates.map(\.text))
    }

    @Test(arguments: [
        ("I have been sober since March 2025", ["sober"], ["march", "2025"]),
        ("I got sober on Tuesday morning", ["sober"], ["tuesday", "morning"]),
        ("I got sober on March 14th 2025", ["sober"], ["march", "14th", "2025"]),
        ("I am vegan as of January 2025", ["vegan"], ["january", "2025"]),
        ("I started work yesterday", ["started", "work"], ["yesterday"]),
        ("My PIN from Monday is 4471", ["pin", "4471"], ["monday"]),
        ("Jon's lease ends at the end of the month", ["jon", "lease", "ends"], ["end", "month"]),
        ("It was the what and why", [], []),
    ])
    func datesAreKeptApart(_ text: String, _ words: [String], _ dates: [String]) {
        #expect(main(text).words == words)
        #expect(main(text).dates == dates)
    }

    /// The words are searched as a question's words are.
    @Test func eachWordIsOnceWithItsStem() {
        let main = AskQueryTerms.mainTerms("Promised is promised, dev", calendar: calendar)
        #expect(
            main.words == [AskQuery.Term(text: "promised", prefix: "promis"), AskQuery.Term(text: "dev", prefix: nil)])
    }

    @Test func monthsAreAlsoReadInTheLanguageOfTheCalendar() {
        var french = calendar
        french.locale = Locale(identifier: "fr_FR")
        let main = AskQueryTerms.mainTerms("Jon est sobre depuis mars 2025", calendar: french)
        #expect(main.dates.map(\.text) == ["mars", "2025"])
    }

    /// Whatever day it is read, the question parser finds no word of a stored sentence that is missing here.
    @Test func noWordOfTheQuestionParserIsMissing() {
        for text in [
            "I have been sober since March 2025", "I got sober on Tuesday", "Cameron was diagnosed on 14 March 2025",
            "The funeral is on Friday, March 14", "I quit smoking last week", "Jon runs R&D from Lisbon",
        ] {
            let main = main(text)
            let all = Set(main.words + main.dates)
            for day in 0..<7 {
                let now = Date(timeIntervalSince1970: 1_766_000_000 + Double(day) * 86_400)
                let terms = AskQueryTerms.parse(text, now: now, calendar: calendar).terms.map(\.text)
                #expect(all.isSuperset(of: terms))
            }
        }
    }
}
