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

    private func main(_ text: String, joined: Bool = false) -> (words: [String], dates: [String]) {
        let main = AskQueryTerms.mainTerms(text, calendar: calendar, joinsApostrophes: joined)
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

    /// Some names of months and weekdays are also people or words.
    @Test(arguments: [
        ("My scan is tomorrow", "scan", "tomorrow"), ("My scan is on Tue at 10am", "scan", "tue 10am"),
        ("My scan is at 5 o'clock", "scan", "clock"), ("My scan is on Sat", "scan", "sat"),
        ("My scan is on Sept 14", "scan", "sept"),
        ("Jon sat in the sun", "jon sat sun", ""), ("Cameron got engaged in April", "cameron engaged", "april"),
        ("Cameron is dating April", "cameron dating april", ""),
    ])
    func aDateIsReadFromItsPlace(_ text: String, _ words: String, _ dates: String) {
        #expect(main(text).words.joined(separator: " ") == words)
        #expect(main(text).dates.joined(separator: " ") == dates)
    }

    /// The words are searched as a question's words are.
    @Test func eachWordIsOnceWithItsStem() {
        let main = AskQueryTerms.mainTerms("Promised is promised, dev", calendar: calendar)
        #expect(
            main.words == [AskQuery.Term(text: "promised", prefix: "promis"), AskQuery.Term(text: "dev", prefix: nil)])
    }

    /// Texts are split at an apostrophe. Some were typed without it.
    @Test(arguments: [
        ("I've been sober", "sober", "ive sober"),
        ("I\u{2019}ll be sober, and we\u{2018}re glad", "sober glad", "ill sober glad"),
        ("I haven't smoked and couldn't've slept", "smoked slept", "havent smoked couldntve slept"),
        ("I cannot sleep and dont drink", "sleep drink", "cannot sleep dont drink"),
        ("hes working 'til Friday", "working", "hes working til"),
        ("Jon's doctor is O'Brien", "jon doctor brien", "jon doctor obrien"),
        ("N'Dour sings", "dour sings", "ndour sings"),
        ("Jon sails the Kon'tiki", "jon sails kon tiki", "jon sails kontiki"),
    ])
    func contractionsAreNoMainWords(_ text: String, _ words: String, _ joined: String) {
        #expect(main(text).words.joined(separator: " ") == words)
        #expect(main(text, joined: true).words.joined(separator: " ") == joined)
    }

    /// Each word of such a name is too short or too common to count alone.
    @Test(arguments: [
        ("My nickname is \"Al\"", "nickname al"), ("My band is \u{201C}The Who\u{201D}", "band the who"),
        ("My locker is \"42\"", "locker 42"), ("My song is \"Don't\"", "song don't"),
        ("My band is \"The Cure\"", "band cure"), ("My band is \"!!!\"", "band"),
    ])
    func aShortQuotedNameIsOneMainWord(_ text: String, _ words: String) {
        #expect(main(text).words.joined(separator: " ") == words)
    }

    @Test func namesOfMonthsAndWeekdaysHaveTheirNumber() {
        let names = AskQueryTerms.dateNames(calendar)
        #expect(names.months["march"] == 3 && names.months["mar"] == 3 && names.months["sept"] == 9)
        let days = ["sun", "mon", "tues", "weds", "thurs", "fri", "saturday"]
        #expect(days.compactMap { names.weekdays[$0] } == Array(1...7))
    }

    @Test func monthsAreAlsoReadInTheLanguageOfTheCalendar() {
        var french = calendar
        french.locale = Locale(identifier: "fr_FR")
        let main = AskQueryTerms.mainTerms("Jon est sobre depuis mars 2025", calendar: french)
        #expect(main.dates.map(\.text) == ["mars", "2025"])
    }

    /// Whatever day it is read, the question parser finds no word of a stored sentence that is missing here. A quoted name
    /// is one term there, and here its main words are enough.
    @Test func noWordOfTheQuestionParserIsMissing() {
        for text in [
            "I have been sober since March 2025", "I got sober on Tuesday", "Cameron was diagnosed on 14 March 2025",
            "The funeral is on Friday, March 14", "I quit smoking last week", "Jon runs R&D from Lisbon",
            "My nickname is \"Al\"", "My band is \"The Who\"", "My locker is \"42\"", "My band is \"The Cure\"",
        ] {
            let main = main(text)
            let all = Set(main.words + main.dates)
            for day in 0..<7 {
                let now = Date(timeIntervalSince1970: 1_766_000_000 + Double(day) * 86_400)
                let terms = AskQueryTerms.parse(text, now: now, calendar: calendar).terms
                #expect(
                    terms.allSatisfy { term in
                        all.contains(term.text.lowercased())
                            || term.isPhrase && !all.isDisjoint(with: AskQueryTerms.tokens(term.text))
                    })
            }
        }
    }
}
