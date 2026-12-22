import Foundation
import HaloUI
import Testing

/// Ask's times (add-ask D17): the locale's hour cycle decides, durations stay durations.
@Suite struct AskTimeFormatTests {
    private static let zone = TimeZone(identifier: "America/Los_Angeles")!

    private static func format(_ identifier: String) -> AskTimeFormat {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = Locale(identifier: identifier)
        return AskTimeFormat(locale: Locale(identifier: identifier), calendar: calendar)
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second)
        parts.timeZone = zone
        return Calendar(identifier: .gregorian).date(from: parts)!
    }

    /// ICU separates "PM" with a narrow no-break space; the words are the same.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private let us = Self.format("en_US")
    private let gb = Self.format("en_GB")
    private let sent = Self.date(7, 14, 2, 11)

    @Test func todayUsesTheHourCycle() {
        let now = Self.date(7, 18, 30)
        #expect(Self.plain(us.time(sent, now: now)) == "2:02 PM")
        #expect(Self.plain(gb.time(sent, now: now)) == "14:02")
    }

    @Test func thisWeekNamesTheWeekday() {
        let now = Self.date(9, 10, 0)
        #expect(Self.plain(us.time(sent, now: now)) == "Mon 2:02 PM")
        #expect(Self.plain(gb.time(sent, now: now)) == "Mon 14:02")
    }

    @Test func olderNamesTheDate() {
        let now = Self.date(20, 9, 0)
        #expect(Self.plain(us.time(sent, now: now)) == "Dec 7, 2:02 PM")
        #expect(Self.plain(gb.time(sent, now: now)).contains("14:02"))
        #expect(!Self.plain(gb.time(sent, now: now)).contains("PM"))
    }

    @Test func sixDaysBackIsADateSoAWeekdayNeverRepeats() {
        let now = Self.date(13, 15, 0)
        #expect(Self.plain(us.time(sent, now: now)) == "Dec 7, 2:02 PM")
    }

    /// However near it is, the day, the month and the year are all there, in the locale's order and hour cycle.
    @Test func aPassageNamesItsWholeDay() {
        #expect(Self.plain(us.passage(sent)) == "Monday, December 7, 2026, 2:02 PM")
        #expect(Self.plain(us.passage(Self.date(10, 10, 0))) == "Thursday, December 10, 2026, 10:00 AM")
        let british = Self.plain(gb.passage(sent))
        #expect(british.hasPrefix("Monday") && british.contains("7 December 2026") && british.hasSuffix("14:02"))
        // The day is the one in the Mac's own time zone.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let format = AskTimeFormat(locale: Locale(identifier: "en_US"), calendar: tokyo)
        #expect(Self.plain(format.passage(sent)) == "Tuesday, December 8, 2026, 7:02 AM")
    }

    @Test func tooltipsSpellTheFullTime() {
        #expect(Self.plain(us.sentTooltip(sent)) == "Sent Monday, December 7, 2026 at 2:02:11 PM")
        let finished = Self.date(7, 14, 2, 13)
        #expect(
            Self.plain(us.finishedTooltip(finished, took: 1.9))
                == "Finished Monday, December 7, 2026 at 2:02:13 PM. Took 1.9 s.")
        #expect(Self.plain(gb.sentTooltip(sent)).contains("14:02:11"))
        #expect(!Self.plain(gb.sentTooltip(sent)).contains("PM"))
    }

    @Test func durationsStayDurations() {
        #expect(AskTimeFormat.clock(12) == "0:12")
        #expect(AskTimeFormat.clock(65.9) == "1:05")
        #expect(AskTimeFormat.clock(-3) == "0:00")
        #expect(us.seconds(4.2) == "4.2 s")
        #expect(gb.seconds(4.24) == "4.2 s")
    }
}
