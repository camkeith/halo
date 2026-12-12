import Foundation
import HaloCore
import Testing

@Suite struct DateResolverTimeTests {
    private let us = DateResolver(calendar: DateFixture.calendar())

    private func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }

    @Test func everyListedForm() {
        let cases: [(String, TimeOfDay)] = [
            ("3pm", time(15)), ("3 pm", time(15)), ("3p", time(15)), ("3PM", time(15)), ("3:30pm", time(15, 30)),
            ("3:30 p.m.", time(15, 30)), ("3:30 P.M.", time(15, 30)), ("330pm", time(15, 30)),
            ("330p", time(15, 30)), ("15:30", time(15, 30)), ("noon", time(12)), ("midnight", time(0)),
            ("12am", time(0)), ("12pm", time(12)), ("12:15 am", time(0, 15)), ("9 a.m.", time(9)),
            ("1130am", time(11, 30)), ("at 7", time(7)), ("07:30", time(7, 30)),
        ]
        for (text, expected) in cases {
            #expect(us.resolveTime(text) == expected, "\(text)")
        }
    }

    @Test func bareHoursOnTwelveHourMac() {
        let cases: [(String, Int)] = [
            ("7", 7), ("9", 9), ("11", 11), ("12", 12), ("1", 13), ("3", 15), ("6", 18), ("0", 0), ("13", 13),
            ("23", 23),
        ]
        for (text, hour) in cases {
            #expect(us.resolveTime(text) == time(hour), "\(text)")
        }
    }

    @Test func zeroPaddingMakesTheHourLiteralUnlessMeridiemIsExplicit() {
        #expect(us.resolveTime("6:30") == time(18, 30))
        #expect(us.resolveTime("06") == time(6))
        #expect(us.resolveTime("06:30") == time(6, 30))
        #expect(us.resolveTime("06:30pm") == time(18, 30))

        let morning = ResolvedDate(date: DateFixture.date(2026, 12, 8, 6, 30), hasDay: true, hasTime: true)
        let evening = ResolvedDate(date: DateFixture.date(2026, 12, 8, 18, 30), hasDay: true, hasTime: true)
        #expect(us.resolve("tomorrow at 06:30", now: DateFixture.now, preference: .upcoming) == morning)
        #expect(us.resolve("tomorrow at 6:30", now: DateFixture.now, preference: .upcoming) == evening)
    }

    @Test func bareHoursOnTwentyFourHourMac() {
        let british = DateResolver(calendar: DateFixture.calendar("Europe/London", locale: "en_GB"))
        let switched = DateResolver(calendar: DateFixture.calendar(locale: "en_US@hours=h23"))
        let german = DateResolver(calendar: DateFixture.calendar("Europe/Berlin", locale: "de_DE"))
        for resolver in [british, switched, german] {
            #expect(resolver.resolveTime("6") == time(6))
            #expect(resolver.resolveTime("18") == time(18))
            #expect(resolver.resolveTime("3pm") == time(15))
            #expect(resolver.resolveTime("6:30") == time(6, 30))
        }
        #expect(us.resolveTime("6") == time(18))
    }

    @Test func unreadableTimes() {
        for text in ["25:99", "3:60pm", "13pm", "0pm", "24", "3:5pm", "", "  ", "soon", "3 o'clock", "1530", "noonish"]
        {
            #expect(us.resolveTime(text) == nil, "\(text)")
        }
    }

    @Test(arguments: ["⑭:30", "1️⃣4:30", "١٤:٣", "١٤:٦٠"])
    func rejectsNonDecimalSymbolsAndInvalidLocalizedTimes(_ phrase: String) {
        let calendar = DateFixture.calendar(locale: "en-GB-u-nu-arab")
        #expect(DateResolver(calendar: calendar).resolveTime(phrase) == nil)
    }

    @Test(arguments: ["3rd pm", "3:30th pm", "noon.", "3pm."])
    func rejectsMisplacedOrdinalsAndPeriods(_ phrase: String) {
        #expect(us.resolveTime(phrase) == nil)
    }
}
