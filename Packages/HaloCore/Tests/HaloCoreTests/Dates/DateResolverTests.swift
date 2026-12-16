import Foundation
import HaloCore
import Testing

@Suite struct DateResolverTests {
    private let now = DateFixture.now  // Monday, December 7, 2026, 6:44:31 PM, New York
    private let us = DateResolver(calendar: DateFixture.calendar())

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ResolvedDate {
        ResolvedDate(date: DateFixture.date(year, month, day), hasDay: true, hasTime: false)
    }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, hasDay: Bool = true)
        -> ResolvedDate
    {
        ResolvedDate(date: DateFixture.date(year, month, day, hour, minute), hasDay: hasDay, hasTime: true)
    }

    private func upcoming(_ text: String, _ resolver: DateResolver? = nil) -> ResolvedDate? {
        (resolver ?? us).resolve(text, now: now, preference: .upcoming)
    }

    private func recent(_ text: String) -> ResolvedDate? { us.resolve(text, now: now, preference: .recent) }

    @Test func deterministicAgainstInjectedNow() {
        #expect(upcoming("tomorrow") == day(2026, 12, 8))
        #expect(upcoming("tomorrow") == upcoming("tomorrow"))
        let later = DateFixture.date(2027, 6, 1, 8)
        #expect(us.resolve("tomorrow", now: later, preference: .upcoming) == day(2027, 6, 2))
    }

    @Test func wholeInputOnly() {
        #expect(upcoming("lunch tomorrow") == nil)
        #expect(upcoming("tomorrow lunch") == nil)
        #expect(upcoming("Feb 30") == nil)
        #expect(upcoming("Feb 30, 2027") == nil)
        #expect(upcoming("") == nil)
        #expect(upcoming("   ") == nil)
        #expect(upcoming("on") == nil)
        #expect(upcoming("tomorrow!") == nil)
        #expect(upcoming("TOMORROW") == day(2026, 12, 8))
        #expect(upcoming("  on   fri ") == day(2026, 12, 11))
    }

    @Test func phraseByteLimitAppliesToEveryEntryPoint() {
        // U+2003 is a three-byte space the tokenizer normally accepts.
        let padding = String(repeating: "\u{2003}", count: 81)
        let date = padding + "next fri 3pm "
        let time = padding + "3:30 p.m.    "
        let range = padding + "Dec 1 to 7   "
        #expect(upcoming(date) == at(2026, 12, 11, 15))
        #expect(us.resolveTime(time) == TimeOfDay(hour: 15, minute: 30))
        #expect(
            us.resolveRange(range, now: now, preference: .recent)
                == DateInterval(start: DateFixture.date(2026, 12, 1), end: DateFixture.date(2026, 12, 8)))
        #expect(upcoming(date + " ") == nil)
        #expect(us.resolveTime(time + " ") == nil)
        #expect(us.resolveRange(range + " ", now: now, preference: .recent) == nil)
    }

    @Test(arguments: [
        "tomorrow at at 3pm",
        "3pm on, fri",
        "tomorrow,, 3pm",
        "tomorrow 3pm at",
        "at on tomorrow 3pm",
    ])
    func rejectsExtraDateAndTimeConnectors(_ phrase: String) {
        #expect(upcoming(phrase) == nil)
    }

    @Test(arguments: [
        "3rd pm", "tomorrow at 3rd pm", "12/9th", "2026th-12-09", "Dec 9, 2027th",
        "December 9st", "in 2nd days", "tomorrow.", "at. 3pm",
    ])
    func rejectsMisplacedOrdinalsAndPeriods(_ phrase: String) {
        #expect(upcoming(phrase) == nil)
    }

    @Test func namedDayOrdinalsAndDottedMeridiemStillCompose() {
        #expect(upcoming("Dec. 9th at 3:30 p.m.") == at(2026, 12, 9, 15, 30))
        #expect(upcoming("11th Dec.") == day(2026, 12, 11))
        #expect(upcoming("Dec.") == day(2026, 12, 1))
    }

    @Test func dayWords() {
        #expect(upcoming("today") == day(2026, 12, 7))
        #expect(upcoming("tomorrow") == day(2026, 12, 8))
        #expect(upcoming("tmrw") == day(2026, 12, 8))
        #expect(upcoming("yesterday") == day(2026, 12, 6))
    }

    @Test func relativeDays() {
        #expect(upcoming("in 2 days") == day(2026, 12, 9))
        #expect(upcoming("in a week") == day(2026, 12, 14))
        #expect(upcoming("in twelve days") == day(2026, 12, 19))
        #expect(upcoming("2 weeks ago") == day(2026, 11, 23))
        #expect(upcoming("in 1 month") == day(2027, 1, 7))
        #expect(upcoming("a year ago") == day(2025, 12, 7))
        #expect(upcoming("next month") == day(2027, 1, 1))
        #expect(upcoming("last month") == day(2026, 11, 1))
        #expect(upcoming("next year") == day(2027, 1, 1))
    }

    @Test func nextWeekFollowsFirstWeekday() {
        let sunday = DateResolver(calendar: DateFixture.calendar(firstWeekday: 1))
        let monday = DateResolver(calendar: DateFixture.calendar(firstWeekday: 2))
        #expect(upcoming("next week", sunday) == day(2026, 12, 13))
        #expect(upcoming("next week", monday) == day(2026, 12, 14))
        #expect(upcoming("last week", sunday) == day(2026, 11, 29))
    }

    @Test func weekdays() {
        #expect(upcoming("next fri") == day(2026, 12, 11))
        #expect(upcoming("next monday") == day(2026, 12, 14))
        #expect(upcoming("monday") == day(2026, 12, 7))
        #expect(recent("monday") == day(2026, 12, 7))
        #expect(upcoming("fri") == day(2026, 12, 11))
        #expect(recent("fri") == day(2026, 12, 4))
        #expect(upcoming("thurs") == day(2026, 12, 10))
        #expect(upcoming("Tues") == day(2026, 12, 8))
        #expect(upcoming("this fri") == day(2026, 12, 11))
        #expect(upcoming("this sunday") == day(2026, 12, 6))
        #expect(upcoming("last monday") == day(2026, 11, 30))
        #expect(upcoming("last fri") == day(2026, 12, 4))
        #expect(upcoming("on fri") == day(2026, 12, 11))
    }

    @Test func monthNames() {
        #expect(upcoming("December 9th") == day(2026, 12, 9))
        #expect(upcoming("Dec. 9") == day(2026, 12, 9))
        #expect(upcoming("9 Dec 2027") == day(2027, 12, 9))
        #expect(upcoming("Dec 9, 2027") == day(2027, 12, 9))
        #expect(upcoming("Dec 9 2027") == day(2027, 12, 9))
        #expect(upcoming("Dec 9") == day(2026, 12, 9))
        #expect(recent("Dec 9") == day(2025, 12, 9))
        #expect(upcoming("Dec 7") == day(2026, 12, 7))
        #expect(upcoming("Jan 3") == day(2027, 1, 3))
        #expect(upcoming("next March") == day(2027, 3, 1))
        #expect(upcoming("March 2026") == day(2026, 3, 1))
        #expect(upcoming("Feb 29") == day(2028, 2, 29))
        #expect(upcoming("Wednesday, December 9, 2026") == day(2026, 12, 9))
        #expect(upcoming("Tuesday, December 9, 2026") == nil)
    }

    @Test func numericDatesFollowTheLocale() {
        let british = DateResolver(calendar: DateFixture.calendar(locale: "en_GB"))
        let german = DateResolver(calendar: DateFixture.calendar(locale: "de_DE"))
        #expect(upcoming("12/9") == day(2026, 12, 9))
        #expect(upcoming("12/9", british) == day(2027, 9, 12))
        #expect(upcoming("9.12.", german) == day(2026, 12, 9))
        #expect(upcoming("9.12.2027", german) == day(2027, 12, 9))
        #expect(upcoming("12/9/27") == day(2027, 12, 9))
        #expect(upcoming("12-9-2027") == day(2027, 12, 9))
        #expect(upcoming("2026-12-09") == day(2026, 12, 9))
        #expect(upcoming("2026-12-09", british) == day(2026, 12, 9))
        #expect(upcoming("12/9-2027") == nil)
        #expect(upcoming("13/9") == nil)
    }

    @Test(arguments: [
        "2026/12/09", "2026.12.09", "2026.12.09.", "2026-12-9", "2027-1-09", "2027-1-9",
        "2026\u{2013}12\u{2013}09", "2026-12\u{2013}09", "2026\u{2013}12-09",
    ])
    func yearFirstNumericDatesRequireISO(_ phrase: String) {
        let british = DateResolver(calendar: DateFixture.calendar(locale: "en_GB"))
        for resolver in [us, british] {
            #expect(upcoming(phrase, resolver) == nil)
            #expect(upcoming("\(phrase) at 3pm", resolver) == nil)
            #expect(resolver.resolveRange(phrase, now: now, preference: .recent) == nil)
            #expect(upcoming("2027-01-09", resolver) == day(2027, 1, 9))
        }
        #expect(upcoming("1-9-2027") == day(2027, 1, 9))
        #expect(upcoming("9-1-2027", british) == day(2027, 1, 9))
    }

    @Test func missingLocaleUsesUSNumericOrderAndBareHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = DateFixture.calendar().timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        let localeIdentifier = calendar.locale?.identifier ?? ""
        try #require(localeIdentifier.isEmpty)
        let resolver = DateResolver(calendar: calendar)
        #expect(resolver.calendar.locale?.identifier == "en_US")
        #expect(resolver.calendar.firstWeekday == 2)
        #expect(resolver.calendar.minimumDaysInFirstWeek == 4)
        #expect(upcoming("1/9/2027", resolver) == day(2027, 1, 9))
        #expect(resolver.resolveTime("6") == TimeOfDay(hour: 18, minute: 0))
    }

    @Test func dayAndTime() {
        #expect(upcoming("next fri 3pm") == at(2026, 12, 11, 15))
        #expect(upcoming("tomorrow noon") == at(2026, 12, 8, 12))
        #expect(upcoming("9 am tomorrow") == at(2026, 12, 8, 9))
        #expect(upcoming("tomorrow, 3pm") == at(2026, 12, 8, 15))
        #expect(upcoming("fri at 3:30pm") == at(2026, 12, 11, 15, 30))
        #expect(upcoming("3pm on fri") == at(2026, 12, 11, 15))
        #expect(upcoming("Dec 9 @ 10") == at(2026, 12, 9, 10))
        #expect(upcoming("tomorrow midnight") == at(2026, 12, 8, 0))
        #expect(upcoming("today 9am") == at(2026, 12, 7, 9))
        #expect(upcoming("on wednesday, december 9, 2026 at 3:30pm") == at(2026, 12, 9, 15, 30))
        #expect(upcoming("in 2 days at 6") == at(2026, 12, 9, 18))
    }

    @Test func timeWithNoDay() {
        #expect(upcoming("3pm") == at(2026, 12, 8, 15, hasDay: false))
        #expect(upcoming("at 3pm") == at(2026, 12, 8, 15, hasDay: false))
        #expect(upcoming("9pm") == at(2026, 12, 7, 21, hasDay: false))
        #expect(upcoming("midnight") == at(2026, 12, 8, 0, hasDay: false))
        #expect(recent("3pm") == at(2026, 12, 7, 15, hasDay: false))
        #expect(recent("9pm") == at(2026, 12, 6, 21, hasDay: false))
    }

    @Test func bareHoursFollowTheHourCycle() {
        #expect(upcoming("6") == at(2026, 12, 8, 18, hasDay: false))
        #expect(upcoming("at 9") == at(2026, 12, 8, 9, hasDay: false))
        let british = DateResolver(calendar: DateFixture.calendar("Europe/London", locale: "en_GB"))
        let early = DateFixture.date(2026, 12, 7, 5, in: "Europe/London")
        #expect(
            british.resolve("6", now: early, preference: .upcoming)
                == ResolvedDate(
                    date: DateFixture.date(2026, 12, 7, 6, in: "Europe/London"), hasDay: false, hasTime: true))
    }

    @Test func relativeTimes() {
        #expect(upcoming("in 3 hours") == at(2026, 12, 7, 21, 44))
        #expect(
            upcoming("in 30 mins")
                == ResolvedDate(date: DateFixture.date(2026, 12, 7, 19, 14), hasDay: true, hasTime: true))
        #expect(upcoming("2 hours ago") == at(2026, 12, 7, 16, 44))
        #expect(upcoming("in an hour") == at(2026, 12, 7, 19, 44))
    }

    @Test func gregorianDaysOnOtherCalendars() {
        let japanese = DateResolver(calendar: DateFixture.calendar(identifier: .japanese))
        let buddhist = DateResolver(calendar: DateFixture.calendar(firstWeekday: 2, identifier: .buddhist))
        #expect(upcoming("Dec 9, 2027", japanese) == day(2027, 12, 9))
        #expect(upcoming("Dec 9, 2027", buddhist) == day(2027, 12, 9))
        #expect(upcoming("2027-12-09", japanese) == day(2027, 12, 9))
        #expect(upcoming("next week", buddhist) == day(2026, 12, 14))
        #expect(buddhist.calendar.identifier == .gregorian)
        #expect(buddhist.calendar.firstWeekday == 2)
    }
}
